// SPDX-License-Identifier: GPL-3.0-only
//go:build darwin

// Disposable GitHub-hosted preflight only. Never copy into the release app.
// In the isolated test module rename func serve to func preflightServe and
// replace its one boxmain.Create(data, ...) call with preflightCreate(data, ...).
// Without the instrumented copy this test deliberately fails to compile.
package main

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"os/exec"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"ThroneCore/internal/boxmain"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/service"
)

const (
	fixtureAddress = "192.0.2.209"
	fixtureTarget  = "198.51.100.87"
)

var (
	serve              = preflightServe
	preflightTest      *testing.T
	checkThroughDevice func()
)

// This is called by the actual production serve implementation, after
// netmon startup, policy compilation and construction of the real config.
// The pinned parser sees the production configuration. Replace its TUN
// parameters *before* box.New can configure any routes or a DNS service.
func preflightCreate(raw []byte, created func(context.Context), adjust ...func(*option.Options)) (*boxmain.Box, context.CancelFunc, error) {
	t := preflightTest
	if t == nil || checkThroughDevice == nil {
		return nil, nil, failed
	}
	limit := func(opts *option.Options) {
		if len(opts.Inbounds) != 2 || opts.Inbounds[0].Tag != "device" || opts.Inbounds[1].Tag != "probe" ||
			opts.Inbounds[0].Type != "tun" || opts.Inbounds[1].Type != "mixed" || len(opts.Endpoints) != 0 {
			t.Fatal("unexpected adapter inputs, refusing to start")
		}
		device, ok := opts.Inbounds[0].Options.(*option.TunInboundOptions)
		if !ok || !device.AutoRoute || device.MTU == 0 || !device.StrictRoute {
			t.Fatal("unexpected tunnel parameters")
		}
		// One IPv4 documentation destination only. No IPv6, strict routing,
		// redirects, system DNS or system proxy changes on the CI machine.
		*device = option.TunInboundOptions{
			MTU: device.MTU, AutoRoute: true, DNSMode: "disabled",
			Address:      []netip.Prefix{netip.MustParsePrefix(fixtureAddress + "/30")},
			RouteAddress: []netip.Prefix{netip.MustParsePrefix(fixtureTarget + "/32")},
		}
		t.Log("production TUN decoded, narrowed to one TEST-NET /32")
	}
	tracked := new(meter)
	engine, cancel, err := boxmain.Create(raw, func(ctx context.Context) {
		created(ctx)
		service.FromContext[adapter.Router](ctx).AppendTracker(tracked)
	}, append(adjust, limit)...)
	if err != nil {
		// Never print engine errors. They may include the configuration.
		reason := "engine"
		msg := strings.ToLower(err.Error())
		for _, tag := range []string{"decode config", "permission denied", "operation not permitted", "file exists", "no route", "start service", "create service"} {
			if strings.Contains(msg, tag) {
				reason = tag
				break
			}
		}
		t.Logf("bounded startup failure category: %s", reason)
		return nil, nil, err
	}
	// A fatal verification still tears down the live device. On success
	// normal cleanup is performed by the adapter's own deferred close.
	verified := false
	defer func() {
		if !verified {
			engine.CloseWithTimeout(cancel, 3*time.Second, func(...any) {}, false)
		}
	}()
	checkThroughDevice()
	// The production meter excludes authenticated mixed probes, and the
	// caller has not yet started its separate readiness probe.
	if tracked.upload.Load() == 0 || tracked.download.Load() == 0 {
		t.Fatal("no bidirectional traffic recorded at the TUN boundary")
	}
	verified = true
	t.Log("TUN upload and download verified before readiness probe")
	return engine, cancel, nil
}

func preflightRead(t *testing.T, path string, args ...string) string {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, path, args...).Output()
	if err != nil || len(out) == 0 {
		t.Fatal("unable to read kernel route or system proxy state")
	}
	return string(out)
}

// Compare the gateway and interface, never the transient expiry or refcount.
// Neither addresses nor proxy values leave this process.
func preflightPath(t *testing.T, target string) (string, string) {
	t.Helper()
	gateway, iface := "", ""
	for _, line := range strings.Split(preflightRead(t, "/sbin/route", "-n", "get", target), "\n") {
		fields := strings.Fields(line)
		if len(fields) == 2 {
			switch fields[0] {
			case "gateway:":
				gateway = fields[1]
			case "interface:":
				iface = fields[1]
			}
		}
	}
	if iface == "" {
		t.Fatal("kernel route lacks an interface")
	}
	return gateway, iface
}

