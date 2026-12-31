// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"encoding/base64"
	"encoding/json"
	"net/textproto"
	"regexp"
	"strconv"
	"strings"
)

// Decode only fields that can safely be used by the privileged network
// process. In particular no certificates, socket options or file paths cross
// this boundary. The query string was already URL-decoded by parseProfile.
type xhttpExtra struct {
	XMUX                                        map[string]json.RawMessage
	Mode, XPaddingBytes                         string
	XPaddingObfsMode, NoGRPCHeader, NoSSEHeader bool
	Headers                                     map[string]string
}

var httpFieldName = regexp.MustCompile("^[A-Za-z0-9!#$%&'*+.^_~|-]+$")

// Admit only the six scalar options understood by the pinned Xray compiler.
// Upload and download can use independent HTTP connection managers. Never
// pass a raw subscription object to the privileged process.
func applyXMUX(opts object, fields map[string]json.RawMessage) bool {
	if len(fields) == 0 {
		return true
	}
	values := object{}
	limits := 0
	for _, key := range []string{"maxConcurrency", "maxConnections", "cMaxReuseTimes", "hMaxRequestTimes", "hMaxReusableSecs", "hKeepAlivePeriod"} {
		raw, ok := fields[key]
		if !ok {
			continue
		}
		if key == "hKeepAlivePeriod" {
			n, err := strconv.ParseInt(string(raw), 10, 32)
			if err != nil || n < -1 {
				return false
			}
			values[key] = n
			continue
		}
		value := strings.Trim(string(raw), "\"")
		if !digits.MatchString(value) {
			return false
		}
		start, end, _ := strings.Cut(value, "-")
		lo, e1 := strconv.ParseUint(start, 10, 31)
		hi, e2 := strconv.ParseUint(first(end, start), 10, 31)
		if e1 != nil || e2 != nil || hi < lo {
			return false
		}
		if (key == "maxConcurrency" || key == "maxConnections") && hi > 0 {
			limits++
			if limits > 1 || hi > 65535 {
				return false
			}
		}
		values[key] = value
	}
	if len(values) > 0 {
		opts["xmux"] = values
	}
	return true
}

func applyXHTTP(opts object, extra xhttpExtra, pairs string) bool {
	if !applyXMUX(opts, extra.XMUX) {
		return false
	}
	if extra.Mode != "" && opts["mode"] == "auto" {
		opts["mode"] = extra.Mode
	}
	switch opts["mode"] {
	case "auto", "packet-up", "stream-up", "stream-one":
	default:
		return false
	}
	if padding := extra.XPaddingBytes; padding != "" {
		if !digits.MatchString(padding) {
			return false
		}
		start, end, _ := strings.Cut(padding, "-")
		lo, _ := strconv.Atoi(start)
		hi, _ := strconv.Atoi(first(end, start))
		if lo < 1 || hi < lo || hi > 65535 {
			return false
		}
		opts["xPaddingBytes"] = padding
	}
	if extra.XPaddingObfsMode {
		opts["xPaddingObfsMode"] = true
	}
	if extra.NoGRPCHeader {
		opts["noGRPCHeader"] = true
	}
	if extra.NoSSEHeader {
		opts["noSSEHeader"] = true
	}
	if pairs != "" {
		tokens := strings.Split(pairs, "|")
		if len(tokens)%2 != 0 || len(tokens) > 64 {
			return false
		}
		extra.Headers = make(map[string]string)
		for i := 0; i < len(tokens); i += 2 {
			if _, duplicate := extra.Headers[tokens[i]]; duplicate {
				return false
			}
			extra.Headers[tokens[i]] = tokens[i+1]
		}
	}
	if len(extra.Headers) > 32 {
		return false
	}
	names := map[string]bool{}
	for k, v := range extra.Headers {
		if !httpFieldName.MatchString(k) || len(k) > 128 || !clean(v) {
			return false
		}
		name := textproto.CanonicalMIMEHeaderKey(k)
		if names[name] {
			return false
		}
		switch name {
		case "Host", "Content-Length", "Connection", "Transfer-Encoding", "Proxy-Authorization", "Upgrade", "Trailer", "Te":
			return false
		}
		names[name] = true
	}
	if len(extra.Headers) > 0 {
		opts["headers"] = extra.Headers
	}
	return true
}

func xhttpOptions(opts object, raw, pairs string) bool {
	var extra struct {
		xhttpExtra
		DownloadSettings *struct {
			Address, Network, Security string
			Port                       int
			RealitySettings            struct{ Fingerprint, Password, PublicKey, ServerName, ShortID string }
			TLSSettings                struct {
				ServerName, Fingerprint, PinnedPeerCertSha256 string
				ALPN                                          []string
				AllowInsecure, Insecure                       bool
			}
			XHTTPSettings struct {
				xhttpExtra
				Host, Path string
				Extra      *xhttpExtra
			}
		}
	}
	if raw != "" && json.Unmarshal([]byte(raw), &extra) != nil {
		return false
	}
	if !applyXHTTP(opts, extra.xhttpExtra, pairs) {
		return false
	}
	d := extra.DownloadSettings
	if d == nil {
		return true
	}
	if opts["mode"] == "stream-one" || !validHost(d.Address) || d.Port < 1 || d.Port > 65535 ||
		(d.Network != "xhttp" && d.Network != "splithttp") {
		return false
	}
	x := d.XHTTPSettings
	if !clean(x.Host) || !clean(x.Path) {
		return false
	}
	nested := object{"host": x.Host, "path": first(x.Path, "/"), "mode": first(x.Mode, "auto")}
	fields := x.xhttpExtra
	if x.Extra != nil {
		fields = *x.Extra
	}
	if !applyXHTTP(nested, fields, "") {
		return false
	}
	download := object{"address": d.Address, "port": d.Port, "network": "xhttp", "security": d.Security, "xhttpSettings": nested}
	switch d.Security {
	case "reality":
		r := d.RealitySettings
		data, err := decode(first(r.Password, r.PublicKey))
		if err != nil || len(data) != 32 || !validHost(r.ServerName) || !validShortID(r.ShortID) ||
			!clean(r.Fingerprint) || strings.EqualFold(r.Fingerprint, "unsafe") {
			return false
		}
		download["realitySettings"] = object{"fingerprint": first(r.Fingerprint, "chrome"),
			"publicKey": base64.RawURLEncoding.EncodeToString(data), "shortId": r.ShortID, "serverName": r.ServerName}
	case "tls":
		t := d.TLSSettings
		host := first(t.ServerName, x.Host, d.Address)
		if !validHost(host) || t.AllowInsecure || t.Insecure || !clean(t.Fingerprint) ||
			strings.EqualFold(t.Fingerprint, "unsafe") {
			return false
		}
		tls := object{"serverName": host}
		if t.Fingerprint != "" {
			tls["fingerprint"] = t.Fingerprint
		}
		if len(t.ALPN) > 0 {
			for _, protocol := range t.ALPN {
				if !clean(protocol) || len(protocol) > 255 {
					return false
				}
			}
			tls["alpn"] = t.ALPN
		}
		if t.PinnedPeerCertSha256 != "" {
			if !validPins(t.PinnedPeerCertSha256) {
				return false
			}
			tls["pinnedPeerCertSha256"] = t.PinnedPeerCertSha256
		}
		download["tlsSettings"] = tls
	default:
		return false
	}
	opts["downloadSettings"] = download
	return true
}
