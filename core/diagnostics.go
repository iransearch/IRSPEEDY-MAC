// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"bufio"
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"regexp"
	"strings"
	"sync"
	"time"
	_ "time/tzdata"
)

// Control frames and profiles share a single buffered pipe. Limit only the
// opening JSON line to 8 MiB. Never turn normal control traffic into EOF.
func initialFrame(reader *bufio.Reader) ([]byte, error) {
	var payload []byte
	for {
		part, err := reader.ReadSlice('\n')
		if len(payload)+len(part) > 8<<20 {
			return nil, failed
		}
		payload = append(payload, part...)
		if err == bufio.ErrBufferFull {
			continue
		}
		if err != nil {
			return nil, failed
		}
		return payload, nil
	}
}

func readControls(reader *bufio.Reader, commands chan<- string) {
	for {
		raw, err := reader.ReadSlice('\n')
		if err != nil || len(raw) > 1024 {
			return
		}
		line := string(raw[:len(raw)-1])
		if _, env := parseEnvironment(line); !env && line != "CHECK" && line != "LOCATION" && line != "UNSHARE" && !strings.HasPrefix(line, "SHARE ") {
			return
		}
		// Never block EOF detection behind command execution. A misbehaving
		// controller must terminate the session rather than lose an UNSHARE.
		select {
		case commands <- line:
		default:
			return
		}
	}
}

type exitLocation struct {
	IP   string `json:"ip"`
	Zone string `json:"zone"`
}

var zoneID = regexp.MustCompile(`^(UTC|[A-Za-z0-9_+-]{1,32}(/[A-Za-z0-9_+-]{1,32}){1,3})$`)

var nonPublic = []netip.Prefix{
	netip.MustParsePrefix("0.0.0.0/8"), netip.MustParsePrefix("100.64.0.0/10"),
	netip.MustParsePrefix("192.0.0.0/24"), netip.MustParsePrefix("192.0.2.0/24"),
	netip.MustParsePrefix("198.18.0.0/15"), netip.MustParsePrefix("198.51.100.0/24"),
	netip.MustParsePrefix("203.0.113.0/24"), netip.MustParsePrefix("240.0.0.0/4"),
	netip.MustParsePrefix("2001:db8::/32"), netip.MustParsePrefix("3fff::/20"),
}

// Windows TimeZoneLookup uses a single response, since two independent
// requests through a balanced pool may observe two different egress nodes.
func parseExit(data []byte) exitLocation {
	var reply struct {
		Success  bool
		IP       string
		Timezone struct{ ID string }
	}
	if len(data) > 16384 || json.Unmarshal(data, &reply) != nil || !reply.Success {
		return exitLocation{}
	}
	address, err := netip.ParseAddr(reply.IP)
	address = address.Unmap()
	if err != nil || address.Zone() != "" || !address.IsGlobalUnicast() || address.IsPrivate() ||
		address.Is6() && !netip.MustParsePrefix("2000::/3").Contains(address) {
		return exitLocation{}
	}
	for _, nw := range nonPublic {
		if nw.Contains(address) {
			return exitLocation{}
		}
	}
	location := exitLocation{IP: address.String()}
	name := reply.Timezone.ID
	if zoneID.MatchString(name) {
		if _, err := time.LoadLocation(name); err == nil {
			location.Zone = name
		}
	}
	return location
}

func authenticatedProbe(p *url.URL) bool {
	if p == nil || p.User == nil || p.Scheme != "http" || p.Hostname() != "127.0.0.1" || p.Port() == "" {
		return false
	}
	pass, ok := p.User.Password()
	return ok && pass != "" && p.User.Username() != ""
}

// Only the session's authenticated probe can reach the main pool regardless
// of Split, Game Mode or Smart IP. No direct retries or redirects.
func lookupExit(ctx context.Context, proxy *url.URL) exitLocation {
	if !authenticatedProbe(proxy) {
		return exitLocation{}
	}
	transport := &http.Transport{Proxy: http.ProxyURL(proxy), MaxResponseHeaderBytes: 16384, DisableKeepAlives: true, DisableCompression: true}
	client := http.Client{Transport: transport, Timeout: 10 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://ipwho.is/?fields=success,ip,timezone.id", nil)
	if err != nil {
		return exitLocation{}
	}
	reply, err := client.Do(req)
	if err != nil {
		return exitLocation{}
	}
	defer reply.Body.Close()
	if reply.StatusCode != http.StatusOK {
		return exitLocation{}
	}
	body, err := io.ReadAll(io.LimitReader(reply.Body, 16385))
	if err != nil {
		return exitLocation{}
	}
	return parseExit(body)
}

// Use genuine CONNECT + TLS, never HTTP response status or an OS DNS lookup.
// The production callers use system trust roots and fixed hostnames only.
func verifyTLS(ctx context.Context, proxy *url.URL, host string, roots *x509.CertPool) bool {
	if !authenticatedProbe(proxy) {
		return false
	}
	ctx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	conn, err := (&net.Dialer{}).DialContext(ctx, "tcp4", proxy.Host)
	if err != nil {
		return false
	}
	defer conn.Close()
	deadline, _ := ctx.Deadline()
	if conn.SetDeadline(deadline) != nil {
		return false
	}
	done := make(chan struct{})
	defer close(done)
	go func() {
		select {
		case <-ctx.Done():
			_ = conn.Close()
		case <-done:
		}
	}()
	password, _ := proxy.User.Password()
	auth := base64.StdEncoding.EncodeToString([]byte(proxy.User.Username() + ":" + password))
	if _, err = fmt.Fprintf(conn, "CONNECT %s:443 HTTP/1.1\r\nHost: %s:443\r\nProxy-Authorization: Basic %s\r\n\r\n", host, host, auth); err != nil {
		return false
	}
	reader := bufio.NewReader(io.LimitReader(conn, 16384))
	response, err := http.ReadResponse(reader, &http.Request{Method: http.MethodConnect})
	if err != nil || response.StatusCode != http.StatusOK || reader.Buffered() != 0 {
		return false
	}
	secure := tls.Client(conn, &tls.Config{ServerName: host, RootCAs: roots, MinVersion: tls.VersionTLS12})
	return secure.HandshakeContext(ctx) == nil && ctx.Err() == nil
}

func checkServices(ctx context.Context, proxy *url.URL) map[string]bool {
	hosts := [...]string{"www.google.com", "www.youtube.com", "www.instagram.com", "telegram.org"}
	var passed [len(hosts)]bool
	var checks sync.WaitGroup
	for i, host := range hosts {
		checks.Add(1)
		go func(i int, host string) { defer checks.Done(); passed[i] = verifyTLS(ctx, proxy, host, nil) }(i, host)
	}
	checks.Wait()
	return map[string]bool{"google": passed[0], "youtube": passed[1], "instagram": passed[2], "telegram": passed[3]}
}

type probeReply struct {
	command string
	payload any
}

func runProbe(ctx context.Context, proxy *url.URL, command string, replies chan<- probeReply) {
	var payload any
	switch command {
	case "CHECK":
		payload = checkServices(ctx, proxy)
	case "LOCATION":
		payload = lookupExit(ctx, proxy)
	default:
		return
	}
	select {
	case replies <- probeReply{command, payload}:
	case <-ctx.Done():
	}
}
