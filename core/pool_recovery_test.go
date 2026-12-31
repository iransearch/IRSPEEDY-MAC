// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"fmt"
	"net/url"
	"runtime"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

type evidenceFixture struct {
	state                                          string
	epoch                                          atomic.Uint64
	tags                                           []string
	recovered                                      string
	failed, stalls, undone, physical, tls, rebuild int
	transfer, active, peak                         atomic.Int32
}

func (f *evidenceFixture) MainPoolState() (string, uint64, []string) {
	return f.state, f.epoch.Load(), f.tags
}
func (f *evidenceFixture) MainPoolUnmeasured() []string { return f.tags[1:] }
func (f *evidenceFixture) RecoverMainPoolMember(gen uint64, tag string, d time.Duration) bool {
	if d <= 0 || !f.epoch.CompareAndSwap(gen, gen+1) {
		return false
	}
	f.recovered = tag
	return true
}
func (f *evidenceFixture) RecordMainPoolFailures(gen uint64, tags []string) bool {
	f.failed += len(tags)
	return gen == f.epoch.Load()
}
func (f *evidenceFixture) RecordMainPoolStalls(gen uint64, tags []string) bool {
	f.stalls += len(tags)
	return gen == f.epoch.Load()
}
func (f *evidenceFixture) UndoMainPoolFailures(time.Time) { f.undone++ }
func (f *evidenceFixture) AcquireMainPoolProbe(ctx context.Context) (func(), bool) {
	n := f.active.Add(1)
	for prev := f.peak.Load(); n > prev && !f.peak.CompareAndSwap(prev, n); prev = f.peak.Load() {
	}
	return func() { f.active.Add(-1) }, true
}

func reviewFixture(t *testing.T, count int) (*review, *evidenceFixture) {
	t.Helper()
	f := &evidenceFixture{state: "DEAD"}
	paths := map[string]*url.URL{}
	for i := range count {
		tag := fmt.Sprintf("member-%d", i)
		f.tags = append(f.tags, tag)
		paths[tag] = &url.URL{Host: tag}
	}
	a := &review{health: f, paths: paths, iface: "en0", since: time.Now().Add(-outageWindow),
		network: func() string { return "en0" },
		online:  func(context.Context, string) bool { f.physical++; return true },
		pair: func(_ context.Context, p [2]*url.URL) probeVerdict {
			if f.physical != 1 || (p[0] == p[1]) != (count == 1) || f.tls > 0 && int(f.transfer.Load()) != count {
				t.Error("wrong proof order or member selection")
			}
			f.tls++
			return probeDead
		},
		test: func(context.Context, *url.URL) (time.Duration, probeVerdict) {
			f.transfer.Add(1)
			time.Sleep(time.Millisecond)
			return 0, probeDead
		},
		stage: func(ctx context.Context) *poolRuntime {
			f.rebuild++
			deadline, ok := ctx.Deadline()
			if !ok || time.Until(deadline) > proofTTL || f.physical != 2 || f.tls != 2 || f.failed != count {
				t.Error("unauthorized reload")
			}
			return nil // Simulate failed construction, old box must remain reachable.
		},
	}
	return a, f
}

func TestRecoveryExhaustionProof(t *testing.T) {
	for _, n := range []int{1, 2, 17} {
		a, f := reviewFixture(t, n)
		r := a.ConfirmPoolExhausted(t.Context())
		if !r.attempt || f.rebuild != 1 || f.peak.Load() > 4 || f.active.Load() != 0 || !r.current(r.confirmed) || r.current(r.confirmed.Add(proofTTL)) {
			t.Fatal("missing proof, excess capacity or stale proof")
		}
	}
	a, f := reviewFixture(t, 9)
	a.discovery = true
	f.state = "UNMEASURED"
	if a.ConfirmPoolExhausted(t.Context()).attempt || f.failed != 8 || f.tls != 0 {
		t.Fatal("discovery triggered a rebuild or ignored reserve")
	}
	a, f = reviewFixture(t, 5)
	a.test = func(context.Context, *url.URL) (time.Duration, probeVerdict) {
		f.transfer.Add(1)
		return 0, probeStalled
	}
	if r := a.ConfirmPoolExhausted(t.Context()); !r.attempt || !r.stall || f.stalls != 5 {
		t.Fatal("missed conclusive stalls")
	}
}