func TestDarwinTunnel(t *testing.T) {
	if os.Geteuid() != 0 || os.Getenv("IRSPEEDY_PREFLIGHT") != "github-hosted" {
		t.Fatal("requires explicit disposable runner opt-in and root")
	}
	defGW, defIF := preflightPath(t, "default")
	baseGW, baseIF := preflightPath(t, fixtureTarget)
	proxy := preflightRead(t, "/usr/sbin/scutil", "--proxy")
	if defIF != baseIF || defGW != baseGW || strings.HasPrefix(baseIF, "utun") {
		t.Fatal("test destination already has a special route")
	}
	untouched := func() {
		t.Helper()
		gw, iface := preflightPath(t, "default")
		otherGW, otherIF := preflightPath(t, "203.0.113.184")
		if gw != defGW || iface != defIF || otherGW != defGW || otherIF != defIF ||
			preflightRead(t, "/usr/sbin/scutil", "--proxy") != proxy {
			t.Fatal("default route, unrelated destination or proxy state changed")
		}
	}
	untouched()
	nics, err := net.Interfaces()
	if err != nil {
		t.Fatal("could not inventory existing interfaces")
	}
	existing := make(map[string]bool)
	for _, nic := range nics {
		existing[nic.Name] = true
	}
	token := rand.Text()
	var through, health atomic.Int32
	origin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		host, _, _ := net.SplitHostPort(r.Host)
		switch {
		case r.Method == "GET" && r.URL.Path == "/device" && host == fixtureTarget:
			through.Add(1)
			_, _ = io.WriteString(w, token)
		case r.Method == "GET" && r.URL.Path == "/ready" && host == loopback:
			health.Add(1)
			w.WriteHeader(http.StatusNoContent)
		default:
			w.WriteHeader(http.StatusForbidden)
		}
	}))
	defer origin.Close()
	addr := origin.Listener.Addr().(*net.TCPAddr)
	if addr.IP.String() != loopback {
		t.Fatal("local target is not loopback")
	}
	var ports reservations
	peerPort, err := ports.allocate()
	if err != nil {
		t.Fatal("could not reserve local peer port")
	}
	ports.release()
	password := rand.Text()
	peerData, err := json.Marshal(object{
		"log": object{"disabled": true},
		"inbounds": []object{{
			"type": "shadowsocks", "tag": "peer", "listen": loopback, "listen_port": peerPort, "network": "tcp",
			"method": "aes-256-gcm", "password": password,
		}},
		"outbounds": []object{{"type": "direct", "tag": "origin"}},
		"route": object{"final": "origin", "rules": []object{
			{"inbound": "peer", "port": addr.Port, "ip_cidr": fixtureTarget + "/32", "action": "route",
				"outbound": "origin", "override_address": loopback},
			{"inbound": "peer", "port": addr.Port, "ip_cidr": loopback + "/32", "action": "route", "outbound": "origin"},
			{"inbound": "peer", "action": "reject"},
		}},
	})
	if err != nil {
		t.Fatal("cannot encode local peer")
	}
	decrypted := new(meter)
	peer, closePeer, err := boxmain.Create(peerData, func(ctx context.Context) {
		service.FromContext[adapter.Router](ctx).AppendTracker(decrypted)
	})
	if err != nil {
		t.Fatal("local encrypted peer startup failed")
	}
	defer peer.CloseWithTimeout(closePeer, 3*time.Second, func(...any) {}, false)
	// Keep the production parser's prohibition on loopback profiles intact.
	// Direct only this in-memory fixture's parsed peer to the local listener.
	profiles := parseProfiles([]string{fmt.Sprintf("ss://aes-256-gcm:%s@192.0.2.153:%d", password, peerPort)})
	if len(profiles) != 1 || profiles[0]["type"] != "shadowsocks" {
		t.Fatal("fixture profile rejected")
	}
	profiles[0]["server"] = loopback
	var device string
	preflightTest = t
	checkThroughDevice = func() {
		untouched()
		_, device = preflightPath(t, fixtureTarget)
		if existing[device] || !strings.HasPrefix(device, "utun") {
			t.Fatal("kernel did not select a new utun")
		}
		t.Log("kernel routed TEST-NET /32 over a new utun, proxy and default route unchanged")
		client := &http.Client{Timeout: 8 * time.Second, Transport: &http.Transport{
			Proxy: nil, DisableKeepAlives: true,
			DialContext: (&net.Dialer{LocalAddr: &net.TCPAddr{IP: net.ParseIP(fixtureAddress)}}).DialContext,
		}, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
		resp, err := client.Get(fmt.Sprintf("http://%s:%d/device", fixtureTarget, addr.Port))
		if err != nil {
			t.Fatal("unproxied request through utun failed")
		}
		body, err := io.ReadAll(io.LimitReader(resp.Body, 128))
		_ = resp.Body.Close()
		if err != nil || resp.StatusCode != http.StatusOK || string(body) != token ||
			through.Load() != 1 || health.Load() != 0 || decrypted.upload.Load() == 0 || decrypted.download.Load() == 0 {
			t.Fatal("local encrypted peer did not relay the challenge")
		}
		t.Log("unproxied challenge forwarded via encrypted loopback peer and returned intact")
	}
	defer func() {
		preflightTest, checkThroughDevice = nil, nil
		until := time.Now().Add(6 * time.Second)
		for {
			gw, nic := preflightPath(t, fixtureTarget)
			_, lookupErr := net.InterfaceByName(device)
			if gw == baseGW && nic == baseIF && (device == "" || lookupErr != nil) {
				break
			}
			if time.Now().After(until) {
				t.Fatal("tunnel teardown did not restore the route or interface")
			}
			time.Sleep(100 * time.Millisecond)
		}
		untouched()
		t.Log("adapter teardown restored original route, default route and system proxy unchanged")
	}()
	// check=true makes the adapter use only our loopback URL and terminate
	// after the normal authenticated 204 check. There is no fallback URL.
	err = preflightServe(profiles, origin.URL+"/ready", true, true, make(chan struct{}), connectionPolicy{session: true}, nil)
	if err != nil {
		if err == errNoInterface {
			t.Fatal("default interface monitor failed")
		}
		if err == errNoLatency {
			t.Fatal("authenticated loopback 204 failed")
		}
		t.Fatal("adapter startup failed")
	}
	if health.Load() == 0 || through.Load() != 1 || device == "" {
		t.Fatal("missing adapter readiness or tunnel evidence")
	}
	t.Log("production adapter authenticated loopback 204 passed")
}
