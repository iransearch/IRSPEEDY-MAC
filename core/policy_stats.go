// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync/atomic"
	"time"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-tun"
	counter "github.com/sagernet/sing/common/bufio"
	N "github.com/sagernet/sing/common/network"
)

// Count payload at the inbound boundary. Exclude health checks and explicit
// bypass traffic. Only sanitized application totals are retained in memory.
type meter struct {
	upload, download, hotspotFlows atomic.Int64
	hotspot                        lanLease
	usage                          appUsage
}

func (m *meter) application(meta adapter.InboundContext) *usagePair {
	if meta.Inbound == "lan" || (meta.Inbound == "device" && m.hotspot.client(meta.Source.Addr.Unmap())) {
		return m.usage.forName(sharedLabel)
	}
	if meta.ProcessInfo != nil {
		return m.usage.forName(usageName(meta.ProcessInfo.ProcessPaths))
	}
	return m.usage.forName(otherLabel)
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
	app := m.application(meta)
	return counter.NewInt64CounterConn(conn, []*atomic.Int64{&m.upload, &app.upload}, []*atomic.Int64{&m.download, &app.download})
}

func (m *meter) RoutedPacketConnection(_ context.Context, conn N.PacketConn, meta adapter.InboundContext, _ adapter.Rule, out adapter.Outbound) N.PacketConn {
	if !m.observe(meta, out) {
		return conn
	}
	app := m.application(meta)
	return counter.NewInt64CounterPacketConn(conn, []*atomic.Int64{&m.upload, &app.upload}, nil, []*atomic.Int64{&m.download, &app.download}, nil)
}

func (m *meter) RoutedFlow(_ context.Context, meta adapter.InboundContext, _ adapter.Rule, out adapter.Outbound) tun.FlowTracker {
	if !m.observe(meta, out) {
		return nil
	}
	return &meteredFlow{m, m.application(meta)}
}

type meteredFlow struct {
	total *meter
	app   *usagePair
}

func (m *meteredFlow) AttachFlow(tun.FlowHandle) {}
func (m *meteredFlow) CountForward(n int)        { m.total.upload.Add(int64(n)); m.app.upload.Add(int64(n)) }
func (m *meteredFlow) CountReverse(n int) {
	m.total.download.Add(int64(n))
	m.app.download.Add(int64(n))
}
func (m *meteredFlow) FlowEstablished()              {}
func (m *meteredFlow) CloseFlow(tun.FlowCloseReason) {}

func (m *meter) report(failures int) string {
	return fmt.Sprintf("STATS %d %d %d %d", m.upload.Load(), m.download.Load(), failures, m.hotspotFlows.Load())
}

// Probe the authenticated primary pool, never the default OS path. Allow
// traffic to continue during transient failures, then exit so the owner can
// restore settings before rebuilding the pool. Closing stdin always wins.
func (m *meter) monitor(client *http.Client, target string, state activePolicy, stop <-chan struct{}, commands <-chan string, probe *url.URL, share *shareController) error {
	ticker := time.NewTicker(2 * time.Second)
	defer ticker.Stop()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	replies := make(chan bool, 1)
	responses := make(chan probeReply, 2)
	active := make(map[string]bool)
	failures := 0
	next := time.Now().Add(20 * time.Second)
	checking := false
	for {
		select {
		case <-stop:
			return nil
		case line := <-commands:
			if line == "UNSHARE" || strings.HasPrefix(line, "SHARE ") {
				fmt.Println(share.control(line))
			} else if (line == "CHECK" || line == "LOCATION") && !active[line] {
				active[line] = true
				go runProbe(ctx, probe, line, responses)
			}
		case response := <-responses:
			delete(active, response.command)
			encoded, _ := json.Marshal(response.payload)
			fmt.Printf("%s %s\n", response.command, encoded)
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
			if !share.live() {
				share.stop()
				fmt.Println(share.response(false))
			}
			if !state.hotspot.live(true) {
				return failed
			}
			fmt.Println(m.report(failures))
			fmt.Println(m.usage.frame())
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
