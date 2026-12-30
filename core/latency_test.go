// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"net/http/httptrace"
	"sync/atomic"
	"testing"
	"time"
)

func TestMeasureRoutesThroughTLS(t *testing.T) {
	var calls, connections atomic.Int32
	server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		switch r.URL.Path {
		case "/portal":
			w.Header().Set("Connection", "close")
			http.Redirect(w, r, "/wrong", http.StatusFound)
		case "/204":
			w.WriteHeader(http.StatusNoContent)
		default:
			t.Error("followed a redirect or attempted a third target")
			w.WriteHeader(http.StatusOK)
		}
	}))
	server.Config.ConnState = func(_ net.Conn, state http.ConnState) {
		if state == http.StateNew {
			connections.Add(1)
		}
	}
	server.StartTLS()
	defer server.Close()
	client := server.Client()
	targets := []string{server.URL + "/portal", server.URL + "/204"}
	d, err := measureRoutes(context.Background(), client, targets, true)
	// One connection for the rejected portal, one for both fallback requests.
	if err != nil || d <= 0 || calls.Load() != 3 || connections.Load() != 2 {
		t.Fatalf("duration %v, error %v, requests %d, connections %d", d, err, calls.Load(), connections.Load())
	}
	calls.Store(0)
	if _, err := measureRoutes(context.Background(), client, targets[1:], false); err != nil || calls.Load() != 1 {
		t.Fatalf("validation performed extra probes: %v, requests %d", err, calls.Load())
	}
}

type latencyTransport func(*http.Request) (*http.Response, error)

func (f latencyTransport) RoundTrip(req *http.Request) (*http.Response, error) { return f(req) }

func TestMeasureRoutesOnlyTrustsSameWarmConnection(t *testing.T) {
	a, b := net.Pipe()
	defer a.Close()
	defer b.Close()
	for _, tc := range []struct {
		name   string
		conn   net.Conn
		reused bool
		status int
	}{
		{"warm", a, true, 204},
		{"new", b, false, 204},
		{"other idle", b, true, 204},
		{"unexpected response", a, true, 200},
	} {
		t.Run(tc.name, func(t *testing.T) {
			calls := 0
			var start time.Time
			var firstUpperBound time.Duration
			client := &http.Client{Transport: latencyTransport(func(r *http.Request) (*http.Response, error) {
				calls++
				trace := httptrace.ContextClientTrace(r.Context())
				if calls == 1 {
					trace.GotConn(httptrace.GotConnInfo{Conn: a})
					return &http.Response{StatusCode: 204, Body: http.NoBody}, nil
				}
				firstUpperBound = time.Since(start)
				trace.GotConn(httptrace.GotConnInfo{Conn: tc.conn, Reused: tc.reused})
				// Make the second request unambiguously slower than the first.
				time.Sleep(firstUpperBound + time.Millisecond)
				return &http.Response{StatusCode: tc.status, Body: http.NoBody}, nil
			})}
			start = time.Now()
			got, err := measureRoutes(context.Background(), client, []string{"https://test.invalid/"}, true)
			if err != nil || got <= 0 || calls != 2 || (got > firstUpperBound) != (tc.name == "warm") {
				t.Fatalf("duration %v, first <= %v, calls %d, err %v", got, firstUpperBound, calls, err)
			}
		})
	}
}

func TestMeasureRoutesLimitsDestinationsAndTime(t *testing.T) {
	for n, wantCalls := range map[int]int{1: 1, 3: 2} {
		targets := []string{"https://first.invalid", "https://second.invalid", "https://third.invalid"}
		calls := 0
		var budgetEnd time.Time
		client := &http.Client{Transport: latencyTransport(func(r *http.Request) (*http.Response, error) {
			calls++
			deadline, ok := r.Context().Deadline()
			want := 3 * time.Second
			if calls == 1 && n > 1 {
				want = 2200 * time.Millisecond
				budgetEnd = deadline.Add(4*time.Second - want)
				// With less than three seconds left the fallback must be
				// constrained by the original deadline, not a fresh timer.
				time.Sleep(1050 * time.Millisecond)
			} else if calls == 2 && deadline.After(budgetEnd) {
				t.Error("fallback extended the shared four-second deadline")
			}
			if !ok || time.Until(deadline) > want || r.URL.String() != targets[calls-1] {
				t.Error("incorrect route order or deadline")
			}
			return &http.Response{StatusCode: 200, Body: http.NoBody}, nil
		})}
		got, err := measureRoutes(context.Background(), client, targets[:n], true)
		if err == nil || got != 0 || calls != wantCalls {
			t.Fatalf("duration %v, err %v, calls %d for %d destinations", got, err, calls, n)
		}
	}
}

func TestMeasureRoutesCancellation(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	calls := 0
	client := &http.Client{Transport: latencyTransport(func(r *http.Request) (*http.Response, error) {
		calls++
		cancel()
		<-r.Context().Done()
		return nil, r.Context().Err()
	})}
	targets := []string{"https://first.invalid", "https://second.invalid"}
	if d, err := measureRoutes(ctx, client, targets, true); !errors.Is(err, context.Canceled) || d != 0 || calls != 1 {
		t.Fatalf("cancellation lost: %v, duration %v, calls %d", err, d, calls)
	}
}

func TestMeasureRoutesRejectsUnsafeTargets(t *testing.T) {
	client := &http.Client{Transport: latencyTransport(func(*http.Request) (*http.Response, error) {
		t.Error("unsafe destination reached the transport")
		return nil, errNoLatency
	})}
	for _, target := range []string{"", "https:///path", "http://example.invalid/", "https://name@example.invalid", "file:///test"} {
		if d, err := measureRoutes(context.Background(), client, []string{target}, true); err == nil || d != 0 {
			t.Error("unsafe measurement accepted")
		}
	}
}
