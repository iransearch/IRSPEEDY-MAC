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
	result := parseLinks([]string{vless + "#a", "invalid", vmess, vless + "#b"})
	if len(result) != 2 || result[0]["protocol"] != "vless" || result[1]["protocol"] != "vmess" {
		t.Fatal("order, filtering or deduplication")
	}
	for _, profile := range result {
		if profile["settings"].(object)["multiplex"].(object)["maxInnerConns"] != 8 || profile["mux"] != nil {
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
	if len(parseLinks(make([]string, 513))) != 0 {
		t.Fatal("oversized request")
	}
}

func TestVMessFormsAndExplicitMux(t *testing.T) {
	legacy := "vmess://" + base64.RawStdEncoding.EncodeToString([]byte(
		"{\"v\":1,\"add\":\"node.example\",\"port\":443,\"id\":\""+exampleID+"\",\"net\":\"ws\",\"host\":\" /legacy ; front.example \",\"scy\":\"null\"}"))
	node := parseProfile(legacy + "?mux=1")
	ws := node["streamSettings"].(object)["wsSettings"].(object)
	settings := node["settings"].(object)
	if ws["host"] != "front.example" || ws["path"] != "/legacy" || settings["security"] != "auto" || settings["multiplex"] == nil {
		t.Fatal("legacy VMess")
	}
	kit := "vmess://" + base64.RawStdEncoding.EncodeToString([]byte("auto:"+exampleID+"@edge.example:443")) + "?mux=1"
	for _, url := range []string{"vmess://tcp+tls:" + exampleID + "@node.example:443?mux=1", kit} {
		n := parseProfile(url)
		s := n["settings"].(object)
		if s["id"] != exampleID || s["multiplex"] == nil || s["vnext"] != nil {
			t.Fatal("VMess URI")
		}
	}
	vless := "vless://" + exampleID + "@node.example:443?"
	for _, q := range []string{"type=ws", "mux=0", "type=xhttp&mux=1", "flow=xtls-rprx-vision&mux=1"} {
		n := parseProfile(vless + q)
		if n["settings"].(object)["multiplex"] != nil {
			t.Fatal("unrequested or conflicting mux")
		}
	}
}

func TestXHTTPHeaderParity(t *testing.T) {
	base := "vless://" + exampleID + "@edge.example:443?type=xhttp&security=tls&path=%2Fa"
	extra := "{\"headers\":{\"X-Original\":\"ignored\"},\"xPaddingBytes\":\"100-1000\",\"xPaddingObfsMode\":true,\"downloadSettings\":{\"address\":\"download.example\",\"port\":443,\"network\":\"xhttp\",\"security\":\"tls\",\"tlsSettings\":{\"serverName\":\"download.example\",\"certificates\":[{\"certificateFile\":\"ignored\"}]},\"xhttpSettings\":{\"extra\":{\"headers\":{\"User-Agent\":\"Download+%2F\"}}}}}"
	value := "Example/1.0 C++ + %25 %2F & = فارسی"
	n := parseProfile(base + "&extra=" + url.QueryEscape(extra) + "&headers=" + url.QueryEscape("User-Agent|"+value+"|X-Empty|"))
	opts := n["streamSettings"].(object)["xhttpSettings"].(object)
	h := opts["headers"].(map[string]string)
	if h["User-Agent"] != value || len(h) != 2 || h["X-Empty"] != "" || opts["xPaddingObfsMode"] != true {
		t.Fatal("quoted headers")
	}
	nested := opts["downloadSettings"].(object)
	if nested["tlsSettings"].(object)["certificates"] != nil || nested["xhttpSettings"].(object)["headers"].(map[string]string)["User-Agent"] != "Download+%2F" {
		t.Fatal("restricted download settings")
	}
	for _, bad := range []string{"X-Missing", "User-Agent|test\nFoo", "Host|example", "Connection|keep-alive", "X-First|a|x-first|b"} {
		if parseProfile(base+"&headers="+url.QueryEscape(bad)) != nil {
			t.Fatal("invalid headers allowed")
		}
	}
	for _, bad := range []string{
		strings.Replace(extra, "\"certificates\"", "\"allowInsecure\":true,\"certificates\"", 1),
		strings.Replace(extra, "100-1000", "2-2000000000", 1),
		strings.Replace(extra, "Download+%2F", "download\\r\\nX-Injected: true", 1),
	} {
		if parseProfile(base+"&extra="+url.QueryEscape(bad)) != nil {
			t.Fatal("invalid nested options accepted")
		}
	}
}

// Syntactically valid synthetic public host key, no private key material.
func pinnedSSH() string {
	wire := "\x00\x00\x00\x0bssh-ed25519\x00\x00\x00\x20" + strings.Repeat("x", 32)
	return "ssh://example@edge.example?u=fixture&hostkey=" + url.QueryEscape("ssh-ed25519 "+base64.StdEncoding.EncodeToString([]byte(wire)))
}

func TestPinnedSSHAndPortRanges(t *testing.T) {
	node := parseProfile(pinnedSSH() + "&private_key_path=discard")
	if node["type"] != "ssh" || node["user"] != "fixture" || node["server_port"] != 22 || node["private_key_path"] != nil || len(node["host_key"].([]string)) != 1 {
		t.Fatal("SSH host key pin missing or arbitrary key path accepted")
	}
	for _, pair := range []string{"edge.example:2000-2010?obfs-password=pass", "[2001:db8::1]:443?mport=2000-2010&amp;obfs-password=pass"} {
		n := parseProfile("hy2://pass@" + pair)
		if n["server_port"] != nil || n["server_ports"].([]string)[0] != "2000:2010" || n["obfs"].(object)["type"] != "salamander" {
			t.Fatal("invalid Hysteria2 range")
		}
	}
	for _, bad := range []string{
		"hy2://pass@edge.example:0-1000", "hy2://pass@edge.example:5000-4000",
		"hy2://pass@edge.example:443?mport=5-65536", "ssh://pass@edge.example?u=fixture",
		"ssh://pass@edge.example?u=user&hostkey=untrusted", "ssh://pass@edge.example?hostkey=ssh-ed25519%20bad",
		"tuic://" + exampleID + ":pass@node.example?allow_insecure=true",
		"vless://" + exampleID + "@edge.example:443?security=tls&fp=unsafe",
		"vless://" + exampleID + "@edge.example:443?security=tls&pcs=bad",
		"vless://" + exampleID + "@edge.example:443?security=tls&Security=none",
	} {
		if parseProfile(bad) != nil {
			t.Fatal("invalid option accepted")
		}
	}
}
