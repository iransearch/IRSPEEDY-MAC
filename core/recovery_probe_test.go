// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"crypto/x509"
	"encoding/base64"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"
)

// Relay a real, end-to-end TLS stream through a local authenticated CONNECT.
// No resolver, public service, production key or system proxy is involved.
func recoveryFixture(t *testing.T, handler http.Handler) memberProbe {
	t.Helper()
	origin := httptest.NewUnstartedServer(handler)
	origin.Config.ErrorLog = log.New(io.Discard, "", 0)
	origin.StartTLS()
	t.Cleanup(origin.Close)
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		want := "Basic " + base64.StdEncoding.EncodeToString([]byte("member:fixture"))
		if r.Method != http.MethodConnect || r.Header.Get("Proxy-Authorization") != want {
			w.WriteHeader(http.StatusProxyAuthRequired)
			return
		}
		upstream, err := net.Dial("tcp", origin.Listener.Addr().String())
		if err != nil {
			t.Error(err)
			return
		}
		defer upstream.Close()
		client, _, err := w.(http.Hijacker).Hijack()
		if err != nil {
			t.Error(err)
			return
		}
		defer client.Close()
		io.WriteString(client, "HTTP/1.1 200 Connection Established\r\n\r\n")
		done := make(chan struct{})
		go func() {
			io.Copy(upstream, client)
			upstream.Close()
			close(done)
		}()
		io.Copy(client, upstream)
		client.Close()
		<-done
	}))
	t.Cleanup(proxy.Close)
	roots := x509.NewCertPool()
	roots.AddCert(origin.Certificate())
	return memberProbe{path: &url.URL{
		Scheme: "http", Host: proxy.Listener.Addr().String(), User: url.UserPassword("member", "fixture"),
	}, roots: roots}
}

func TestRecoveryProbeTLS(t *testing.T) {
	probe := recoveryFixture(t, http.NotFoundHandler())
	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	defer cancel()
	if got := probe.verified(ctx, "one.example.com", nil); got != probeHealthy {
		t.Fatalf("verified CONNECT gave %d", got)
	}
	if got := probe.verified(ctx, "invalid.example.org", nil); got != probeDead {
		t.Fatal("accepted incorrect SNI/certificate")
	}
	if got := probePair(ctx, func(ctx context.Context, i int) probeVerdict {
		return probe.verified(ctx, [2]string{"invalid.example.org", "two.example.com"}[i], nil)
	}); got != probeHealthy {
		t.Fatal("one successful handshake must veto a rebuild")
	}
	if got := confirmPoolTLS(ctx, [2]*url.URL{probe.path, probe.path}); got != probeDead {
		t.Fatal("accepted fixture root with platform trust")
	}
	bad := *probe.path
	bad.User = url.UserPassword("member", "wrong")
	if got := confirmPoolTLS(ctx, [2]*url.URL{&bad, probe.path}); got != probeUnknown {
		t.Fatal("local authentication failure counted as a dead member")
	}
	if got := confirmPoolTLS(ctx, [2]*url.URL{}); got != probeUnknown {
		t.Fatal("missing probe path counted as failed TLS")
	}
}

func TestRecoveryProbePair(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	for _, winner := range []int{0, 1} {
		entered := make(chan struct{})
		deadlines := make(chan time.Time, 2)
		got := probePair(ctx, func(ctx context.Context, i int) probeVerdict {
			end, _ := ctx.Deadline()
			deadlines <- end
			if i == winner {
				<-entered
				return probeHealthy
			}
			close(entered)
			<-ctx.Done()
			return probeUnknown
		})
		end := <-deadlines
		if got != probeHealthy || !end.Equal(<-deadlines) || time.Until(end) <= 0 || time.Until(end) > 5*time.Second {
			t.Fatal("probes did not run in parallel with a shared deadline and one-success veto")
		}
	}
	cancel()
	if got := probePair(ctx, func(context.Context, int) probeVerdict { return probeDead }); got != probeUnknown {
		t.Fatal("canceled pair penalized the pool")
	}
}

func TestRecoveryMemberTransfer(t *testing.T) {
	const payload = 32768
	firstByte := make(chan struct{})
	probe := recoveryFixture(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.TLS.ServerName != r.Host || r.Header.Get("Accept-Encoding") != "identity" ||
			r.Header.Get("Range") != "bytes=0-32767" || r.Header.Get("Proxy-Authorization") != "" {
			t.Error("unsafe transfer request")
		}
		switch r.URL.Path {
		case "/ok":
			w.Header().Set("Content-Range", "bytes 0-32767/32768")
			w.WriteHeader(http.StatusPartialContent)
			io.WriteString(w, strings.Repeat("x", payload))
		case "/short":
			io.WriteString(w, strings.Repeat("x", payload-1))
		case "/stall", "/cancel":
			w.Header().Set("Content-Length", "32768")
			io.WriteString(w, "x")
			w.(http.Flusher).Flush()
			if r.URL.Path == "/cancel" {
				close(firstByte)
			}
			<-r.Context().Done()
		case "/redirect":
			http.Redirect(w, r, "/ok", http.StatusFound)
		case "/html":
			w.Header().Set("Content-Type", "text/html")
			io.WriteString(w, strings.Repeat("x", payload))
		}
	}))
	for _, test := range []struct {
		first, second string
		want          probeVerdict
	}{
		{"ok", "short", probeHealthy}, {"short", "ok", probeHealthy},
		{"short", "short", probeUnknown}, {"stall", "short", probeUnknown},
		{"redirect", "html", probeUnknown}, {"stall", "stall", probeStalled},
	} {
		latency, got := probe.measure(context.Background(), [2]string{
			"https://one.example.com/" + test.first, "https://two.example.com/" + test.second,
		}, 100*time.Millisecond)
		if got != test.want || (latency > 0) != (got == probeHealthy) {
			t.Errorf("%s/%s got %d latency %v", test.first, test.second, got, latency)
		}
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	done := make(chan probeVerdict, 1)
	go func() {
		_, result := probe.measure(ctx, [2]string{"https://one.example.com/cancel", "https://two.example.com/ok"}, 2*time.Second)
		done <- result
	}()
	select {
	case <-firstByte:
		cancel()
	case <-time.After(3 * time.Second):
		t.Fatal("fixture did not receive request")
	}
	select {
	case got := <-done:
		if got != probeUnknown {
			t.Fatal("canceled transfer changed member health")
		}
	case <-time.After(time.Second):
		t.Fatal("cancellation did not interrupt stalled body")
	}
}
