// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"ThroneCore/internal/netmon"
	"ThroneCore/internal/xray"
	"crypto/rand"
	"encoding/json"
	"fmt"
	"github.com/sagernet/sing/common/control"
	"maps"
)

// Materialize fresh gates and fresh transport objects on every call, even
// for byte-identical profiles. The parsed subscription remains immutable.
type transportBatch struct {
	in, out, rules, endpoints, nodes []object
	tags                             []string
	stack                            xray.Stack
	unregister                       func()
}

func (b *transportBatch) prepare(ports *reservations, profiles []object, prefix string, check bool) error {
	var in, out, rules, endpoints, nodes []object
	for i, original := range profiles {
		profile := maps.Clone(original)

		tag := fmt.Sprintf("%s%d", prefix, i)
		profile["tag"] = tag
		switch profile["type"] {
		case "wireguard":
			endpoints = append(endpoints, profile)
		case "shadowsocks", "tuic", "anytls", "hysteria2", "ssh":
			nodes = append(nodes, profile)
		case "xray":
			delete(profile, "type")
			protocol, _ := profile["protocol"].(string)
			if protocol != "vmess" && protocol != "vless" && protocol != "trojan" && !(check && protocol == "freedom") {
				return failed
			}
			n, err := ports.allocate()
			if err != nil {
				return err
			}
			user, pass := rand.Text(), rand.Text()
			gate := "gate-" + tag
			in = append(in, object{
				"tag": gate, "listen": loopback, "port": n, "protocol": "socks",
				"settings": object{"auth": "password", "udp": true, "ip": loopback,
					"accounts": []object{{"user": user, "pass": pass}}},
			})
			out = append(out, profile)
			rules = append(rules, object{"type": "field", "inboundTag": []string{gate}, "outboundTag": tag})
			nodes = append(nodes, object{"type": "socks", "tag": tag, "server": loopback,
				"server_port": n, "version": "5", "username": user, "password": pass})
		default:
			return failed
		}

		b.tags = append(b.tags, tag)
	}
	b.in, b.out, b.rules, b.endpoints, b.nodes = in, out, rules, endpoints, nodes
	return nil
}
func (b *transportBatch) start(tun bool) error {
	stack := &b.stack
	in, out, rules := b.in, b.out, b.rules
	if len(out) > 0 {
		sidecar, err := json.Marshal(object{
			"log": object{"loglevel": "none"}, "inbounds": in, "outbounds": out,
			"routing": object{"rules": rules},
		})
		if err != nil {
			return err
		}
		options := xray.StackOptions{NeedXray: true, Config: string(sidecar)}
		if tun {
			options.DNSStrategy = "ForceIP"
			options.Egress = func() (string, uint32) {
				if iface := netmon.DefaultInterface(); iface != nil {
					return iface.Name, 0
				}
				return "", 0
			}
			monitor := netmon.Monitor()
			handle := monitor.RegisterCallback(func(iface *control.Interface, _ int) {
				name := ""
				if iface != nil {
					name = iface.Name
				}
				for _, instance := range stack.Instances() {
					instance.SetEgress(name, 0)
				}
			})
			b.unregister = func() { monitor.UnregisterCallback(handle) }
		}
		if err := stack.Start(options); err != nil {
			return err
		}

	}

	return nil
}
func (b *transportBatch) close() {
	if b.unregister != nil {
		b.unregister()
	}
	b.stack.Close()
}
