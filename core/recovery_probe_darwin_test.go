// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"testing"
)

func TestRecoveryRefusesNonphysicalRoutes(t *testing.T) {
	for _, name := range []string{"", "lo0", "utun0", "bridge0"} {
		if physicalInternet(context.Background(), name) {
			t.Fatal("nonphysical interface proved internet reachability")
		}
	}
}
