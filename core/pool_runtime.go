// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"fmt"
	shuffle "math/rand/v2"
	"net/http"
	"net/url"
	"slices"
	"time"

	"ThroneCore/internal/boxmain"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/protocol/group"
	"github.com/sagernet/sing/service"
)

// The host is never rebuilt. There is no TUN, LAN share, local proxy, AI
// selector, bypass rule, or system configuration lease in a pool generation.
type poolRuntime struct {
	batch    transportBatch
	engine   *boxmain.Box
	cancel   context.CancelFunc
	selector *group.AutoSelector
	paths    map[string]*url.URL
}

func (r *poolRuntime) close() {
	if r.selector != nil {
		r.selector.RetireMainPool()
	}
	if r.engine != nil {
		r.engine.CloseWithTimeout(r.cancel, 2*time.Second, func(...any) {}, false)
	}
	r.batch.close()
}

type poolSession struct {
	active   *poolRuntime
	bridge   *group.MainBridge
	profiles []object
	target   string
	tun      bool
}

func newPoolSession(profiles []object, target string, tun bool) (*poolSession, error) {
	p := &poolSession{profiles: slices.Clone(profiles), target: target, tun: tun}
	r, err := startPool(context.Background(), p.profiles, target, tun, false)
	if err != nil {
		return nil, err
	}
	p.active = r
	return p, nil
}
func (p *poolSession) close() { p.active.close() }
func (p *poolSession) attach(ctx context.Context) {
	out, _ := service.FromContext[adapter.OutboundManager](ctx).Outbound("pool")
	if bridge, ok := out.(*group.MainBridge); ok && bridge.Replace(nil, p.active.selector) {
		p.bridge = bridge
	}
}

// A different random credential picks each exact member inside this private
// mixed inbound. Unauthenticated clients cannot access any member. The normal
// authenticated account goes through the complete selector for validation.
func memberPaths(config object, port int, tags []string) map[string]*url.URL {
	name, pass := rand.Text(), rand.Text()
	addProbe(config, port, name, pass)
	ins := config["inbounds"].([]object)
	probe := ins[len(ins)-1]
	users := probe["users"].([]object)
	route := config["route"].(object)
	rules := make([]object, 0, len(tags)+1)
	path := func(user string) *url.URL {
		return &url.URL{Scheme: "http", Host: fmt.Sprintf("%s:%d", loopback, port), User: url.UserPassword(user, pass)}
	}
	paths := map[string]*url.URL{"pool": path(name)}
	for _, tag := range tags {
		user := rand.Text()
		users = append(users, object{"username": user, "password": pass})
		paths[tag] = path(user)
		rules = append(rules, object{"inbound": "probe", "auth_user": user, "action": "route", "outbound": tag})
	}
	probe["users"] = users
	rules = append(rules, object{"inbound": "probe", "action": "route", "outbound": "pool"})
	prior, _ := route["rules"].([]object)
	route["rules"] = append(rules, prior...)
	return paths
}

func startPool(ctx context.Context, profiles []object, target string, tun, check bool) (*poolRuntime, error) {
	var ports reservations
	defer ports.release()
	port, err := ports.allocate()
	if err != nil {
		return nil, err
	}
	r := &poolRuntime{}
	ready := false
	defer func() {
		if !ready {
			r.close()
		}
	}()
	if err := r.batch.prepare(&ports, profiles, "member-", check); err != nil {
		return nil, err
	}
	pool := autoPool("pool", r.batch.tags, target)
	pool["stall_check"] = !check
	route := object{"final": "pool", "default_domain_resolver": "dns-direct"}
	resolver := object{"type": "local", "tag": "dns-direct"}
	if tun {
		route["auto_detect_interface"] = true
		resolver = object{"type": "udp", "tag": "dns-direct", "server": "9.9.9.9"}
	}
	config := object{"log": object{"disabled": true}, "inbounds": []object{}, "route": route,
		"dns": object{"servers": []object{resolver}}, "outbounds": append([]object{pool}, r.batch.nodes...)}
	if len(r.batch.endpoints) > 0 {
		config["endpoints"] = r.batch.endpoints
	}
	r.paths = memberPaths(config, port, r.batch.tags)
	data, err := json.Marshal(config)
	if err != nil {
		return nil, err
	}
	ports.release()
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}
	if err := r.batch.start(tun); err != nil {
		return nil, err
	}
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}
	r.engine, r.cancel, err = boxmain.Create(data, r.batch.stack.PublishBoxContext)
	if err != nil {
		return nil, err
	}
	out, _ := service.FromContext[adapter.OutboundManager](r.engine.Context()).Outbound("pool")
	r.selector, _ = out.(*group.AutoSelector)
	if ctx.Err() != nil || r.selector == nil || !r.complete() {
		return nil, failed
	}
	ready = true
	return r, nil
}

// Verify the running selector, not just the input JSON. Status includes
// reserves and is materialized only for startup and an actual review.
func (r *poolRuntime) complete() bool {
	members := r.selector.Status().Members
	if len(members) == 0 || len(members) != len(r.paths)-1 {
		return false
	}
	seen := make(map[string]bool, len(members))
	for _, m := range members {
		if m.Tag == "pool" || seen[m.Tag] || r.paths[m.Tag] == nil {
			return false
		}
		seen[m.Tag] = true
	}
	return true
}

func shuffled(profiles []object) []object {
	fresh := slices.Clone(profiles)
	shuffle.Shuffle(len(fresh), func(i, j int) { fresh[i], fresh[j] = fresh[j], fresh[i] })
	return fresh
}

func (r *poolRuntime) validate(ctx context.Context, targets []string) bool {
	client := &http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(r.paths["pool"]), DisableKeepAlives: true}}
	defer client.CloseIdleConnections()
	_, err := measureRoutes(ctx, client, targets, false)
	return err == nil && ctx.Err() == nil
}

func (p *poolSession) stage(ctx context.Context) *poolRuntime {
	if ctx.Err() != nil {
		return nil
	}
	next, err := startPool(ctx, shuffled(p.profiles), p.target, p.tun, false)
	if err != nil {
		return nil
	}
	if !next.validate(ctx, []string{p.target, backupURL}) {
		next.close()
		return nil
	}
	return next
}

// Transactional replacement. Until a candidate has passed its data check
// the previous generation remains live. A failed publication must leave the
// exact previous runtime reachable, otherwise the owner must tear down.
func (p *poolSession) publish(next *poolRuntime, valid func() bool) (retired *poolRuntime, err error) {
	old := p.active
	if !valid() || !p.bridge.Replace(old.selector, next.selector) {
		if p.bridge.Current() != old.selector {
			return next, failed
		}
		return next, nil
	}
	if !valid() || !next.complete() {
		if !p.bridge.Replace(next.selector, old.selector) {
			return next, failed
		}
		return next, nil
	}
	p.active = next
	return old, nil
}
