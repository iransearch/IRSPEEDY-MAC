// SPDX-License-Identifier: GPL-3.0-only
// This restricted command-line adapter is built inside the pinned ThroneCore module.
package main

import (
	"bufio"
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/signal"
	"syscall"
	"time"

	"ThroneCore/internal/boxmain"
	_ "ThroneCore/internal/distro/all"
	"ThroneCore/internal/netmon"
	"ThroneCore/internal/xray"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing/common/control"
	"github.com/sagernet/sing/service"
)

type object = map[string]any

const loopback = "127.0.0.1"

var failed = errors.New("connection failed")
var errNoInterface = errors.New("no default interface")

// Only explicit adapter frames may reach the owner. Throne's network
// monitor can print diagnostics before READY, which would otherwise close
// the owner's pipe before the core can report its network exit status.
var protocolOutput = os.Stdout

func isolateProtocol(stdout *os.File) (*os.File, error) {
	discard, err := os.OpenFile(os.DevNull, os.O_WRONLY, 0)
	if err != nil {
		return nil, err
	}
	defer discard.Close()
	original := int(stdout.Fd())
	fd, err := syscall.Dup(original)
	if err != nil {
		return nil, err
	}
	syscall.CloseOnExec(fd)
	// Redirect the descriptor itself, including cached writers and C code.
	if err := syscall.Dup2(int(discard.Fd()), original); err != nil {
		syscall.Close(fd)
		return nil, err
	}
	return os.NewFile(uintptr(fd), "protocol"), nil
}

// Keep one-shot measurements inside a pool, without an auto-selector
// racing the foreground request with its own background benchmark.
func routePool(tag string, members []string, target string) object {
	if len(members) == 1 {
		return object{"type": "selector", "tag": tag, "outbounds": members}
	}
	// Input order is the prior produced by the catalog. Keep a healthy
	// route for new flows. Fail over on dial errors or measured degradation,
	// without breaking existing downloads or favoring any protocol.
	return object{
		"type": "auto-selector", "tag": tag, "outbounds": members,
		"url": target, "interval": "120s", "bench_interval": "900s", "watch_interval": "30s",
		"active_size": min(8, len(members)), "expected": min(3, len(members)), "sampling": 10,
		"concurrency": 4, "timeout": "4s", "dial_retries": 2, "fail_tolerance": 0.2,
		"tolerance": 50, "balance": false, "passive": object{"enabled": true},
	}
}

func waitForNetwork(stop <-chan struct{}, ready func() bool) error {
	// macOS can publish the first usable path asynchronously after Start.
	ticker := time.NewTicker(100 * time.Millisecond)
	defer ticker.Stop()
	timeout := time.NewTimer(3 * time.Second)
	defer timeout.Stop()
	for !ready() {
		select {
		case <-stop:
			return context.Canceled
		case <-timeout.C:
			return errNoInterface
		case <-ticker.C:
		}
	}
	return nil
}

// Reserve all the ephemeral ports together so two members never share a port.
// The core itself must bind them. A race with another listener fails startup.
type reservations []net.Listener

func (r *reservations) allocate() (int, error) {
	l, err := net.Listen("tcp4", loopback+":0")
	if err != nil {
		return 0, err
	}
	*r = append(*r, l)
	return l.Addr().(*net.TCPAddr).Port, nil
}

func (r *reservations) release() {
	for _, l := range *r {
		_ = l.Close()
	}
	*r = nil
}

// Build the actual device configuration without opening a TUN or changing
// routes, so release tests can check it against the pinned engine.
func configureTUN(config object) {
	config["inbounds"] = []object{
		{"type": "tun", "tag": "device", "auto_route": true, "strict_route": true,
			"address":               []string{"172.19.0.1/30", "fdfe:dcba:9876::1/126"},
			"route_exclude_address": []string{"127.0.0.0/8", "::1/128"}, "mtu": 1400},
	}
	config["dns"] = object{"servers": []object{
		{"type": "https", "tag": "secure", "server": "8.8.8.8",
			"tls": object{"enabled": true, "server_name": "dns.google"}, "detour": "pool"},
		{"type": "udp", "tag": "dns-direct", "server": "9.9.9.9"},
	}, "final": "secure"}
	config["route"] = object{"final": "pool", "auto_detect_interface": true,
		"default_domain_resolver": "dns-direct"}
}

func addProbe(config object, port int, name, pass string) {
	config["inbounds"] = append(config["inbounds"].([]object), object{
		"type": "mixed", "tag": "probe", "listen": loopback, "listen_port": port,
		"users": []object{{"username": name, "password": pass}},
	})
}

