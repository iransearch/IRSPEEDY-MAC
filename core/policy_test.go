// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"net/netip"
	"regexp"
	"strings"
	"testing"
)

func TestRequestBoundary(t *testing.T) {
	for _, tc := range []struct {
		data    string
		tun, ok bool
	}{
		{`["node"]`, false, true},
		{`["node"]`, true, false},
		{`{"links":["node"],"policy":{"smart":true,"ai":["ai"]}}`, true, true},
		{`{"links":["node"],"policy":{"apps":["/Applications/A.app"]}}`, false, false},
		{`{"links":["node"],"policy":{"apps":["/Applications/A.app"],"gaming":true}}`, true, false},
		{`{"links":["node"],"policy":{"perApp":true}}`, true, false},
		{`{"links":["node"],"policy":{"perApp":true,"apps":["/usr/bin/curl"]}}`, true, true},
		{`{"links":["node"],"policy":{"perApp":true,"apps":["/usr/bin/curl"]}}`, false, false},
		{`{"links":["node"],"policy":{"share":{"listen":"0.0.0.0"}}}`, true, false},
		{`{"links":["node"],"policy":{"outbounds":[]}}`, false, false},
		{`{"links":["node"]}{}`, true, false},
		{`{"links":["node\ncontrol"]}`, true, false},
		{`{"links":[]}`, false, false},
		{`{"links":["node"],"policy":{"gaming":true}}`, false, false},
	} {
		if _, err := readRequest([]byte(tc.data), tc.tun); (err == nil) != tc.ok {
			t.Errorf("validation mismatch %s", tc.data)
		}
	}
}

func TestBoundedDestinations(t *testing.T) {
	rules, err := destinationRules([]string{"ExAMPLE.Org", "192.0.2.5/24", "2001:db8::1"}, "pool")
	if err != nil || len(rules) != 2 || rules[0]["domain_suffix"].([]string)[0] != "example.org" {
		t.Fatal("domain route")
	}
	nets := rules[1]["ip_cidr"].([]string)
	if nets[0] != "192.0.2.0/24" || nets[1] != "2001:db8::1/128" {
		t.Fatal("canonical network")
	}
	for _, invalid := range []string{"", "0.0.0.0/0", "127.0.0.300", "x:y.z", "x..com", "https://a.org", "*.com", "x.org:80", "host", "bad.-label", "/tmp/path", strings.Repeat("x", 64) + ".com"} {
		if _, err := destinationRules([]string{invalid}, "direct"); err == nil {
			t.Errorf("accepted %q", invalid)
		}
	}
}

func TestAppHelpersAndUnknownPaths(t *testing.T) {
	items, err := appPatterns([]string{"/Applications/Speed (QA)+.app", "/Applications/Safari.app"})
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		path    string
		protect bool
	}{
		{"/Applications/Speed (QA)+.app/Contents/Frameworks/Child.app/Contents/MacOS/Child", true},
		{"/System/Volumes/Data/Applications/Speed (QA)+.app/Contents/MacOS/Speed", true},
		{"/private/var/folders/xy/AppTranslocation/temporary/d/Test.app/Contents/MacOS/Test", true},
		{"/Applications/Speed (QA)+.app-copy/Contents/MacOS/Speed", false},
		{"/System/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari", true},
		{"/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.Networking.xpc/Contents/MacOS/com.apple.WebKit.Networking", true},
		{"/Applications/Other.app/Contents/MacOS/Other", false},
	} {
		got := false
		for _, pattern := range items {
			if regexp.MustCompile(pattern).MatchString(tc.path) {
				got = true
			}
		}
		if got != tc.protect {
			t.Errorf("wrong app classification %s", tc.path)
		}
	}
	for _, path := range []string{"/", "../x.app", "/a/../x.app", "/etc/passwd", "/x\n.app", "//x.app"} {
		if _, err := appPatterns([]string{path}); err == nil {
			t.Errorf("accepted %q", path)
		}
	}
}

func sampleConfig() object {
	return object{
		"log": object{"disabled": true},
		"inbounds": []object{
			{"type": "mixed", "tag": "device", "listen": "127.0.0.1"},
			{"type": "mixed", "tag": "probe", "listen": "127.0.0.1"},
		},
		"outbounds": []object{{"type": "direct", "tag": "pool"}, {"type": "direct", "tag": "ai-pool"}},
		"dns":       object{"servers": []object{{"type": "local", "tag": "dns-direct"}}},
		"route":     object{"final": "pool", "default_domain_resolver": "dns-direct"},
	}
}

