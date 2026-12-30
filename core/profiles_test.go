// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"encoding/base64"
	"encoding/json"
	"net/url"
	"strings"
	"testing"
)

const exampleID = "7136e702-c7f2-4c48-b05c-ca375b3a7449"

func TestPoolAndMux(t *testing.T) {
	vless := "vless://" + exampleID + "@edge.example:443?security=tls&type=ws&host=edge.example&path=%2Fa&mux=1"
	vmess := "vmess://" + base64.RawStdEncoding.EncodeToString([]byte(`{"add":"server.example","id":"`+exampleID+`","net":"tcp","port":"443","tls":"tls","mux":1}`))
	result := parseProfiles([]string{vless + "#a", "invalid", vmess, vless + "#b"})
	if len(result) != 2 || result[0]["protocol"] != "vless" || result[1]["protocol"] != "vmess" {
		t.Fatal("order, filtering or deduplication")
	}
	for _, profile := range result {
		if profile["mux"].(object)["enabled"] != true {
			t.Fatal("missing Xray mux")
		}
	}
	ws := result[0]["streamSettings"].(object)["wsSettings"].(object)
	if ws["path"] != "/a" {
		t.Fatal("incorrect websocket path")
	}
}

func TestVPNShareAndWGQuery(t *testing.T) {
	key := base64.StdEncoding.EncodeToString([]byte(strings.Repeat("x", 32)))
	peerKey := base64.StdEncoding.EncodeToString([]byte(strings.Repeat("\xfb", 32)))
	s := "[Interface]\nPrivateKey = " + key + "\nAddress = 10.1.0.2/32\nJc = 4\nH1 = 1-3\nPostUp = untrusted\n" +
		"[Peer]\nPublicKey=" + peerKey + "\nEndpoint=edge.example:51820\nAllowedIPs=0.0.0.0/0\n"
	query := "wg://edge.example:51820?private_key=" + key + "&public_key=" + peerKey + "&address=10.1.0.2/32&Jc=4&H1=1-3&allowed_ips=0.0.0.0/0"
	one, _ := json.Marshal(parseProfile("vpn://" + base64.RawURLEncoding.EncodeToString([]byte(s))))
	two, _ := json.Marshal(parseProfile(query))
	if string(one) != string(two) || !strings.Contains(string(one), `"amnezia_wg"`) || strings.Contains(string(one), "untrusted") {
		t.Fatal("inconsistent AWG profile")
	}
	if parseProfile(query+"&Jc=8") != nil || parseProfile(query+"&i1=abc%0Aprivate_key") != nil {
		t.Fatal("unsafe or duplicate option")
	}
}

func TestSupportedLinks(t *testing.T) {
	for _, raw := range []string{
		"hysteria2://pass@server.example:443",
		"hy2://pass@server.example:443?obfs=salamander&obfs-password=pass",
		"tuic://" + exampleID + ":pass@server.example:443",
		"anytls://pass@server.example:443",
		"trojan://pass@server.example:443?security=tls",
		"ss://" + base64.RawURLEncoding.EncodeToString([]byte("aes-256-gcm:pass")) + "@server.example:443",
	} {
		if parseProfile(raw) == nil {
			t.Fatalf("rejected %s", strings.SplitN(raw, ":", 2)[0])
		}
	}
}

func TestRestrictedDownload(t *testing.T) {
	key := base64.RawURLEncoding.EncodeToString([]byte(strings.Repeat("y", 32)))
	extra := `{"downloadSettings":{"address":"other.example","port":443,"network":"xhttp","security":"reality","realitySettings":{"serverName":"other.example","password":"` + key + `"},"xhttpSettings":{"path":"/download"},"sockopt":{"interface":"unsafe"}}}`
	s := "vless://" + exampleID + "@edge.example:443?type=xhttp&security=reality&sni=edge.example&pbk=" + key + "&extra=" + url.QueryEscape(extra)
	raw, _ := json.Marshal(parseProfile(s))
	if !strings.Contains(string(raw), "other.example") || strings.Contains(string(raw), "unsafe") {
		t.Fatal("invalid nested settings")
	}
}

func TestRejectArbitraryConfig(t *testing.T) {
	for _, uri := range []string{
		`{"type":"direct"}`, "ssh://host:22", "vless://fake@server.example:443",
		"hysteria2://pass@127.0.0.1:443", "trojan://pass@edge.example:443?allowInsecure=1",
		"ss://method:pass@edge.example:443?plugin=arbitrary", "wg://invalid",
		"vless://" + exampleID + "@edge.example:443?type=unix",
		"trojan://pw@edge.example:443?type=ws&host=a%0Ab",
	} {
		if parseProfile(uri) != nil {
			t.Fatal("unsafe link accepted")
		}
	}
	if len(parseProfiles(make([]string, 513))) != 0 {
		t.Fatal("oversized request")
	}
}
