// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"strings"
	"testing"
	"time"

	"ThroneCore/internal/boxmain"
	M "github.com/sagernet/sing/common/metadata"
)

// Dedicated temporary runner. No default route, DNS, daemon, users or LAN.
func TestIsolatedTunnelOwnership(t *testing.T) {
	if os.Geteuid() != 0 {
		t.Fatal("requires isolated runner")
	}
	iface := func() int {
		interfaces, err := net.Interfaces()
		if err != nil {
			t.Fatal("interface enumeration")
		}
		for _, i := range interfaces {
			if !strings.HasPrefix(i.Name, "utun") {
				continue
			}
			addresses, _ := i.Addrs()
			for _, a := range addresses {
				if entry, ok := a.(*net.IPNet); ok && entry.IP.String() == "198.18.11.1" {
					return i.Index
				}
			}
		}
		return 0
	}
	if iface() != 0 {
		t.Fatal("address in use")
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNoContent) }))
	defer server.Close()
	echo, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal("UDP bind")
	}
	defer echo.Close()
	go func() {
		var b [64]byte
		for {
			n, addr, err := echo.ReadFrom(b[:])
			if err != nil {
				return
			}
			echo.WriteTo(b[:n], addr)
		}
	}()
	create := func(n int) *poolRuntime {
		profiles := make([]object, n)
		for i := range profiles {
			profiles[i] = object{"type": "xray", "protocol": "freedom", "settings": object{}}
		}
		r, err := startPool(t.Context(), profiles, server.URL, false, true)
		if err != nil {
			t.Fatal("generation start")
		}
		return r
	}
	p := &poolSession{active: create(1)}
	defer p.close()
	var ports reservations
	port, err := ports.allocate()
	if err != nil {
		t.Fatal("fixture allocation")
	}
	cfg := object{"log": object{"disabled": true}, "outbounds": []object{{"type": "irspeedy-main", "tag": "pool"}}}
	configureTUN(cfg)
	in := cfg["inbounds"].([]object)[0]
	in["auto_route"], in["strict_route"], in["dns_mode"] = false, false, "disabled"
	in["address"] = []string{"198.18.11.1/30"}
	delete(in, "route_exclude_address")
	addProbe(cfg, port, "fixture", "local")
	if _, err := (connectionPolicy{session: true}).compile(cfg, true, false, false); err != nil {
		t.Fatal("policy")
	}
	data, err := json.Marshal(cfg)
	if err != nil {
		t.Fatal("serialization")
	}
	ports.release()
	engine, stop, err := boxmain.Create(data, p.attach)
	if err != nil {
		t.Fatalf("TUN creation %T", err)
	}
	defer engine.CloseWithTimeout(stop, 2*time.Second, func(...any) {}, true)
	id := iface()
	if id == 0 || p.bridge == nil {
		t.Fatal("missing TUN or main")
	}
	proxy := &url.URL{Scheme: "http", Host: fmt.Sprintf("127.0.0.1:%d", port), User: url.UserPassword("fixture", "local")}
	verify := func() {
		t.Helper()
		if iface() != id {
			t.Fatal("TUN changed")
		}
		client := &http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(proxy), DisableKeepAlives: true}}
		defer client.CloseIdleConnections()
		if _, err := measureRoutes(t.Context(), client, []string{server.URL}, false); err != nil {
			t.Fatal("TCP")
		}
		ctx, cancel := context.WithTimeout(t.Context(), 4*time.Second)
		defer cancel()
		c, err := p.bridge.DialContext(ctx, "udp", M.ParseSocksaddr(echo.LocalAddr().String()))
		if err != nil {
			t.Fatal("UDP dial")
		}
		defer c.Close()
		c.SetDeadline(time.Now().Add(3 * time.Second))
		if _, err := c.Write([]byte("pool")); err != nil {
			t.Fatal("UDP write")
		}
		var buf [16]byte
		n, err := c.Read(buf[:])
		if err != nil || string(buf[:n]) != "pool" {
			t.Fatal("UDP echo")
		}
	}
	verify()
	for _, count := range []int{3, 1} {
		next := create(count)
		old, err := p.publish(next, func() bool { return true })
		if err != nil || old == next {
			t.Fatal("publication")
		}
		old.close()
		verify()
	}
	t.Log("same live utun and authenticated port, TCP and UDP verified across 1 -> 3 -> 1 members")
}
