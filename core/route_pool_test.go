// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"testing"

	"ThroneCore/internal/boxmain"
)

func TestProtocolExcludesMonitorDiagnostics(t *testing.T) {
	reader, stdout, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer reader.Close()
	protocol, err := isolateProtocol(stdout)
	if err != nil {
		stdout.Close()
		t.Fatal(err)
	}

	// Even a cached handle to stdout must no longer reach the frame reader.
	fmt.Fprintln(stdout, "Could not start monitor")
	fmt.Fprintln(protocol, "READY 0 42")
	fmt.Fprintln(stdout, "unexpected library message")
	fmt.Fprintln(protocol, "STATS 1 2 0 0")
	if err := errors.Join(protocol.Close(), stdout.Close()); err != nil {
		t.Fatal(err)
	}
	got, err := io.ReadAll(reader)
	if err != nil || string(got) != "READY 0 42\nSTATS 1 2 0 0\n" {
		t.Fatal("startup or status frame was lost or contaminated")
	}
}

// Check builds and closes the pinned engine without Start. No interface,
// network settings or external connections are created by this test.
func TestFullTunnelConfiguration(t *testing.T) {
	cfg := object{
		"log": object{"disabled": true},
		"outbounds": []object{
			routePool("pool", []string{"member-0"}, probeURL),
			{"type": "socks", "tag": "member-0", "server": loopback, "server_port": 18081, "version": "5"},
		},
	}
	configureTUN(cfg)
	addProbe(cfg, 18080, "test", "example")
	policy := connectionPolicy{session: true, Smart: true}
	if _, err := policy.compile(cfg, true, false, false); err != nil {
		t.Fatal(err)
	}
	in := cfg["inbounds"].([]object)
	if len(in) != 2 || in[0]["type"] != "tun" || in[0]["auto_route"] != true ||
		in[1]["tag"] != "probe" || in[1]["listen"] != loopback || in[1]["users"] == nil {
		t.Fatal("expected a full tunnel and an authenticated loopback probe")
	}
	raw, err := json.Marshal(cfg)
	if err != nil {
		t.Fatal(err)
	}
	if err := boxmain.Check(raw); err != nil {
		t.Fatal("pinned engine rejected full tunnel configuration")
	}
}

func TestStablePoolAndIsolatedMeasurements(t *testing.T) {
	for _, members := range [][]string{{"first"}, {"first", "second", "third"}} {
		cfg := sampleConfig()
		pool := routePool("pool", members, probeURL)
		if len(members) == 1 {
			if pool["type"] != "selector" || pool["url"] != nil {
				t.Fatal("single path unexpectedly schedules background tests")
			}
		} else if pool["type"] != "auto-selector" || pool["balance"] != false ||
			pool["dial_retries"] != 2 || pool["passive"].(object)["enabled"] != true {
			t.Fatal("expected stable selection with passive failover")
		}
		out := []object{pool}
		for _, tag := range members {
			out = append(out, object{"type": "direct", "tag": tag})
		}
		cfg["outbounds"] = out
		raw, err := json.Marshal(cfg)
		if err != nil {
			t.Fatal(err)
		}
		if err := boxmain.Check(raw); err != nil {
			t.Fatal(err)
		}
	}
}

func TestWaitForNetworkCanHandleLatePublicationOrCancel(t *testing.T) {
	stop := make(chan struct{})
	calls := 0
	if err := waitForNetwork(stop, func() bool {
		calls++
		return calls == 2
	}); err != nil {
		t.Fatal(err)
	}
	close(stop)
	if err := waitForNetwork(stop, func() bool { return false }); !errors.Is(err, context.Canceled) {
		t.Fatal("did not stop waiting for the default network")
	}
}
