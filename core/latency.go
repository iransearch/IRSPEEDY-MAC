// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"errors"
	"net"
	"net/http"
	"net/http/httptrace"
	"sync/atomic"
	"time"
)

const probeURL = "https://www.gstatic.com/generate_204"
const backupURL = "https://cp.cloudflare.com/generate_204"

var errNoLatency = errors.New("no successful route measurement")

// Use the caller's authenticated pool transport for both destinations. A
// captive portal or a redirected response must never validate the route.
func measureRoutes(ctx context.Context, client *http.Client, targets []string, warm bool) (time.Duration, error) {
	if client == nil || client.Transport == nil {
		return 0, errNoLatency
	}
	probe := &http.Client{
		Transport:     client.Transport,
		Timeout:       client.Timeout,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	budget, finish := context.WithTimeout(ctx, 4*time.Second)
	defer finish()
	for i, target := range targets {
		if i >= 2 || budget.Err() != nil {
			break
		}
		limit := 3 * time.Second
		if i == 0 && len(targets) > 1 {
			limit = 2200 * time.Millisecond
		}
		attempt, cancel := context.WithTimeout(budget, limit)
		latency, first := measure204(attempt, probe, target)
		if warm && first != nil && first.Conn != nil && latency < time.Second && attempt.Err() == nil {
			// A stale idle socket can trigger a transparent redial. Keep the
			// original measurement unless we actually reused that connection.
			next, second := measure204(attempt, probe, target)
			if second != nil && second.Reused && second.Conn == first.Conn {
				latency = next
			}
		}
		cancel()
		if err := ctx.Err(); err != nil {
			return 0, err
		}
		if latency > 0 {
			return latency, nil
		}
	}
	if err := budget.Err(); err != nil {
		return 0, err
	}
	return 0, errNoLatency
}

func measure204(ctx context.Context, client *http.Client, target string) (time.Duration, *httptrace.GotConnInfo) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
	if err != nil || req.URL.Hostname() == "" || req.URL.User != nil {
		return 0, nil
	}
	// Only the embedded loopback self-test uses cleartext.
	if req.URL.Scheme != "https" && !(req.URL.Scheme == "http" && net.ParseIP(req.URL.Hostname()).IsLoopback()) {
		return 0, nil
	}
	var conn atomic.Pointer[httptrace.GotConnInfo]
	trace := &httptrace.ClientTrace{
		GotConn: func(info httptrace.GotConnInfo) { conn.Store(&info) },
	}
	req = req.WithContext(httptrace.WithClientTrace(ctx, trace))
	start := time.Now()
	resp, err := client.Do(req)
	elapsed := time.Since(start)
	if err != nil {
		return 0, nil
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent || ctx.Err() != nil || elapsed <= 0 {
		return 0, nil
	}
	return elapsed, conn.Load()
}
