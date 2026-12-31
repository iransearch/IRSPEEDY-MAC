// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"runtime"
	"strings"
	"testing"
	"time"

	"ThroneCore/internal/boxmain"
)

// Real pinned Xray + mixed + selector + bridge. Loopback only. This exercises
// production lifecycle boundaries without creating an OS network interface.
func TestPoolLiveReplacement(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNoContent) }))
	defer server.Close()
	profile := object{"type": "xray", "protocol": "freedom", "settings": object{}}
	create := func(n int) *poolRuntime {
		profiles := make([]object, n)
		for i := range profiles {
			profiles[i] = profile
		}
		r, err := startPool(t.Context(), profiles, server.URL, false, true)
		if err != nil {
			t.Fatalf("fixture generation %d failed", n)
		}
		return r
	}
	p := &poolSession{active: create(1)}
	defer p.close()
	var ports reservations
	port, err := ports.allocate()
	if err != nil {
		t.Fatal("port allocation failed")
	}
	cfg := object{"log": object{"disabled": true}, "outbounds": []object{{"type": "irspeedy-main", "tag": "pool"}}, "inbounds": []object{}, "route": object{"final": "pool"}}
	addProbe(cfg, port, "fixture", "local")
	data, _ := json.Marshal(cfg)
	ports.release()
	engine, cancel, err := boxmain.Create(data, p.attach)
	if err != nil {
		t.Fatal("bridge start failed")
	}
	defer engine.CloseWithTimeout(cancel, time.Second, func(...any) {}, true)
	if p.bridge == nil {
		t.Fatal("missing main bridge")
	}
	path := &url.URL{Scheme: "http", Host: fmt.Sprintf("%s:%d", loopback, port), User: url.UserPassword("fixture", "local")}
	verify := func() {
		t.Helper()
		client := &http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(path), DisableKeepAlives: true}}
		defer client.CloseIdleConnections()
		if _, err := measureRoutes(t.Context(), client, []string{server.URL}, false); err != nil {
			t.Fatal("host listener lost its main route")
		}
	}
	verify()
	init := runtime.NumGoroutine()
	var before, after runtime.MemStats
	runtime.GC()
	runtime.ReadMemStats(&before)
	for i := 0; i < 5; i++ {
		old := p.active
		next := create(1 + i%2)
		if !next.validate(t.Context(), []string{server.URL}) || old.paths["pool"].Host == next.paths["pool"].Host {
			t.Fatal("stale candidate")
		}
		calls := 0
		retired, err := p.publish(next, func() bool { calls++; return calls == 1 || i != 1 })
		if err != nil || (p.active == old) != (i == 1) || p.bridge.Current() != p.active.selector || retired == p.active {
			t.Fatal("publication or rollback failed")
		}
		retired.close()
		verify()
	}
	if profile["type"] != "xray" || profile["tag"] != nil {
		t.Fatal("subscription modified")
	}
	if _, err := startPool(t.Context(), []object{{"type": "invalid"}}, server.URL, false, true); err == nil {
		t.Fatal("broken config accepted")
	}
	verify()
	// A corrupted bridge cannot be considered a successful rollback.
	other := create(1)

	if !p.bridge.Replace(p.active.selector, other.selector) {
		t.Fatal("fixture setup")
	}
	if _, err := p.publish(other, func() bool { return true }); err == nil {
		t.Fatal("missing safe owner teardown")
	}
	if !p.bridge.Replace(other.selector, p.active.selector) {
		t.Fatal("restore fixture")
	}
	other.close()
	end := time.Now().Add(2 * time.Second)
	for runtime.NumGoroutine() > init+20 && time.Now().Before(end) {
		time.Sleep(20 * time.Millisecond)
	}
	if n := runtime.NumGoroutine(); n > init+20 {
		t.Fatalf("unbounded goroutine growth %d to %d", init, n)
	}
	runtime.GC()
	runtime.ReadMemStats(&after)
	if after.HeapAlloc > before.HeapAlloc+16<<20 {
		t.Fatal("unexpected heap growth after retirement")
	}
	t.Logf("post-GC heap bytes before %d, after %d", before.HeapAlloc, after.HeapAlloc)
	t.Logf("live replacement goroutines, baseline %d, after five swaps %d", init, runtime.NumGoroutine())
}

func TestPoolPreservesTransportSettings(t *testing.T) {
	const base = "vless://" + exampleID + "@edge.example:443?security=tls&type="
	extra := `{"xmux":{"maxConcurrency":"8-16","hMaxRequestTimes":700,"hKeepAlivePeriod":30,"bad":"ignored"},"downloadSettings":{"address":"download.example","port":443,"security":"tls","network":"xhttp","xhttpSettings":{"path":"/download","xmux":{"maxConnections":2}}}}`
	profiles := parseProfiles([]string{base + "ws&path=%2Fa&mux=1", base + "xhttp&path=%2Fupload&extra=" + url.QueryEscape(extra)})
	if len(profiles) != 2 {
		t.Fatal("pinned Xray rejected MUX or XMUX")
	}
	before, _ := json.Marshal(profiles)
	for range 2 {
		var ports reservations
		var b transportBatch
		if err := b.prepare(&ports, shuffled(profiles), "member-", false); err != nil {
			t.Fatal("cannot rebuild transport")
		}
		ports.release()
		copy, _ := json.Marshal(b.out)
		for _, setting := range []string{"multiplex", "maxInnerConns", "xmux", "8-16", "maxConnections", "downloadSettings", "download.example", "/upload", "/download", "ws", "tls"} {
			if !strings.Contains(string(copy), setting) {
				t.Fatalf("transport setting %s dropped", setting)
			}
		}
		if strings.Contains(string(copy), "ignored") {
			t.Fatal("unsafe setting forwarded")
		}
		// Start the actual Xray instances twice, without dialing the fixture hosts.
		err := b.start(false)
		b.close()
		if err != nil {
			t.Fatal("cannot restore Xray transport")
		}
	}
	after, _ := json.Marshal(profiles)
	if string(before) != string(after) {
		t.Fatal("mutated input")
	}
	for _, bad := range []string{`{"maxConcurrency":1,"maxConnections":2}`, `{"maxConcurrency":"3-1"}`, `{"hKeepAlivePeriod":"invalid"}`, `{"maxConnections":-1}`} {
		if xhttpOptions(object{"mode": "auto"}, `{"xmux":`+bad+`}`, "") {
			t.Fatal("invalid XMUX option accepted")
		}
	}
}
