// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"bufio"
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"time"
)

type probeVerdict uint8

const (
	probeUnknown probeVerdict = iota
	probeHealthy
	probeDead
	probeStalled
)

// Both paths have the same absolute deadline. Join the other request even
// after a winner so a later network epoch never inherits an open probe.
func probePair(parent context.Context, test func(context.Context, int) probeVerdict) probeVerdict {
	if parent.Err() != nil {
		return probeUnknown
	}
	ctx, cancel := context.WithTimeout(parent, 5*time.Second)
	defer cancel()
	results := make(chan probeVerdict, 2)
	for i := range 2 {
		go func() { results <- test(ctx, i) }()
	}
	result := probeDead
	for range 2 {
		switch <-results {
		case probeHealthy:
			result = probeHealthy
			cancel()
		case probeUnknown:
			if result != probeHealthy {
				result = probeUnknown
			}
		}
	}
	if parent.Err() != nil {
		return probeUnknown
	}
	return result
}

// The selector supplies credentials for specific main members, choosing
// distinct ones if possible. No default proxy or direct routing fallback.
func confirmPoolTLS(ctx context.Context, paths [2]*url.URL) probeVerdict {
	return probePair(ctx, func(ctx context.Context, i int) probeVerdict {
		host := [2]string{"www.microsoft.com", "www.cloudflare.com"}[i]
		return (memberProbe{path: paths[i]}).verified(ctx, host, nil)
	})
}

type memberProbe struct {
	path  *url.URL
	roots *x509.CertPool // nil for platform verification, test CA in offline fixtures
}

// Use an explicit authenticated CONNECT to avoid environment proxies, local
// lookups of the origin and redirects. A missing listener or rejected local
// credentials are not evidence against the selected member.
func (p memberProbe) verified(ctx context.Context, host string, transfer func(*tls.Conn) probeVerdict) probeVerdict {
	u := p.path
	if u == nil || u.Scheme != "http" || u.Hostname() != "127.0.0.1" || u.Port() == "" || u.User == nil || u.User.Username() == "" {
		return probeUnknown
	}
	pass, ok := u.User.Password()
	if !ok || pass == "" {
		return probeUnknown
	}
	raw, err := (&net.Dialer{}).DialContext(ctx, "tcp4", u.Host)
	if err != nil {
		return probeUnknown
	}
	defer raw.Close()
	stop := context.AfterFunc(ctx, func() { raw.Close() })
	defer stop()
	end, ok := ctx.Deadline()
	if !ok || raw.SetDeadline(end) != nil {
		return probeUnknown
	}
	addr := net.JoinHostPort(host, "443")
	req := &http.Request{
		Method: http.MethodConnect, Host: addr, URL: &url.URL{Opaque: addr},
		Header: make(http.Header),
	}
	req.Header.Set("Proxy-Authorization", "Basic "+base64.StdEncoding.EncodeToString([]byte(u.User.Username()+":"+pass)))
	if req.Write(raw) != nil {
		return probeUnknown
	}
	resp, err := http.ReadResponse(bufio.NewReader(io.LimitReader(raw, 8192)), req)
	// The pinned mixed inbound acknowledges authentication before opening
	// the outbound. Only failures after that point can be attributed to it.
	if err != nil || resp.StatusCode != http.StatusOK {
		return probeUnknown
	}
	// The origin cannot send TLS bytes before our ClientHello. There is no
	// response body to consume for a successful CONNECT.
	conn := tls.Client(raw, &tls.Config{ServerName: host, RootCAs: p.roots, MinVersion: tls.VersionTLS12})
	if conn.HandshakeContext(ctx) != nil {
		if ctx.Err() == context.Canceled {
			return probeUnknown
		}
		return probeDead
	}
	if ctx.Err() != nil {
		return probeUnknown
	}
	if transfer == nil {
		return probeHealthy
	}
	return transfer(conn)
}

const recoverySize = 32 * 1024