// Xray profiles each get one authenticated loopback bridge and one exact
// inbound rule. The outer Throne selector is the only balancing layer.
func serve(profiles []object, target string, check, tun bool, stop <-chan struct{}, policy connectionPolicy, commands <-chan string) error {
	if len(profiles) == 0 || len(profiles) > 512 {
		return failed
	}
	var ports reservations
	defer ports.release()
	port, err := ports.allocate()
	if err != nil {
		return err
	}
	var in, out, rules, endpoints, nodes []object
	var ai []object
	if policy.Smart {
		ai = parseProfiles(policy.AI)
	}
	var members, smartMembers []string
	allWireGuard := true
	for i, profile := range append(profiles, ai...) {
		if i < len(profiles) && profile["type"] != "wireguard" {
			allWireGuard = false
		}
		tag := fmt.Sprintf("member-%d", i)
		profile["tag"] = tag
		switch profile["type"] {
		case "wireguard":
			endpoints = append(endpoints, profile)
		case "shadowsocks", "tuic", "anytls", "hysteria2", "ssh":
			nodes = append(nodes, profile)
		case "xray":
			delete(profile, "type")
			protocol, _ := profile["protocol"].(string)
			if protocol != "vmess" && protocol != "vless" && protocol != "trojan" && !(check && protocol == "freedom") {
				return failed
			}
			n, err := ports.allocate()
			if err != nil {
				return err
			}
			user, pass := rand.Text(), rand.Text()
			gate := "gate-" + tag
			in = append(in, object{
				"tag": gate, "listen": loopback, "port": n, "protocol": "socks",
				"settings": object{"auth": "password", "udp": true, "ip": loopback,
					"accounts": []object{{"user": user, "pass": pass}}},
			})
			out = append(out, profile)
			rules = append(rules, object{"type": "field", "inboundTag": []string{gate}, "outboundTag": tag})
			nodes = append(nodes, object{"type": "socks", "tag": tag, "server": loopback,
				"server_port": n, "version": "5", "username": user, "password": pass})
		default:
			return failed
		}
		if i < len(profiles) {
			members = append(members, tag)
		} else {
			smartMembers = append(smartMembers, tag)
		}
	}

	outbounds := []object{routePool("pool", members, target)}
	if len(smartMembers) > 0 {
		outbounds = append(outbounds, routePool("ai-pool", smartMembers, target))
	}
	config := object{
		"log":       object{"disabled": true},
		"inbounds":  []object{{"type": "mixed", "listen": loopback, "listen_port": port, "tag": "local"}},
		"outbounds": append(outbounds, nodes...),
		"dns":       object{"servers": []object{{"type": "local", "tag": "dns-direct"}}},
		"route":     object{"final": "pool", "default_domain_resolver": "dns-direct"},
	}
	// The health endpoint is itself a Smart IP suffix. Isolate health
	// probes so an AI or direct success can never validate the main pool.
	probePort := port
	name, pass := rand.Text(), rand.Text()
	auth := url.UserPassword(name, pass)
	if tun {
		netmon.Start()
		if err := waitForNetwork(stop, func() bool { return netmon.DefaultInterface() != nil }); err != nil {
			return err
		}
		configureTUN(config)
	} else {
		probePort, err = ports.allocate()
		if err != nil {
			return err
		}
	}
	addProbe(config, probePort, name, pass)
	state, err := policy.compile(config, tun, len(smartMembers) > 0, allWireGuard)
	if err != nil {
		return err
	}
	if len(endpoints) > 0 {
		config["endpoints"] = endpoints
	}
	data, err := json.Marshal(config)
	if err != nil {
		return err
	}
	ports.release()
	var stack xray.Stack
	if len(out) > 0 {
		sidecar, err := json.Marshal(object{
			"log": object{"loglevel": "none"}, "inbounds": in, "outbounds": out,
			"routing": object{"rules": rules},
		})
		if err != nil {
			return err
		}
		options := xray.StackOptions{NeedXray: true, Config: string(sidecar)}
		if tun {
			options.DNSStrategy = "ForceIP"
			options.Egress = func() (string, uint32) {
				if iface := netmon.DefaultInterface(); iface != nil {
					return iface.Name, 0
				}
				return "", 0
			}
			netmon.Monitor().RegisterCallback(func(iface *control.Interface, _ int) {
				name := ""
				if iface != nil {
					name = iface.Name
				}
				for _, instance := range stack.Instances() {
					instance.SetEgress(name, 0)
				}
			})
		}
		if err := stack.Start(options); err != nil {
			return err
		}
		defer stack.Close()
	}
	usage := &meter{hotspot: state.hotspot}
	engine, cancel, err := boxmain.Create(data, func(ctx context.Context) {
		stack.PublishBoxContext(ctx)
		service.FromContext[adapter.Router](ctx).AppendTracker(usage)
	}, state.shield.install)
	if err != nil {
		return err
	}
	defer engine.CloseWithTimeout(cancel, 2*time.Second, func(...any) {}, false)
	sharing := &shareController{engine: engine}
	defer sharing.stop()

	// A bound socket alone is not evidence that the remote service works.
	proxy := &url.URL{User: auth, Scheme: "http", Host: fmt.Sprintf("%s:%d", loopback, probePort)}
	client := &http.Client{Transport: &http.Transport{
		Proxy: http.ProxyURL(proxy), IdleConnTimeout: 8 * time.Second,
	}}
	defer client.CloseIdleConnections()
	targets := []string{target}
	if !check {
		targets = append(targets, backupURL)
	}
	ctx, finish := context.WithCancel(context.Background())
	defer finish()
	go func() {
		select {
		case <-stop:
			finish()
		case <-ctx.Done():
		}
	}()
	attempts := 1
	if policy.session && !check {
		attempts = 3
	}
	for i := 0; i < attempts; i++ {
		delay, err := measureRoutes(ctx, client, targets, !policy.session || check)
		if ctx.Err() != nil {
			return nil
		}
		if err != nil {
			continue
		}
		if check {
			fmt.Fprintln(protocolOutput, "ThroneCore loopback check passed")
			return nil
		}
		if tun {
			port = 0
		}
		if policy.Share != nil && sharing.start(*policy.Share) != nil {
			return failed
		}
		fmt.Fprintf(protocolOutput, "READY %d %d\n", port, max(1, delay.Milliseconds()))
		if !policy.session {
			// The Flutter owner validates READY while the child is alive,
			// then immediately closes stdin. Do not start a heartbeat.
			select {
			case <-stop:
			case <-time.After(8 * time.Second):
			}
			return nil
		}
		return usage.monitor(client, targets, state, stop, commands, proxy, sharing)
	}
	return errNoLatency
}

