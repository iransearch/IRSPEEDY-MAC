// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"encoding/base64"
	"encoding/json"
	"net"
	"net/netip"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"unicode"
)

// Both the unprivileged proxy and the authenticated TUN service accept only
// share links. In particular, never pass caller-supplied JSON to either engine.
var hostPattern = regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9.-]{0,252}$`)
var uuidPattern = regexp.MustCompile(`(?i)^[0-9a-f]{8}-?[0-9a-f]{4}-?[0-9a-f]{4}-?[0-9a-f]{4}-?[0-9a-f]{12}$`)
var digits = regexp.MustCompile(`^[0-9]+(-[0-9]+)?$`)

func validHost(host string) bool {
	if addr, err := netip.ParseAddr(host); err == nil {
		return addr.Zone() == "" && addr.Unmap().IsGlobalUnicast()
	}
	return hostPattern.MatchString(host) && !strings.EqualFold(strings.TrimSuffix(host, "."), "localhost")
}

func text(v any) string {
	switch n := v.(type) {
	case string:
		return n
	case float64:
		return strconv.FormatFloat(n, 'f', -1, 64)
	case bool:
		return strconv.FormatBool(n)
	case []any:
		var list []string
		for _, x := range n {
			item, ok := x.(string)
			if !ok {
				return ""
			}
			list = append(list, item)
		}
		return strings.Join(list, ",")
	}
	return ""
}

func decode(s string) ([]byte, error) {
	s = strings.NewReplacer("-", "+", "_", "/").Replace(s)
	return base64.RawStdEncoding.DecodeString(strings.TrimRight(s, "="))
}

func clean(s string) bool {
	return len(s) <= 8192 && strings.IndexFunc(s, unicode.IsControl) < 0
}

func first(values ...string) string {
	for _, value := range values {
		if value != "" {
			return value
		}
	}
	return ""
}

func yes(v string) bool { return v == "1" || strings.EqualFold(v, "true") }

func parseProfiles(links []string) []object {
	if len(links) == 0 || len(links) > 512 {
		return nil
	}
	var profiles []object
	seen := map[string]bool{}
	for _, raw := range links {
		link, _, _ := strings.Cut(strings.TrimSpace(raw), "#")
		if link == "" || seen[link] || len(link) > 262144 {
			continue
		}
		seen[link] = true
		if p := parseProfile(link); p != nil {
			profiles = append(profiles, p)
		}
	}
	return profiles
}

func parseProfile(s string) object {
	scheme, payload, ok := strings.Cut(s, "://")
	if !ok {
		return nil
	}
	scheme = strings.ToLower(scheme)
	if scheme == "vpn" || scheme == "wireguard" || scheme == "wg" {
		return wireguard(scheme, payload)
	}
	params := map[string]string{}
	var host, user string
	var port int
	if scheme == "vmess" {
		bytes, err := decode(payload)
		var data object
		if err != nil || json.Unmarshal(bytes, &data) != nil {
			return nil
		}
		for k, v := range data {
			params[strings.ToLower(k)] = text(v)
		}
		host, user = params["add"], params["id"]
		port, _ = strconv.Atoi(params["port"])
		params["security"] = params["tls"]
		params["type"] = params["net"]
	} else {
		if (scheme == "ss" || scheme == "shadowsocks") && !strings.Contains(payload, "@") {
			bytes, err := decode(strings.TrimSuffix(payload, "/"))
			if err != nil {
				return nil
			}
			payload = string(bytes)
		}
		u, err := url.Parse(scheme + "://" + payload)
		if err != nil || u.User == nil {
			return nil
		}
		host = u.Hostname()
		port, _ = strconv.Atoi(u.Port())
		user, _ = url.PathUnescape(u.User.String())
		for key, values := range u.Query() {
			params[strings.ToLower(key)] = values[0]
		}
	}
	if !validHost(host) || port < 1 || port > 65535 || !clean(user) || user == "" {
		return nil
	}
	for key, value := range params {
		if !clean(value) || !clean(key) {
			return nil
		}
	}
	if yes(params["insecure"]) || yes(params["allowinsecure"]) || params["plugin"] != "" {
		return nil
	}
	node := object{"type": scheme, "server": host, "server_port": port}
	switch scheme {
	case "vmess", "vless", "trojan":
		return xrayProfile(scheme, user, host, port, params)
	case "ss", "shadowsocks":
		if !strings.Contains(user, ":") {
			b, err := decode(user)
			if err != nil {
				return nil
			}
			user = string(b)
		}
		method, pass, _ := strings.Cut(user, ":")
		if method == "" || method == "none" || !clean(user) || pass == "" {
			return nil
		}
		node["type"], node["method"], node["password"] = "shadowsocks", method, pass
		return node
	case "hy2", "hysteria2":
		node["type"], node["password"] = "hysteria2", user
		if params["obfs"] != "" {
			if params["obfs"] != "salamander" || params["obfs-password"] == "" {
				return nil
			}
			node["obfs"] = object{"type": "salamander", "password": params["obfs-password"]}
		}
	case "anytls":
		node["password"] = user
	case "tuic":
		id, pass, _ := strings.Cut(user, ":")
		if !uuidPattern.MatchString(id) || pass == "" {
			return nil
		}
		node["uuid"], node["password"] = id, pass
		node["congestion_control"] = first(params["congestion_control"], "cubic")
	default:
		return nil
	}
	tls := object{"enabled": true, "server_name": first(params["sni"], host)}
	if params["alpn"] != "" {
		tls["alpn"] = strings.Split(params["alpn"], ",")
	}
	node["tls"] = tls
	return node
}

func xrayProfile(kind, user, host string, port int, p map[string]string) object {
	security := first(p["security"], "none")
	if kind == "trojan" && p["security"] == "" {
		security = "tls"
	}
	transport := first(p["type"], "tcp")
	if transport == "raw" {
		transport = "tcp"
	}
	stream := object{"network": transport, "security": security}
	serverName := first(p["sni"], p["host"], host)
	switch security {
	case "tls":
		opts := object{"serverName": serverName}
		if p["fp"] != "" {
			opts["fingerprint"] = p["fp"]
		}
		if p["alpn"] != "" {
			opts["alpn"] = strings.Split(p["alpn"], ",")
		}
		stream["tlsSettings"] = opts
	case "reality":
		key, err := decode(p["pbk"])
		if err != nil || len(key) != 32 || !validHost(serverName) {
			return nil
		}
		stream["realitySettings"] = object{"serverName": serverName, "fingerprint": first(p["fp"], "chrome"),
			"publicKey": p["pbk"], "shortId": p["sid"]}
	case "none":
		if kind == "trojan" {
			return nil
		}
	default:
		return nil
	}
	path := first(p["path"], "/")
	switch transport {
	case "tcp":
		if p["headertype"] != "" && p["headertype"] != "none" {
			return nil
		}
	case "ws":
		opts := object{"path": path}
		if p["host"] != "" {
			opts["host"] = p["host"]
		}
		stream["wsSettings"] = opts
	case "httpupgrade":
		stream["httpupgradeSettings"] = object{"path": path, "host": p["host"]}
	case "grpc":
		stream["grpcSettings"] = object{"serviceName": first(p["servicename"], p["path"]), "multiMode": p["mode"] == "multi"}
	case "xhttp":
		opts := object{"path": path, "host": p["host"], "mode": first(p["mode"], "auto")}
		if p["extra"] != "" && !downloadSettings(opts, p["extra"]) {
			return nil
		}
		stream["xhttpSettings"] = opts
	default:
		return nil
	}

	result := object{"type": "xray", "protocol": kind, "streamSettings": stream}
	server := object{"address": host, "port": port}
	if kind == "trojan" {
		server["password"] = user
		result["settings"] = object{"servers": []object{server}}
	} else {
		if !uuidPattern.MatchString(user) {
			return nil
		}
		account := object{"id": user}
		if kind == "vless" {
			if p["encryption"] != "" && p["encryption"] != "none" {
				return nil
			}
			account["encryption"], account["flow"] = "none", p["flow"]
		} else {
			aid, _ := strconv.Atoi(p["aid"])
			account["security"], account["alterId"] = first(p["scy"], "auto"), aid
		}
		server["users"] = []object{account}
		result["settings"] = object{"vnext": []object{server}}
	}
	if yes(p["mux"]) && p["flow"] == "" && transport != "xhttp" {
		result["mux"] = object{"enabled": true, "concurrency": 8}
	}
	return result
}

// Only the fields used by the split XHTTP delivery link are reconstructed.
// In particular an "extra" block can never carry certificates or socket options.
func downloadSettings(opts object, raw string) bool {
	var extra struct {
		Mode, XPaddingBytes string
		DownloadSettings    *struct {
			Address, Network, Security string
			Port                       int
			RealitySettings            struct{ Fingerprint, Password, PublicKey, ServerName, ShortId string }
			XHTTPSettings              struct{ Host, Path, XPaddingBytes string }
		}
	}
	if json.Unmarshal([]byte(raw), &extra) != nil {
		return false
	}
	if extra.XPaddingBytes != "" {
		if !digits.MatchString(extra.XPaddingBytes) {
			return false
		}
		opts["xPaddingBytes"] = extra.XPaddingBytes
	}
	if extra.Mode != "" && clean(extra.Mode) {
		opts["mode"] = extra.Mode
	}
	d := extra.DownloadSettings
	if d == nil {
		return true
	}
	r, x := d.RealitySettings, d.XHTTPSettings
	key := first(r.Password, r.PublicKey)
	data, err := decode(key)
	if d.Network != "xhttp" || d.Security != "reality" || !validHost(d.Address) ||
		d.Port < 1 || d.Port > 65535 || err != nil || len(data) != 32 || !validHost(r.ServerName) ||
		!clean(x.Host+x.Path+r.ShortId+r.Fingerprint) || (x.XPaddingBytes != "" && !digits.MatchString(x.XPaddingBytes)) {
		return false
	}
	opts["downloadSettings"] = object{
		"address": d.Address, "port": d.Port, "network": "xhttp", "security": "reality",
		"xhttpSettings": object{"host": x.Host, "path": x.Path, "xPaddingBytes": x.XPaddingBytes},
		"realitySettings": object{"fingerprint": first(r.Fingerprint, "chrome"), "publicKey": key,
			"shortId": r.ShortId, "serverName": r.ServerName},
	}
	return true
}

func wireguard(scheme, payload string) object {
	values := map[string]string{}
	normalize := func(k string) string { return strings.ReplaceAll(strings.ToLower(strings.TrimSpace(k)), "_", "") }
	insert := func(k, v string) bool {
		name := normalize(k)
		if _, exists := values[name]; exists || !clean(v) {
			return false
		}
		values[name] = strings.TrimSpace(v)
		return true
	}
	if scheme == "vpn" {
		raw, err := url.PathUnescape(payload)
		if err != nil {
			return nil
		}
		data, err := decode(raw)
		if err != nil {
			return nil
		}
		section := ""
		for _, row := range strings.Split(strings.TrimPrefix(string(data), "\ufeff"), "\n") {
			line, _, _ := strings.Cut(row, "#")
			line = strings.TrimSpace(line)
			if line == "" || strings.HasPrefix(line, ";") {
				continue
			}
			if strings.HasPrefix(line, "[") {
				switch strings.ToLower(line) {
				case "[interface]":
					if section != "" {
						return nil
					}
					section = "interface"
				case "[peer]":
					if section != "interface" {
						return nil
					}
					section = "peer"
				default:
					return nil
				}
				continue
			}
			k, v, ok := strings.Cut(line, "=")
			if section == "" || !ok || !insert(k, v) {
				return nil
			}
		}
		if section != "peer" {
			return nil
		}
		values["server"], values["serverport"], err = net.SplitHostPort(values["endpoint"])
		if err != nil {
			return nil
		}
	} else if !strings.Contains(payload, "?") {
		data, err := decode(payload)
		var fields object
		if err != nil || json.Unmarshal(data, &fields) != nil {
			return nil
		}
		for k, v := range fields {
			if !insert(k, text(v)) {
				return nil
			}
		}
	} else {
		u, err := url.Parse("wg://" + payload)
		if err != nil {
			return nil
		}
		// Literal '+' is part of the key and not a form-encoded space.
		query := strings.ReplaceAll(strings.ReplaceAll(u.RawQuery, "&amp;", "&"), "+", "%2B")
		fields, err := url.ParseQuery(query)
		if err != nil {
			return nil
		}
		for k, v := range fields {
			if len(v) != 1 || !insert(k, v[0]) {
				return nil
			}
		}
		values["server"], values["serverport"] = u.Hostname(), first(u.Port(), "51820")
		if u.User != nil {
			values["priv"] = u.User.Username()
		}
	}
	q := values
	port, _ := strconv.Atoi(q["serverport"])
	private, err1 := decode(first(q["privatekey"], q["priv"]))
	public, err2 := decode(first(q["publickey"], q["peerpublickey"], q["pub"]))
	if !validHost(q["server"]) || port < 1 || port > 65535 || err1 != nil || err2 != nil ||
		len(private) != 32 || len(public) != 32 {
		return nil
	}
	prefixes := func(raw string) []string {
		var result []string
		for _, ip := range strings.FieldsFunc(raw, func(r rune) bool { return r == ',' || r == '-' }) {
			ip = strings.TrimSpace(ip)
			if addr, err := netip.ParseAddr(ip); err == nil {
				ip = netip.PrefixFrom(addr, addr.BitLen()).String()
			}
			if _, err := netip.ParsePrefix(ip); err != nil {
				return nil
			}
			result = append(result, ip)
		}
		return result
	}
	local := prefixes(first(q["localaddress"], q["address"], q["ip"], q["lp"]))
	allowed := prefixes(first(q["allowedips"], "0.0.0.0/0,::/0"))
	if len(local) == 0 || len(allowed) == 0 {
		return nil
	}
	peer := object{"address": q["server"], "port": port, "public_key": base64.StdEncoding.EncodeToString(public), "allowed_ips": allowed}
	node := object{"type": "wireguard", "address": local, "private_key": base64.StdEncoding.EncodeToString(private), "peers": []object{peer}}
	if psk := first(q["presharedkey"], q["psk"]); psk != "" {
		key, err := decode(psk)
		if err != nil || len(key) != 32 {
			return nil
		}
		peer["pre_shared_key"] = base64.StdEncoding.EncodeToString(key)
	}
	if keep := first(q["persistentkeepaliveinterval"], q["persistentkeepalive"], q["keepalive"]); keep != "" {
		if !digits.MatchString(keep) {
			return nil
		}
		peer["persistent_keepalive_interval"] = keep
	}
	if q["mtu"] != "" {
		n, err := strconv.Atoi(q["mtu"])
		if err != nil || n < 576 || n > 9000 {
			return nil
		}
		node["mtu"] = n
	}
	awg := object{}
	for _, key := range []string{"jc", "jmin", "jmax", "s1", "s2", "s3", "s4"} {
		if q[key] == "" {
			continue
		}
		n, err := strconv.Atoi(q[key])
		if err != nil || n < 0 || n > 65535 || (key == "jc" && n > 128) {
			return nil
		}
		awg[key] = n
	}
	for _, key := range []string{"h1", "h2", "h3", "h4", "content_padding_addition", "rekey_after_time", "rekey_timeout", "reject_after_time", "keepalive_timeout", "max_handshake_attempts"} {
		if v := q[normalize(key)]; v != "" {
			if !digits.MatchString(v) {
				return nil
			}
			awg[key] = v
		}
	}
	for _, key := range []string{"i1", "i2", "i3", "i4", "i5"} {
		if v := q[key]; v != "" {
			awg[key] = v
		}
	}
	for _, key := range []string{"random_trailers", "disable_cookies"} {
		if v := q[normalize(key)]; v != "" {
			awg[key] = yes(v)
		}
	}
	if v := q["headerprotectionkey"]; v != "" {
		key, err := decode(v)
		if err != nil || len(key) != 32 {
			return nil
		}
		awg["header_protection_key"] = base64.StdEncoding.EncodeToString(key)
	}
	if len(awg) > 0 || yes(q["enableamnezia"]) {
		node["amnezia_wg"] = awg
	}
	return node
}