func recoverMember(ctx context.Context, path *url.URL) (time.Duration, probeVerdict) {
	return (memberProbe{path: path}).measure(ctx, [2]string{
		"https://speed.cloudflare.com/__down?bytes=32768",
		"https://ajax.googleapis.com/ajax/libs/jquery/3.7.1/jquery.min.js",
	}, 2*time.Second)
}

// Match Android stallprobe: one cold time-to-first-byte sample only counts
// after receiving the payload. Reserve half the budget for a second origin;
// never turn a single partial transfer into a stall verdict.
func (p memberProbe) measure(parent context.Context, targets [2]string, idle time.Duration) (time.Duration, probeVerdict) {
	ctx, cancel := context.WithTimeout(parent, 8*time.Second)
	defer cancel()
	end, _ := ctx.Deadline()
	first, stop := context.WithTimeout(ctx, time.Until(end)/2)
	defer stop()
	latency, outcome := p.download(first, targets[0], idle)
	if parent.Err() != nil {
		return 0, probeUnknown
	}
	if outcome == probeHealthy {
		return latency, outcome
	}
	if ctx.Err() != nil {
		return 0, probeUnknown
	}
	latency, second := p.download(ctx, targets[1], idle)
	if parent.Err() != nil {
		return 0, probeUnknown
	}
	if second == probeHealthy {
		return latency, second
	}
	if outcome == second {
		return 0, outcome
	}
	return 0, probeUnknown
}

func (p memberProbe) download(ctx context.Context, target string, idle time.Duration) (time.Duration, probeVerdict) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
	if err != nil || req.URL.Scheme != "https" {
		return 0, probeUnknown
	}
	req.Close = true
	req.Header.Set("Accept-Encoding", "identity")
	req.Header.Set("Range", "bytes=0-32767")
	start := time.Now()
	var latency time.Duration
	result := p.verified(ctx, req.URL.Hostname(), func(conn *tls.Conn) probeVerdict {
		if req.Write(conn) != nil {
			return probeDead
		}
		// Cap memory and wire data even for a chunked, unbounded response.
		reader := bufio.NewReader(io.LimitReader(conn, recoverySize+64*1024))
		if _, err := reader.Peek(1); err != nil {
			return probeDead
		}
		ttfb := time.Since(start)
		resp, err := http.ReadResponse(reader, req)
		if err != nil {
			return probeUnknown
		}
		// Do not drain a long fallback body. Closing the socket first keeps
		// the 32 KiB cap and releases the HTTP reader immediately.
		defer resp.Body.Close()
		defer conn.NetConn().Close()
		enc := resp.Header.Get("Content-Encoding")
		if resp.StatusCode != http.StatusOK && resp.StatusCode != http.StatusPartialContent ||
			resp.StatusCode == http.StatusPartialContent && !strings.HasPrefix(resp.Header.Get("Content-Range"), "bytes 0-32767/") ||
			resp.ContentLength >= 0 && resp.ContentLength < recoverySize ||
			strings.Contains(strings.ToLower(resp.Header.Get("Content-Type")), "text/html") ||
			enc != "" && !strings.EqualFold(enc, "identity") {
			return probeUnknown
		}
		// A socket read deadline measures sustained silence, not a minimum
		// throughput. A total deadline while data still moves is inconclusive.
		end, _ := ctx.Deadline()
		var buf [4096]byte
		for received := 0; received < recoverySize; {
			limit := time.Now().Add(idle)
			beforeEnd := limit.Before(end)
			if !beforeEnd {
				limit = end
			}
			if ctx.Err() != nil || conn.SetReadDeadline(limit) != nil {
				return probeUnknown
			}
			n, err := resp.Body.Read(buf[:min(len(buf), recoverySize-received)])
			received += n
			if received == recoverySize && ctx.Err() == nil {
				latency = max(ttfb, time.Millisecond)
				return probeHealthy
			}
			if err != nil {
				if e, ok := err.(net.Error); ok && e.Timeout() && beforeEnd && received > 0 && n == 0 && ctx.Err() == nil {
					return probeStalled
				}
				return probeUnknown
			}
		}
		return probeUnknown
	})
	return latency, result
}
