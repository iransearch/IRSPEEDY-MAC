// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"encoding/json"
	"errors"
	"testing"

	"ThroneCore/internal/boxmain"
)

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
