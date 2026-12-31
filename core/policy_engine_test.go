// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"testing"
	"time"

	"ThroneCore/internal/boxmain"
	"github.com/sagernet/sing-box/adapter"
	R "github.com/sagernet/sing-box/route/rule"
)

// Parse the generated policy with the actual pinned core. The synthetic
// 'device' input is a mixed socket, so no test registers a TUN or OS proxy.
func TestEnginePolicySchema(t *testing.T) {
	for _, p := range []connectionPolicy{
		{Apps: []string{"/Applications/Speed (QA)+.app"}, Smart: true, VPN: []string{"test.org", "2001:db8::/32"}},
		{Gaming: true, Smart: true, Direct: []string{"example.org", "192.0.2.0/24"}},
	} {
		cfg := sampleConfig()
		if _, err := p.compile(cfg, true, true, true); err != nil {
			t.Fatal(err)
		}
		raw, err := json.Marshal(cfg)
		if err != nil {
			t.Fatal(err)
		}
		if err := boxmain.Check(raw); err != nil {
			t.Fatal(err)
		}
	}
}

// Use the pinned engine's compiled matchers against synthetic metadata,
// without privileged network changes or relying on a particular user account.
func TestCompiledRoutingDecisions(t *testing.T) {
	p := connectionPolicy{session: true, Apps: []string{"/Applications/Speed (QA)+.app", "/usr/bin/curl"}, Smart: true, Shield: []string{"category-gambling", "google-ads"}, VPN: []string{"always.example"}}
	cfg := sampleConfig()
	policy, err := p.compile(cfg, true, true, false)
	if err != nil {
		t.Fatal(err)
	}
	// Only ephemeral test sockets on 127.0.0.1. Supply LAN clients via
	// metadata to exercise public, private, missing-auth and rebound cases.
	lease := lanLease{subnet: netip.MustParsePrefix("192.168.3.0/24"), addr: netip.MustParseAddr("192.168.3.1")}
	raw, err := json.Marshal(cfg)
	if err != nil {
		t.Fatal(err)
	}
	engine, cancel, err := boxmain.Create(raw, nil, policy.shield.install)
	if err != nil {
		t.Fatal(err)
	}
	defer engine.CloseWithTimeout(cancel, 2*time.Second, func(...any) {}, false)
	assert := func(meta adapter.InboundContext, expected string) {
		t.Helper()
		decision := "pool"
		for _, rule := range engine.Router().Rules() {
			meta.ResetRuleCache()
			if rule.Match(&meta) && adapter.IsFinalAction(rule.Action()) {
				decision = rule.Action().Type()
				if route, ok := rule.Action().(*R.RuleActionRoute); ok {
					decision = route.Outbound
				}
				break
			}
		}
		if decision != expected {
			t.Errorf("got %s, expected %s for %s / %s / %s", decision, expected, meta.Inbound, meta.Domain, meta.Source.Addr)
		}
	}
	meta := adapter.InboundContext{Inbound: "device", Network: "tcp", Domain: "other.example"}
	meta.Destination.Port = 443
	assert(meta, "pool")
	meta.ProcessInfo = &adapter.ConnectionOwner{ProcessPaths: []string{"/Applications/Other.app/Contents/MacOS/Other"}}
	assert(meta, "direct")
	meta.ProcessInfo.ProcessPaths = append(meta.ProcessInfo.ProcessPaths, "/Applications/Speed (QA)+.app/Contents/Frameworks/X.app/Contents/MacOS/X")
	assert(meta, "pool")
	meta.ProcessInfo.ProcessPaths = []string{"/usr/bin/curl-dev"}
	assert(meta, "direct")
	meta.ProcessInfo.ProcessPaths = []string{"/usr/bin/curl"}
	assert(meta, "pool")
	meta.Domain = "bet365.com"
	assert(meta, "reject")
	meta.Domain = "gemini.google.com"
	assert(meta, "ai-pool")
	meta.Inbound = "probe"
	assert(meta, "pool")
	lan := adapter.InboundContext{Inbound: "lan", Network: "tcp", User: "irspeedy"}
	lan.Destination.Port = 443
	lan.Destination.Fqdn = "alias.example"
	lan.DestinationAddresses = []netip.Addr{netip.MustParseAddr("1.1.1.1")}
	lan.Source.Addr = netip.MustParseAddr("8.8.8.8")
	assert(lan, "reject")
	lan.Source.Addr = netip.MustParseAddr("192.168.4.3")
	if lease.client(lan.Source.Addr) {
		t.Fatal("cross-subnet client accepted before authentication")
	}
	lan.Source.Addr = netip.MustParseAddr("192.168.3.3")
	if !lease.client(lan.Source.Addr) {
		t.Fatal("same subnet client refused")
	}
	assert(lan, "pool")
	lan.User = ""
	assert(lan, "reject")
	lan.User = "irspeedy"
	lan.DestinationAddresses = append(lan.DestinationAddresses, netip.MustParseAddr("127.0.0.1"))
	assert(lan, "reject")
}

