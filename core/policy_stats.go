// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"fmt"
	"net"
	"net/http"
	"sync/atomic"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-tun"
	counter "github.com/sagernet/sing/common/bufio"
	N "github.com/sagernet/sing/common/network"
)

// Count payload at the inbound boundary. Do not retain destinations or
// process names. Exclude health checks and explicit bypass traffic.
type meter struct {
	upload, download, hotspotFlows atomic.Int64
	hotspot                        lanLease
}

var _ adapter.ConnectionTracker = (*meter)(nil)

func (m *meter) observe(meta adapter.InboundContext, out adapter.Outbound) bool {
	if meta.Inbound == "probe" || out == nil || out.Tag() == "direct" {
		return false
	}
	if meta.Inbound == "device" && m.hotspot.client(meta.Source.Addr.Unmap()) {
		m.hotspotFlows.Add(1)
	}
	return true
}

func (m *meter) RoutedConnection(_ context.Context, conn net.Conn, meta adapter.InboundContext, _ adapter.Rule, out adapter.Outbound) net.Conn {
	if !m.observe(meta, out) {
		return conn
	}
	return counter.NewInt64CounterConn(conn, []*atomic.Int64{&m.upload}, []*atomic.Int64{&m.download})
}

func (m *meter) RoutedPacketConnection(_ context.Context, conn N.PacketConn, meta adapter.InboundContext, _ adapter.Rule, out adapter.Outbound) N.PacketConn {
	if !m.observe(meta, out) {
		return conn
	}
	return counter.NewInt64CounterPacketConn(conn, []*atomic.Int64{&m.upload}, nil, []*atomic.Int64{&m.download}, nil)
}

func (m *meter) RoutedFlow(_ context.Context, meta adapter.InboundContext, _ adapter.Rule, out adapter.Outbound) tun.FlowTracker {
	if !m.observe(meta, out) {
		return nil
	}
	return m
}

func (m *meter) AttachFlow(tun.FlowHandle)     {}
func (m *meter) CountForward(n int)            { m.upload.Add(int64(n)) }
func (m *meter) CountReverse(n int)            { m.download.Add(int64(n)) }
func (m *meter) FlowEstablished()              {}
func (m *meter) CloseFlow(tun.FlowCloseReason) {}

func (m *meter) report(failures int) string {
	return fmt.Sprintf("STATS %d %d %d %d", m.upload.Load(), m.download.Load(), failures, m.hotspotFlows.Load())
}

// Probe the authenticated primary pool, never the default OS path. Allow
// traffic to continue during transient failures, then exit so the owner can
// restore settings before rebuilding the pool. Closing stdin always wins.
func (m *meter) monitor(client *http.Client, target string, state activePolicy, stop <-chan struct{}) error {
	ticker := time.NewTicker(2 * time.Second)
	defer ticker.Stop()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	replies := make(chan bool, 1)
	failures := 0
	next := time.Now().Add(20 * time.Second)
	checking := false
	for {
		select {
		case <-stop:
			return nil
		case ok := <-replies:
			checking = false
			if ok {
				failures = 0
			} else {
				failures++
			}
			if failures >= 3 {
				fmt.Println(m.report(failures))
				return failed
			}
		case now := <-ticker.C:
			if !state.lan.live(false) || !state.hotspot.live(true) {
				return failed
			}
			fmt.Println(m.report(failures))
			if !checking && !now.Before(next) {
				checking = true
				next = now.Add(20 * time.Second)
				go func() {
					req, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
					if err != nil {
						replies <- false
						return
					}
					reply, err := client.Do(req)
					if err != nil {
						replies <- false
						return
					}
					_ = reply.Body.Close()
					replies <- reply.StatusCode == http.StatusNoContent
				}()
			}
		}
	}
}