func TestSplitRules(t *testing.T) {
	cfg := sampleConfig()
	p := connectionPolicy{Apps: []string{"/Applications/Browser.app"}}
	_, err := p.compile(cfg, true, false, true)
	if err != nil {
		t.Fatal(err)
	}
	rules := cfg["route"].(object)["rules"].([]object)
	if len(rules) != 5 || rules[1]["action"] != "hijack-dns" || rules[2]["ip_version"] != 6 || cfg["dns"].(object)["strategy"] != "ipv4_only" {
		t.Fatal("split DNS/IPv6")
	}
	direct := rules[3]
	if direct["outbound"] != "direct" || direct["mode"] != "and" || rules[4]["outbound"] != "pool" {
		t.Fatal("unexpected fallback")
	}
	clauses := direct["rules"].([]object)
	if clauses[0]["inbound"] != "device" || clauses[0]["process_path_regex"] != "^/" || clauses[1]["invert"] != true {
		t.Fatal("unknown owner can leave VPN")
	}
}

func TestGamingAndSmartIPOrder(t *testing.T) {
	p := connectionPolicy{Gaming: true, Smart: true, VPN: []string{"always.example"}, Direct: []string{"example.org"}}
	for _, haveAI := range []bool{false, true} {
		cfg := sampleConfig()
		_, err := p.compile(cfg, true, haveAI, false)
		if err != nil {
			t.Fatal(err)
		}
		rules := cfg["route"].(object)["rules"].([]object)
		if rules[0]["inbound"] != "probe" || rules[0]["outbound"] != "pool" || rules[1]["action"] != "hijack-dns" || rules[2]["action"] != "sniff" {
			t.Fatal("health or DNS bypass")
		}
		if rules[3]["outbound"] != "pool" || rules[5]["outbound"] != "direct" || rules[6]["inbound"] != "device" || rules[6]["outbound"] != "direct" {
			t.Fatal("game route precedence")
		}
		if haveAI && rules[4]["outbound"] != "ai-pool" || !haveAI && rules[4]["action"] != "reject" {
			t.Fatal("AI must never silently use the ordinary pool")
		}
	}
}

func TestLANAndHotspotAreScoped(t *testing.T) {
	for _, address := range []string{"0.0.0.0", "127.0.0.1", "1.1.1.1", "169.254.1.1", "::1", "fc00::1", "localhost"} {
		if _, err := lookupLAN(address, false); err == nil {
			t.Errorf("accepted %s", address)
		}
	}
	if !bridgePattern.MatchString("bridge100") || bridgePattern.MatchString("en0") || bridgePattern.MatchString("bridge1") {
		t.Fatal("unsafe hotspot selection")
	}
	lease := lanLease{name: "bridge100", addr: netip.MustParseAddr("192.168.2.1"), subnet: netip.MustParsePrefix("192.168.2.0/24")}
	if !lease.client(netip.MustParseAddr("192.168.2.3")) || lease.client(lease.addr) || lease.client(netip.MustParseAddr("192.168.3.5")) {
		t.Fatal("downstream scope")
	}
	rule := hotspotRule(lease)
	if rule["outbound"] != "pool" || rule["rules"].([]object)[1]["invert"] != true {
		t.Fatal("hotspot escape")
	}
	var rules []object
	appendLANRules(&rules)
	if rules[0]["action"] != "reject" || rules[1]["rules"].([]object)[1]["auth_user"] != "irspeedy" || rules[2]["rules"].([]object)[1]["invert"] != true || rules[4]["action"] != "resolve" || rules[5]["ip_is_private"] != true {
		t.Fatal("LAN network scope")
	}
}

func TestDedicatedAppMode(t *testing.T) {
	r, err := readRequest([]byte(`{"links":["node"],"policy":{"perApp":true,"apps":["/Users/Name/Tools/example+tool"],"vpn":["always.example"],"smart":true}}`), true)
	if err != nil || !r.Policy.session {
		t.Fatal("session flag")
	}
	cfg := sampleConfig()
	_, err = r.Policy.compile(cfg, true, true, false)
	if err != nil || cfg["route"].(object)["find_process"] != true {
		t.Fatal("routing unavailable")
	}
	if len(cfg["inbounds"].([]object)) != 2 {
		t.Fatal("policy unexpectedly opens a sharing socket")
	}
	for _, rule := range cfg["route"].(object)["rules"].([]object) {
		if rule["outbound"] == "ai-pool" || rule["domain_suffix"] != nil && rule["outbound"] == "pool" {
			t.Fatal("unselected app would enter secure route")
		}
		if rule["outbound"] == "direct" {
			sub := rule["rules"].([]object)
			if sub[0]["process_path_regex"] != "^/" || sub[1]["invert"] != true {
				t.Fatal("unknown app exposed")
			}
			selected := regexp.MustCompile(sub[1]["process_path_regex"].([]string)[1])
			if !selected.MatchString("/Users/Name/Tools/example+tool") || selected.MatchString("/Users/Name/Tools/example+tool-helper") {
				t.Fatal("literal executable mode")
			}
			return
		}
	}
	t.Fatal("missing application bypass")
}
