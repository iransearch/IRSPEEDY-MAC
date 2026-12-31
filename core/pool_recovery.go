// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"math/rand/v2"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	outageWindow = 20 * time.Second
	proofTTL     = 8 * time.Second
	stallHold    = 10 * time.Minute
)

type environment struct {
	mode       string
	generation uint32
}

func parseEnvironment(line string) (environment, bool) {
	var env environment
	value, ok := strings.CutPrefix(line, "ENV ")
	if !ok {
		return env, false
	}
	mode, id, ok := strings.Cut(value, " ")
	if !ok || (mode != "ON" && mode != "OFF" && mode != "SLEEP" && mode != "OFFLINE") {
		return env, false
	}
	n, err := strconv.ParseUint(id, 10, 32)
	if err != nil || strconv.FormatUint(n, 10) != id {
		return env, false
	}
	return environment{mode, uint32(n)}, true
}
func (e environment) paused() bool { return e.mode == "SLEEP" || e.mode == "OFFLINE" }
func (e environment) period() time.Duration {
	if e.mode == "OFF" {
		return 10 * time.Second
	}
	return 2 * time.Second
}

// The session, not a replaceable selector, owns the retry budget. Unmeasured
// discovery cannot contribute a single second of confirmed downtime.
type recoveryClock struct {
	since, healthy, next, holdUntil time.Time
	wait                            time.Duration
	discovery, busy                 bool
}

func (c *recoveryClock) invalidate() {
	c.since, c.healthy = time.Time{}, time.Time{}
}
func exhausted(state string) bool { return state == "DEAD" || state == "STALLED" }
func (c *recoveryClock) due(now time.Time, state string) bool {
	if state == "USABLE" {
		c.since = time.Time{}
		if c.healthy.IsZero() {
			c.healthy = now
		}
		if !c.busy && !now.Before(c.holdUntil) && now.Sub(c.healthy) >= outageWindow {
			c.next, c.holdUntil, c.wait = time.Time{}, time.Time{}, 0
		}
		return false
	}
	c.healthy = time.Time{}
	if !exhausted(state) && state != "UNMEASURED" {
		c.since = time.Time{}
		return false
	}
	if state == "STALLED" {
		c.holdUntil = now.Add(stallHold)
	}
	discovery := state == "UNMEASURED"
	if c.since.IsZero() || c.discovery != discovery {
		c.since, c.discovery = now, discovery
	}
	if c.busy || now.Before(c.next) || now.Sub(c.since) < outageWindow {
		return false
	}
	c.busy = true
	return true
}
func (c *recoveryClock) finish(now time.Time, res reviewResult) {
	c.busy = false
	c.invalidate()
	if res.stall {
		c.holdUntil = now.Add(stallHold)
	}
	if res.attempt {
		c.wait = min(10*time.Minute, max(time.Minute, 2*c.wait))
		c.next = now.Add(c.wait)
	} else if !res.canceled {
		// Avoid repeatedly spending two TLS rounds on an ambiguous path.
		c.next = now.Add(time.Minute)
	}
}

type poolHealth interface {
	MainPoolState() (string, uint64, []string)
	MainPoolUnmeasured() []string
	RecoverMainPoolMember(uint64, string, time.Duration) bool
	RecordMainPoolFailures(uint64, []string) bool
	RecordMainPoolStalls(uint64, []string) bool
	UndoMainPoolFailures(time.Time)
	AcquireMainPoolProbe(context.Context) (func(), bool)
}
type review struct {
	health     poolHealth
	paths      map[string]*url.URL
	generation uint64
	iface      string
	since      time.Time
	discovery  bool
	network    func() string
	online     func(context.Context, string) bool
	pair       func(context.Context, [2]*url.URL) probeVerdict
	test       func(context.Context, *url.URL) (time.Duration, probeVerdict)
	stage      func(context.Context) *poolRuntime
}
type reviewResult struct {
	attempt, discovery, stall, canceled bool
	confirmed                           time.Time
	candidate                           *poolRuntime
}