func run() error {
	boxmain.DisableColor()
	stop := make(chan struct{})
	if len(os.Args) == 2 && os.Args[1] == "--self-test" {
		s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			w.WriteHeader(http.StatusNoContent)
		}))
		defer s.Close()
		return serve([]object{{"type": "xray", "protocol": "freedom", "settings": object{}}}, s.URL, true, false, stop, connectionPolicy{session: true}, nil)
	}
	tun := len(os.Args) == 2 && os.Args[1] == "--tun"
	if (len(os.Args) != 1 && !tun) || (os.Geteuid() == 0) != tun {
		return failed
	}
	// The profile is never placed in argv, the environment or a file. EOF
	// from the Flutter process ends the session even if that process crashed.
	input := bufio.NewReader(os.Stdin)
	line, err := initialFrame(input)
	if err != nil {
		return err
	}
	request, err := readRequest(line, tun)
	if err != nil {
		return err
	}
	signals := make(chan os.Signal, 1)
	signal.Notify(signals, os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
	done := make(chan struct{})
	var commands chan string
	if request.Policy.session {
		commands = make(chan string, 8)
	}
	go func() { readControls(input, commands); close(done) }()
	go func() {
		select {
		case <-signals:
		case <-done:
		}
		close(stop)
		// Startup can stall in a resolver outside the lifetime of the app.
		time.AfterFunc(6*time.Second, func() { os.Exit(1) })
	}()
	return serve(parseProfiles(request.Links), probeURL, false, tun, stop, request.Policy, commands)
}

func main() {
	output, err := isolateProtocol(os.Stdout)
	if err != nil {
		os.Exit(1)
	}
	protocolOutput = output
	defer output.Close()
	if err := run(); err != nil {
		if len(os.Args) == 2 && os.Args[1] == "--self-test" {
			fmt.Fprintln(os.Stderr, "Loopback test:", err)
		}
		// Only closed status codes cross the privileged boundary.
		if errors.Is(err, errNoInterface) {
			os.Exit(20)
		}
		if errors.Is(err, errNoLatency) {
			os.Exit(21)
		}
		// Core errors may contain the entire input profile.
		os.Exit(1)
	}
}
