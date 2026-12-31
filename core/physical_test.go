package main

import (
	"context"
	"net"
	"strings"
	"testing"
	"time"
)

func TestRunnerPhysical(t *testing.T) {
	interfaces, err := net.Interfaces()
	if err != nil {
		t.Fatal("interface listing failed")
	}
	for _, iface := range interfaces {
		if !strings.HasPrefix(iface.Name, "en") || iface.Flags&net.FlagUp == 0 {
			continue
		}
		ctx, cancel := context.WithTimeout(t.Context(), 6*time.Second)
		online := physicalInternet(ctx, iface.Name)
		cancel()
		if online {
			t.Log("verified outside interface TLS")
			return
		}
	}
	t.Error("no confirmed bound interface TLS")
}