func (a *review) valid(ctx context.Context) bool {
	if ctx.Err() != nil || a.iface == "" || a.network() != a.iface {
		return false
	}
	state, gen, _ := a.health.MainPoolState()
	return gen == a.generation && (exhausted(state) || (a.discovery && state == "UNMEASURED"))
}
func (a *review) physical(ctx context.Context) bool {
	if !a.valid(ctx) {
		return false
	}
	ok := a.online(ctx, a.iface)
	if !ok && ctx.Err() == nil && a.valid(ctx) {
		a.health.UndoMainPoolFailures(a.since.Add(-45 * time.Second))
	}
	return ok && a.valid(ctx)
}
func (a *review) bothFailed(ctx context.Context, tags []string) bool {
	if len(tags) == 0 || !a.valid(ctx) {
		return false
	}
	// Never route either TLS request via the policy/AI selector.
	paths := [2]*url.URL{a.paths[tags[0]], a.paths[tags[min(1, len(tags)-1)]]}
	if paths[0] == nil || paths[1] == nil {
		return false
	}
	return a.pair(ctx, paths) == probeDead && a.valid(ctx)
}

type memberResult struct {
	tag     string
	verdict probeVerdict
	latency time.Duration
}

// At most four workers even for a very large bench. The selector shares the
// same slots with its ordinary checks. Never enqueue all members as goroutines.
func (a *review) sweep(parent context.Context, tags []string) ([]string, bool) {
	if len(tags) == 0 {
		return nil, false
	}
	ctx, stop := context.WithCancel(parent)
	defer stop()
	work := make(chan string, len(tags))
	for _, tag := range tags {
		work <- tag
	}
	close(work)
	results := make(chan memberResult, 4)
	var workers sync.WaitGroup
	for range min(4, len(tags)) {
		workers.Go(func() {
			for tag := range work {
				if !a.valid(ctx) || a.paths[tag] == nil {
					return
				}
				release, ok := a.health.AcquireMainPoolProbe(ctx)
				if !ok {
					return
				}
				latency, verdict := a.test(ctx, a.paths[tag])
				release()
				select {
				case results <- memberResult{tag, verdict, latency}:
				case <-ctx.Done():
					return
				}
			}
		})
	}
	go func() { workers.Wait(); close(results) }()
	var stalls []string
	failures := 0
	for r := range results {
		if !a.valid(ctx) {
			stop()
			continue
		}
		switch r.verdict {
		case probeHealthy:
			a.health.RecoverMainPoolMember(a.generation, r.tag, r.latency)
			stop()
		case probeStalled:
			stalls = append(stalls, r.tag)
			failures++
		case probeDead:
			failures++
		}
	}
	return stalls, failures == len(tags) && a.valid(ctx)
}

func (a *review) ConfirmPoolExhausted(ctx context.Context) (result reviewResult) {
	result.discovery = a.discovery
	defer func() { result.canceled = ctx.Err() != nil }()
	if !a.physical(ctx) {
		return
	}
	initial, _, all := a.health.MainPoolState()
	result.stall = initial == "STALLED"
	tags := slices.Clone(all)
	if a.discovery {
		tags = a.health.MainPoolUnmeasured()
	}
	rand.Shuffle(len(tags), func(i, j int) { tags[i], tags[j] = tags[j], tags[i] })
	if !a.discovery && !a.bothFailed(ctx, tags) {
		return
	}
	stalls, failedAll := a.sweep(ctx, tags)
	if !failedAll {
		return
	}
	if !a.discovery && !a.bothFailed(ctx, tags) {
		return
	}
	if !a.physical(ctx) {
		return
	}
	result.confirmed = time.Now()
	if !a.health.RecordMainPoolFailures(a.generation, tags) {
		return
	}
	if len(stalls) > 0 {
		result.stall = true
		if !a.health.RecordMainPoolStalls(a.generation, stalls) {
			return
		}
	}
	if a.discovery || !a.valid(ctx) {
		return
	}
	result.attempt = true
	deadline, cancel := context.WithDeadline(ctx, result.confirmed.Add(proofTTL))
	defer cancel()
	result.candidate = a.stage(deadline)
	return
}

func (r reviewResult) current(now time.Time) bool {
	age := now.Sub(r.confirmed)
	return r.attempt && !r.canceled && age >= 0 && age < proofTTL
}
