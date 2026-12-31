// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net"
	"net/url"
	"strings"
	"sync/atomic"
	"time"

	"ThroneCore/internal/netmon"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/protocol/group"
	"github.com/sagernet/sing-tun"
	counter "github.com/sagernet/sing/common/bufio"
	N "github.com/sagernet/sing/common/network"
)

// Count payload at the inbound boundary. Direct routes tracked by the core
// count only in the per-application table, never in the tunnel meter.
// Exclude internal probes and keep only sanitized labels.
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

func (m *meter) counters(meta adapter.InboundContext, out adapter.Outbound) (up, down []*atomic.Int64) {
	if out == nil || meta.Inbound == "probe" {
		return nil, nil
	}
	app := m.application(meta)
	if !m.observe(meta, out) {
		return []*atomic.Int64{&app.upload}, []*atomic.Int64{&app.download}
	}
	return []*atomic.Int64{&m.upload, &app.upload}, []*atomic.Int64{&m.download, &app.download}
}

func (m *meter) RoutedConnection(_ context.Context, conn net.Conn, meta adapter.InboundContext, _ adapter.Rule, out adapter.Outbound) net.Conn {
	up, down := m.counters(meta, out)
	if up == nil {
		return conn
	}
	return counter.NewInt64CounterConn(conn, up, down)
}

func (m *meter) RoutedPacketConnection(_ context.Context, conn N.PacketConn, meta adapter.InboundContext, _ adapter.Rule, out adapter.Outbound) N.PacketConn {
	up, down := m.counters(meta, out)
	if up == nil {
		return conn
	}
	return counter.NewInt64CounterPacketConn(conn, up, nil, down, nil)
}

func (m *meter) RoutedFlow(_ context.Context, meta adapter.InboundContext, _ adapter.Rule, out adapter.Outbound) tun.FlowTracker {
	if out == nil || meta.Inbound == "probe" {
		return nil
	}
	flow := &meteredFlow{app: m.application(meta)}
	if !m.observe(meta, out) {
		return flow
	}
	flow.total = m
	// Flow outbounds (including WireGuard) bypass the selector's stream wrapper.
	for _, hop := range meta.OutboundChain {
		if main, ok := hop.(*group.AutoSelector); ok && main.Tag() == "pool" {
			flow.main = main
			break
		}
	}
	return flow
}

type meteredFlow struct {
	main  *group.AutoSelector
	total *meter
	app   *usagePair
}

func (m *meteredFlow) AttachFlow(tun.FlowHandle) {}
func (m *meteredFlow) CountForward(n int) {
	if m.total != nil {
		m.total.upload.Add(int64(n))
	}
	m.app.upload.Add(int64(n))
}
func (m *meteredFlow) CountReverse(n int) {
	if n > 0 && m.main != nil {
		m.main.ObserveMainReply()
	}
	if m.total != nil {
		m.total.download.Add(int64(n))
	}
	m.app.download.Add(int64(n))
}
func (m *meteredFlow) FlowEstablished()              {}
func (m *meteredFlow) CloseFlow(tun.FlowCloseReason) {}

func (m *meter) report(failures int) string {
	return fmt.Sprintf("STATS %d %d %d %d", m.upload.Load(), m.download.Load(), failures, m.hotspotFlows.Load())
}

// The same heartbeat protects proxy ownership, sharing and app statistics.
// Pool observation only reads memory. One cancellable worker owns any network
// review and stages new transports without blocking commands or the heartbeat.
func physicalName() string {
	if iface := netmon.DefaultInterface(); iface != nil {
		return iface.Name
	}
	return ""
}