func TestRecoveryVeto(t *testing.T) {
	for _, scenario := range []string{"offline", "offline-final", "first-tls", "last-tls", "unknown-tls", "unknown-member", "reserve", "passive", "wifi-to-ethernet", "disconnect", "sleep", "no-path", "missing-credential"} {
		t.Run(scenario, func(t *testing.T) {
			a, f := reviewFixture(t, 12)
			ctx, cancel := context.WithCancel(t.Context())
			defer cancel()
			var networkChanged atomic.Bool
			a.network = func() string {
				if networkChanged.Load() {
					return "en1"
				}
				return "en0"
			}
			if scenario == "no-path" {
				a.iface = ""
			}
			if scenario == "missing-credential" {
				delete(a.paths, "member-4")
			}
			a.online = func(context.Context, string) bool {
				f.physical++
				return scenario != "offline" && !(f.physical == 2 && scenario == "offline-final")
			}
			a.pair = func(context.Context, [2]*url.URL) probeVerdict {
				f.tls++
				if scenario == "first-tls" || (scenario == "last-tls" && f.tls == 2) {
					return probeHealthy
				}
				if scenario == "unknown-tls" {
					return probeUnknown
				}
				return probeDead
			}
			a.test = func(ctx context.Context, path *url.URL) (time.Duration, probeVerdict) {
				f.transfer.Add(1)
				switch scenario {
				case "unknown-member":
					if path.Host == "member-3" {
						return 0, probeUnknown
					}
				case "reserve":
					if path.Host == "member-11" {
						return 12 * time.Millisecond, probeHealthy
					}
				case "passive":
					f.epoch.Add(1)
				case "wifi-to-ethernet":
					networkChanged.Store(true)
				case "sleep", "disconnect":
					cancel()
				}
				return 0, probeDead
			}
			if a.ConfirmPoolExhausted(ctx).attempt || f.rebuild != 0 || f.failed != 0 || f.active.Load() != 0 {
				t.Fatal("false exhaustion, penalty or leak")
			}
			if scenario == "reserve" && f.recovered != "member-11" {
				t.Fatal("reserve not published")
			}
			if strings.HasPrefix(scenario, "offline") && f.undone != 1 {
				t.Fatal("offline failures left in ranking")
			}
			if scenario == "first-tls" && f.transfer.Load() != 0 {
				t.Fatal("ignored TLS success")
			}
		})
	}
}

func TestRecoveryClock(t *testing.T) {
	now := time.Unix(10000, 0)
	var c recoveryClock
	for _, state := range []string{"DEAD", "USABLE", "PAUSED", "UNMEASURED", "DEAD"} {
		if c.due(now, state) {
			t.Fatal("outage was not continuous")
		}
		now = now.Add(10 * time.Second)
	}
	if c.due(now.Add(9*time.Second), "DEAD") {
		t.Fatal("early")
	}
	now = now.Add(10 * time.Second)
	for _, wait := range []int{60, 120, 240, 480, 600, 600} {
		if !c.due(now, "DEAD") || c.due(now.Add(time.Hour), "DEAD") {
			t.Fatal("concurrent recovery or missed retry")
		}
		c.finish(now, reviewResult{attempt: true})
		if c.wait != time.Duration(wait)*time.Second {
			t.Fatal("backoff")
		}
		c.invalidate() // wake or reload
		c.due(now, "DEAD")
		now = now.Add(c.wait)
		if c.due(now.Add(-time.Millisecond), "DEAD") {
			t.Fatal("reload erased backoff")
		}
	}
	c.finish(now, reviewResult{attempt: true, stall: true})
	c.due(now, "USABLE")
	c.due(now.Add(9*time.Minute), "USABLE")
	if c.wait == 0 {
		t.Fatal("early stall reset")
	}
	c.due(now.Add(10*time.Minute), "USABLE")
	if c.wait != 0 || !c.next.IsZero() {
		t.Fatal("stable recovery did not reset budget")
	}
}

func TestRecoveryEnvironmentProtocol(t *testing.T) {
	for _, mode := range []string{"SLEEP", "ON", "OFF", "OFFLINE"} {
		env, ok := parseEnvironment("ENV " + mode + " 4294967295")
		if !ok || env.paused() != (mode == "SLEEP" || mode == "OFFLINE") || (env.period() == 10*time.Second) != (mode == "OFF") {
			t.Fatal("wrong power schedule")
		}
	}
	for _, line := range []string{"ENV OFF 01", "ENV OFF 4294967296", "ENV ON -1", "ENV  ON 3", "ENV SLEEP 1\nCHECK", "ENV OTHER 2"} {
		if _, ok := parseEnvironment(line); ok {
			t.Fatal("unsafe control")
		}
	}
}

func TestRecoveryCancellationBounded(t *testing.T) {
	before := runtime.NumGoroutine()
	for range 64 {
		a, f := reviewFixture(t, 32)
		ctx, stop := context.WithCancel(t.Context())
		a.test = func(ctx context.Context, _ *url.URL) (time.Duration, probeVerdict) {
			stop()
			<-ctx.Done()
			return 0, probeUnknown
		}
		result := a.ConfirmPoolExhausted(ctx)
		stop()
		if !result.canceled || f.active.Load() != 0 || f.failed != 0 {
			t.Fatal("canceled work outlived review")
		}
	}
	runtime.Gosched()
	if runtime.NumGoroutine() > before+4 {
		t.Fatal("cancellation leaked workers")
	}
}
