// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"testing"
	"time"

	"ThroneCore/internal/boxmain"
)

// Run the pinned engine, not just its JSON parser. The ordinary pool always
// chooses member-0, so a transfer via member-1 also proves reserve targeting.
// Every possible route, including the two policy decoys, ends on loopback.
func TestRecoveryAuthenticatedMemberPaths(t *testing.T) {
	tags := []string{"member-0", "member-1"}
	outbounds := []object{{"type": "selector", "tag": "pool", "outbounds": tags, "default": tags[0]}}
	hits := make(chan string, 8)
	probes := make(map[string]memberProbe)
	for _, tag := range []string{"member-0", "member-1", "ai-pool", "direct"} {
		probe := recoveryFixture(t, http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			hits <- tag
			io.WriteString(w, strings.Repeat("x", recoverySize))
		}))
		probes[tag] = probe
		port, err := strconv.Atoi(probe.path.Port())
		if err != nil {
			t.Fatal("invalid fixture port")
		}
		pass, _ := probe.path.User.Password()
		outbounds = append(outbounds, object{
			"type": "http", "tag": tag, "server": loopback, "server_port": port,
			"username": probe.path.User.Username(), "password": pass,
		})
	}
	cfg := object{
		"log": object{"disabled": true}, "inbounds": []object{}, "outbounds": outbounds,
		"route": object{"final": "direct", "rules": []object{
			{"domain": "ai.example.com", "action": "route", "outbound": "ai-pool"},
		}},
	}
	var ports reservations
	port, err := ports.allocate()
	if err != nil {
		t.Fatal("cannot reserve fixture port")
	}
	defer ports.release()
	paths := memberPaths(cfg, port, tags)
	raw, err := json.Marshal(cfg)
	if err != nil {
		t.Fatal("invalid fixture configuration")
	}
	ports.release()
	engine, cancel, err := boxmain.Create(raw, nil)
	if err != nil {
		t.Fatal("engine rejected authenticated probe paths")
	}
	defer engine.CloseWithTimeout(cancel, 2*time.Second, func(...any) {}, true)
	for _, key := range []string{"member-0", "member-1", "pool"} {
		want := key
		if key == "pool" {
			want = tags[0]
		}
		probe := probes[want]
		probe.path = paths[key]
		for _, host := range []string{"ai.example.com", "direct.example.com"} {
			ctx, stop := context.WithTimeout(context.Background(), 4*time.Second)
			_, got := probe.download(ctx, "https://"+host+"/ok", 2*time.Second)
			stop()
			if got != probeHealthy {
				t.Fatalf("verified transfer failed for %s", key)
			}
			select {
			case tag := <-hits:
				if tag != want {
					t.Fatalf("%s unexpectedly reached %s", key, tag)
				}
			default:
				t.Fatal("transfer did not reach a fixture")
			}
		}
	}
	bad := *paths[tags[1]]
	bad.User = url.UserPassword(bad.User.Username(), "wrong")
	ctx, stop := context.WithTimeout(context.Background(), 4*time.Second)
	defer stop()
	probe := memberProbe{path: &bad, roots: probes[tags[1]].roots}
	if _, got := probe.download(ctx, "https://ai.example.com/ok", time.Second); got != probeUnknown || len(hits) != 0 {
		t.Fatal("invalid local credentials were not rejected")
	}
}