func (m *meter) monitor(ctx context.Context, state activePolicy, commands <-chan string, probe *url.URL, share *shareController, p *poolSession) error {
	ticker := time.NewTicker(time.Second)
	var usageOnly bool
	defer ticker.Stop()
	defer group.SetScreenOff(false)
	responses := make(chan probeReply, 2)
	active := make(map[string]bool)
	var clock recoveryClock
	env := environment{mode: "ON"}
	var next time.Time
	var job *review
	var jobCtx context.Context
	var cancel context.CancelFunc
	results := make(chan reviewResult, 1)
	// The owner terminates a stuck engine. Never launch another rebuild while
	// a previous generation is still retiring, even if a transport hangs.
	var retiredDone <-chan struct{}
	var retirementDeadline, reviewDeadline time.Time
	var baseline bool
	var generation uint64
	defer func() {
		if cancel != nil {
			cancel()
			select {
			case r := <-results:
				if r.candidate != nil {
					r.candidate.close()
				}
			case <-time.After(2 * time.Second):
			}
		}
		if retiredDone != nil {
			select {
			case <-retiredDone:
			case <-time.After(2 * time.Second):
			}
		}
	}()
	failures := 0
	for {
		select {
		case <-ctx.Done():
			return nil
		case line := <-commands:
			if change, ok := parseEnvironment(line); ok {
				group.SetScreenOff(change.mode == "OFF" || change.paused())
				if (baseline && change.generation != env.generation) || change.paused() != env.paused() {
					if cancel != nil {
						cancel()
					}
					clock.invalidate()
					failures = 0
					selector := p.active.selector
					if change.paused() != env.paused() {
						selector.PauseMainPool(change.paused())
					} else if !change.paused() {
						selector.InvalidateMainPool()
					}
				}
				baseline = true
				env = change
				next = time.Time{}
			} else if line == "UNSHARE" || strings.HasPrefix(line, "SHARE ") {
				fmt.Fprintln(protocolOutput, share.control(line))
			} else if (line == "CHECK" || line == "LOCATION") && !active[line] {
				active[line] = true
				go runProbe(ctx, probe, line, responses)
			}
		case response := <-responses:
			delete(active, response.command)
			encoded, _ := json.Marshal(response.payload)
			fmt.Fprintf(protocolOutput, "%s %s\n", response.command, encoded)
		case <-retiredDone:
			retiredDone = nil
		case result := <-results:
			var err error
			if result.candidate != nil {
				retired, problem := p.publish(result.candidate, func() bool {
					return result.current(time.Now()) && job.valid(jobCtx)
				})
				done := make(chan struct{})
				retiredDone = done
				retirementDeadline = time.Now().Add(8 * time.Second)
				go func() { defer close(done); retired.close() }()
				err = problem
			}
			if jobCtx.Err() != nil {
				result.canceled = true
			}
			cancel()
			job, jobCtx, cancel = nil, nil, nil
			clock.finish(time.Now(), result)
			if err != nil {
				return err
			}
		case now := <-ticker.C:
			usageOnly = !usageOnly
			if usageOnly {
				if !env.paused() && env.mode != "OFF" {
					fmt.Fprintln(protocolOutput, m.usage.frame())
				}
				continue
			}
			if (retiredDone != nil && now.After(retirementDeadline)) || (cancel != nil && now.After(reviewDeadline)) {
				return failed
			}
			if !share.live() {
				share.stop()
				fmt.Fprintln(protocolOutput, share.response(false))
			}
			if !state.hotspot.live(true) {
				return failed
			}
			if !env.paused() && !now.Before(next) {
				next = now.Add(env.period())
				current := p.active
				status, gen, tags := current.selector.MainPoolState()
				if generation != gen && status != "USABLE" {
					clock.invalidate()
				}
				generation = gen
				if exhausted(status) {
					failures = 1
				} else {
					failures = 0
				}
				if cancel != nil && !job.valid(jobCtx) {
					cancel()
				}
				if retiredDone == nil && clock.due(now, status) {
					job = &review{health: current.selector, paths: current.paths, generation: gen,
						iface: physicalName(), since: clock.since, discovery: clock.discovery,
						network: physicalName, online: physicalInternet, pair: confirmPoolTLS, test: recoverMember, stage: p.stage}
					// Two physical checks, two paired TLS checks, one 8 s
					// transfer per wave, queue slack and a bounded staging period.
					budget := time.Duration((len(tags)+3)/4)*12*time.Second + 40*time.Second
					jobCtx, cancel = context.WithTimeout(ctx, budget)
					reviewDeadline = now.Add(budget + 8*time.Second)
					go func(ctx context.Context, a *review) {
						if !current.complete() {
							results <- reviewResult{canceled: true}
							return
						}
						results <- a.ConfirmPoolExhausted(ctx)
					}(jobCtx, job)
				}
			}
			fmt.Fprintln(protocolOutput, m.report(failures))
			fmt.Fprintln(protocolOutput, m.usage.frame())
		}
	}
}
