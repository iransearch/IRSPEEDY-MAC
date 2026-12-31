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
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestBoundedIPC(t *testing.T) {
	// All reads share the same small buffer. A complete initial frame can
	// be followed immediately by more than one command without truncation.
	header := strings.Repeat("x", 8<<20-1) + "\n"
	input := bufio.NewReader(strings.NewReader(header + "CHECK\nLOCATION\nENV SLEEP 1\nENV ON 2\nSHARE {}\nUNSHARE\n"))
	got, err := initialFrame(input)
	if err != nil || len(got) != len(header) || got[len(got)-1] != '\n' {
		t.Fatal("valid initial frame refused")
	}
	commands := make(chan string, 8)
	readControls(input, commands)
	for _, want := range []string{"CHECK", "LOCATION", "ENV SLEEP 1", "ENV ON 2", "SHARE {}", "UNSHARE"} {
		if len(commands) == 0 || <-commands != want {
			t.Fatal("lost control command")
		}
	}
	for _, line := range []string{"LOCATION https://example.org\n", "UNSHARE extra\n", "CHECK", "SHARE " + strings.Repeat("x", 1024) + "\n"} {
		readControls(bufio.NewReader(strings.NewReader(line)), commands)
		if len(commands) != 0 {
			t.Fatal("unsafe or partial control command")
		}
	}
	if _, err := initialFrame(bufio.NewReader(strings.NewReader("x" + header))); err == nil {
		t.Fatal("oversized session accepted")
	}
}

func TestLocationRequiresPublicSingleResponse(t *testing.T) {
	for _, tc := range []struct{ ip, zone, expectedIP, expectedZone string }{
		{"8.8.8.8", "Europe/Berlin", "8.8.8.8", "Europe/Berlin"},
		{"2606:4700:4700::1111", "Asia/Tehran", "2606:4700:4700::1111", "Asia/Tehran"},
		{"::ffff:1.1.1.1", "Etc/UTC", "1.1.1.1", "Etc/UTC"},
		{"8.8.4.4", "../etc/passwd", "8.8.4.4", ""},
		{"8.8.4.4", "Missing/Unrecognized", "8.8.4.4", ""},
		{"127.0.0.1", "UTC", "", ""}, {"10.0.0.1", "UTC", "", ""}, {"::ffff:192.168.3.2", "UTC", "", ""},
		{"2001:db8::1", "UTC", "", ""}, {"100.64.5.1", "UTC", "", ""}, {"example.com", "UTC", "", ""},
	} {
		data, _ := json.Marshal(map[string]any{"success": true, "ip": tc.ip, "timezone": map[string]string{"id": tc.zone}})
		got := parseExit(data)
		if got.IP != tc.expectedIP || got.Zone != tc.expectedZone {
			t.Fatalf("incorrect location for %s / %s", tc.ip, tc.zone)
		}
	}
	for _, b := range []string{`{"success":false,"ip":"8.8.8.8"}`, `{"success":true,"ip":"8.8.8.8"}{}`, strings.Repeat(" ", 16385)} {
		if parseExit([]byte(b)) != (exitLocation{}) {
			t.Fatal("malformed response accepted")
		}
	}
	for _, u := range []*url.URL{nil, {}, {Scheme: "http", Host: "127.0.0.1:8080"}, {Scheme: "http", Host: "10.1.1.1:8080", User: url.UserPassword("x", "y")}} {
		if authenticatedProbe(u) || lookupExit(context.Background(), u) != (exitLocation{}) {
			t.Fatal("unauthenticated or external probe permitted")
		}
	}
}

// Simulates the loopback proxy and TLS peer in the same socket. It never
// resolves the test domain or opens a non-loopback network connection.
func TestTLSRequiresAuthenticatedProxyAndCorrectIdentity(t *testing.T) {
	fixture := httptest.NewTLSServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {}))
	defer fixture.Close()
	ca := x509.NewCertPool()
	ca.AddCert(fixture.Certificate())
	for _, tc := range []struct {
		name   string
		roots  *x509.CertPool
		status int
		pass   bool
	}{
		{"example.com", ca, 200, true},
		{"wrong.invalid", ca, 200, false},
		{"example.com", x509.NewCertPool(), 200, false},
		{"example.com", ca, 407, false},
	} {
		listener, err := net.Listen("tcp4", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		proxy := &url.URL{Scheme: "http", Host: listener.Addr().String(), User: url.UserPassword("unit", "test-only")}
		auth := make(chan bool, 1)
		go func(host string, status int) {
			conn, err := listener.Accept()
			if err != nil {
				auth <- false
				return
			}
			defer conn.Close()
			_ = conn.SetDeadline(time.Now().Add(5 * time.Second))
			req, err := http.ReadRequest(bufio.NewReader(conn))
			auth <- err == nil && req.Method == http.MethodConnect && req.Host == host+":443" &&
				req.Header.Get("Proxy-Authorization") == "Basic "+base64.StdEncoding.EncodeToString([]byte("unit:test-only"))
			_, _ = fmt.Fprintf(conn, "HTTP/1.1 %d Proxy\r\n\r\n", status)
			if status == 200 {
				_ = tls.Server(conn, &tls.Config{Certificates: fixture.TLS.Certificates}).Handshake()
			}
		}(tc.name, tc.status)
		accepted := verifyTLS(context.Background(), proxy, tc.name, tc.roots)
		_ = listener.Close()
		if !<-auth || accepted != tc.pass {
			t.Fatalf("TLS verification failed for %s, status %d", tc.name, tc.status)
		}
	}
}

func TestAppTotalsBoundedPrivateAndConcurrent(t *testing.T) {
	if usageName([]string{"/Users/Private/Browser.app/Contents/Frameworks/Child.app/Contents/MacOS/Child"}) != "Browser" ||
		usageName([]string{"/usr/bin/curl"}) != "curl" || usageName(nil) != otherLabel ||
		usageName([]string{"/Users/Private/__shared__"}) != otherLabel {
		t.Fatal("wrong owner")
	}
	var u appUsage
	var workers sync.WaitGroup
	for i := 0; i < 8; i++ {
		workers.Add(1)
		go func() {
			defer workers.Done()
			for j := 0; j < 90; j++ {
				u.forName("Browser").upload.Add(1)
			}
		}()
	}
	workers.Wait()
	u.forName(sharedLabel).download.Add(88)
	for i := 0; i < 600; i++ {
		name := fmt.Sprintf("/Users/Private/%d\u202e%s.app/Contents/MacOS/app", i, strings.Repeat("آ", 50))
		u.forName(usageName([]string{name})).upload.Add(1)
	}
	frame := u.frame()
	if !strings.HasPrefix(frame, "APPS ") || strings.Contains(frame, "Private") || strings.Contains(frame, "\u202e") || len(frame) > 32768 {
		t.Fatal("excessive or sensitive output")
	}
	var got map[string][2]int64
	if json.Unmarshal([]byte(frame[5:]), &got) != nil || got["Browser"][0] != 720 || got[sharedLabel][1] != 88 || got[otherLabel][0] == 0 {
		t.Fatal("inconsistent usage snapshot")
	}
	var total int64
	for _, pair := range got {
		total += pair[0]
	}
	if total != 1320 {
		t.Fatal("lost bytes when exceeding app limit")
	}
}