func TestSignedEmbeddedShieldAndLoopback(t *testing.T) {
	var keys []string
	for key := range shieldFiles {
		keys = append(keys, key)
	}
	compiled, err := compileShield(keys)
	if err != nil || len(compiled.sets) != 10 || len(compiled.route) != 2 || len(compiled.dns) != 2 {
		t.Fatal("shield files failed validation")
	}
	if _, err := compileShield([]string{"../../external"}); err == nil {
		t.Fatal("unapproved rule data")
	}
	if _, err := compileShield([]string{"phishing", "phishing"}); err == nil {
		t.Fatal("duplicate rules")
	}
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNoContent) }))
	defer target.Close()
	// Forces all 10 SRS inputs through the live engine and control path.
	if err := serve([]object{{"type": "xray", "protocol": "freedom", "settings": object{}}}, target.URL, true, false, make(chan struct{}), connectionPolicy{session: true, Shield: keys, Smart: true}, nil); err != nil {
		t.Fatal(err)
	}
}

func TestMeterOnLivePipe(t *testing.T) {
	m := new(meter)
	local, remote := net.Pipe()
	defer local.Close()
	defer remote.Close()
	_ = local.SetDeadline(time.Now().Add(4 * time.Second))
	_ = remote.SetDeadline(time.Now().Add(4 * time.Second))
	c := m.RoutedConnection(t.Context(), local, adapter.InboundContext{Inbound: "device", ProcessInfo: &adapter.ConnectionOwner{ProcessPaths: []string{"/Applications/Browser.app/Contents/MacOS/Browser"}}}, nil, meterOutbound{"pool", nil})
	go func() {
		_, _ = remote.Write([]byte("abcd"))
		_, _ = io.ReadFull(remote, make([]byte, 2))
	}()
	if _, err := io.ReadFull(c, make([]byte, 4)); err != nil {
		t.Fatal(err)
	}
	if _, err := c.Write([]byte("xy")); err != nil {
		t.Fatal(err)
	}
	if m.report(2) != "STATS 4 2 2 0" {
		t.Fatal(m.report(2))
	}
	if m.usage.frame() != `APPS {"Browser":[4,2]}` {
		t.Fatal("TCP app counter")
	}
	flow := m.RoutedFlow(t.Context(), adapter.InboundContext{Inbound: "lan"}, nil, meterOutbound{"pool", nil})
	flow.CountForward(8)
	flow.CountReverse(16)
	if m.usage.frame() != `APPS {"Browser":[4,2],"__shared__":[8,16]}` || m.report(0) != "STATS 12 18 0 0" {
		t.Fatal("forwarded flow counter")
	}
	if m.observe(adapter.InboundContext{Inbound: "probe"}, meterOutbound{"pool", nil}) ||
		m.observe(adapter.InboundContext{Inbound: "device"}, meterOutbound{"direct", nil}) {
		t.Fatal("counted non-VPN traffic")
	}
}

func TestAppTableIncludesTrackedDirectOnlyOnce(t *testing.T) {
	m := new(meter)
	meta := adapter.InboundContext{Inbound: "device", ProcessInfo: &adapter.ConnectionOwner{ProcessPaths: []string{"/Applications/Browser.app/Contents/MacOS/Browser"}}}
	direct := meterOutbound{"direct", nil}
	up, down := m.counters(meta, direct)
	up[0].Add(1024)
	down[0].Add(2048)
	f := m.RoutedFlow(t.Context(), meta, nil, direct)
	f.CountForward(1)
	f.CountReverse(2)
	meta.Inbound = "probe"
	if a, b := m.counters(meta, direct); a != nil || b != nil || m.RoutedFlow(t.Context(), meta, nil, direct) != nil {
		t.Fatal("probe tracked")
	}
	if m.report(0) != "STATS 0 0 0 0" || m.usage.frame() != `APPS {"Browser":[1025,2050]}` {
		t.Fatal("incorrect direct traffic attribution")
	}
}

type meterOutbound struct {
	name string
	adapter.Outbound
}

func (m meterOutbound) Tag() string { return m.name }
