// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"encoding/base64"
	"encoding/json"
	"net/url"
	"strings"
	"testing"

	"ThroneCore/internal/boxmain"
)

// Exercise ThroneCore's pinned compiler, not just our own JSON representation.
func TestPinnedEngineAcceptsProfiles(t *testing.T) {
	base := "vless://" + exampleID + "@edge.example:443?"
	key := base64.RawURLEncoding.EncodeToString([]byte(strings.Repeat("z", 32)))
	extra := "{\"downloadSettings\":{\"address\":\"download.example\",\"port\":443,\"network\":\"xhttp\",\"security\":\"reality\",\"realitySettings\":{\"serverName\":\"download.example\",\"password\":\"" + key + "\"},\"xhttpSettings\":{\"path\":\"/download\",\"xPaddingBytes\":\"100-1000\"}}}"
	invalid := base + "security=reality&pbk=" + key + "&fp=not-a-valid-fingerprint"
	if len(parseProfiles([]string{invalid})) != 0 {
		t.Fatal("engine-incompatible link accepted")
	}
	for label, link := range map[string]string{
		"vless":           base + "security=tls&type=ws&path=%2Fn&mux=1",
		"vmess":           "vmess://tcp+tls:" + exampleID + "@edge.example:443?mux=1",
		"trojan":          "trojan://demo@edge.example:443?security=tls",
		"xhttp":           base + "security=reality&type=xhttp&pbk=" + key + "&sni=edge.example&extra=" + url.QueryEscape(extra),
		"vless-encrypted": base + "security=none&type=tcp&headerType=http&encryption=mlkem768x25519plus.native.1rtt." + key,
		"vmess-json":      "vmess://" + base64.RawStdEncoding.EncodeToString([]byte("{\"add\":\"edge.example\",\"port\":443,\"id\":\""+exampleID+"\",\"net\":\"tcp\",\"tls\":\"\",\"mux\":1}")),
	} {
		if got := parseProfiles([]string{invalid, link}); len(got) != 1 {
			t.Errorf("%s profile did not survive engine validation alone", label)
		}
	}
}

// Build the corresponding sing-box outbounds without starting a tunnel,
// changing network settings or contacting an external server.
func TestPinnedSingBoxProfiles(t *testing.T) {
	for name, link := range map[string]string{
		"ssh":       pinnedSSH(),
		"hysteria2": "hy2://pass@edge.example:2000-2010?obfs-password=fixture",
		"tuic":      "tuic://" + exampleID + ":fixture@edge.example?alpn=h3&congestion_control=bbr",
		"anytls":    "anytls://fixture@edge.example:443",
	} {
		members := parseProfiles([]string{link})
		if len(members) != 1 {
			t.Fatalf("%s rejected", name)
		}
		members[0]["tag"] = "member"
		raw, err := json.Marshal(object{
			"log": object{"disabled": true}, "outbounds": members,
			"dns":   object{"servers": []object{{"type": "local", "tag": "resolver"}}},
			"route": object{"default_domain_resolver": "resolver", "final": "member"},
		})
		if err != nil {
			t.Fatal(err)
		}
		if err := boxmain.Check(raw); err != nil {
			t.Errorf("%s config: %v", name, err)
		}
	}
}
