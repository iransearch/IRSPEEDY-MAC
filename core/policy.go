// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"bytes"
	"encoding/json"
	"io"
	"net"
	"net/netip"
	"path"
	"regexp"
	"strings"
	"unicode"
)

type sessionRequest struct {
	Links  []string         `json:"links"`
	Policy connectionPolicy `json:"policy"`
}

type connectionPolicy struct {
	session bool     // real connection, never selectable by external JSON
	PerApp  bool     `json:"perApp"`
	Apps    []string `json:"apps"`
	Direct  []string `json:"direct"`
	VPN     []string `json:"vpn"`
	Smart   bool     `json:"smart"`
	AI      []string `json:"ai"`
	Gaming  bool     `json:"gaming"`
	Shield  []string `json:"shield"`
	Share   *sharing `json:"share"`
	Hotspot string   `json:"hotspot"`
}

type sharing struct {
	Address  string `json:"address"`
	Port     int    `json:"port"`
	User     string `json:"user"`
	Password string `json:"password"`
}

// Only the app's small policy language is accepted, never user-supplied JSON
// configs, filesystem paths to rule files, outbound tags or commands.
func readRequest(line []byte, tun bool) (sessionRequest, error) {
	var r sessionRequest
	data := bytes.TrimSpace(line)
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	var dst any = &r
	if len(data) > 0 && data[0] == '[' && !tun {
		// One-shot link probes run without the user's policy.
		dst = &r.Links
	} else {
		r.Policy.session = true
	}
	if decoder.Decode(dst) != nil || decoder.Decode(new(any)) != io.EOF ||
		len(r.Links) < 1 || len(r.Links) > 512 || len(r.Policy.AI) > 256 ||
		len(r.Policy.Apps) > 128 || len(r.Policy.VPN) > 256 || len(r.Policy.Direct) > 256 ||
		len(r.Policy.Shield) > 8 || len(r.Policy.Apps) > 0 && r.Policy.Gaming ||
		r.Policy.PerApp && (!tun || len(r.Policy.Apps) == 0) ||
		!tun && (len(r.Policy.Apps) > 0 || r.Policy.Gaming || r.Policy.Hotspot != "") {
		return sessionRequest{}, failed
	}
	for _, list := range [][]string{r.Links, r.Policy.AI} {
		for _, link := range list {
			if len(link) == 0 || len(link) > 262144 || strings.ContainsAny(link, "\r\n\x00") {
				return sessionRequest{}, failed
			}
		}
	}
	return r, nil
}

// Preserve the interface and prefix alongside the exact selected address.
// Rechecking this lease prevents a reconnect from silently moving a shared
// listener or the hotspot claim onto a different network.
type lanLease struct {
	name   string
	index  int
	addr   netip.Addr
	subnet netip.Prefix
}

var (
	bridgePattern = regexp.MustCompile(`^bridge1[0-9]{2}$`)
	lanPattern    = regexp.MustCompile(`^(en|bridge)[0-9]+$`)
	sharePassword = regexp.MustCompile(`^[a-zA-Z0-9_-]{16,96}$`)
)

func lookupLAN(raw string, hotspot bool) (lanLease, error) {
	ip, err := netip.ParseAddr(raw)
	if err != nil || !ip.Is4() || !ip.IsPrivate() {
		return lanLease{}, failed
	}
	devices, err := net.Interfaces()
	if err != nil {
		return lanLease{}, failed
	}
	for _, nic := range devices {
		if nic.Flags&net.FlagUp == 0 || nic.Flags&net.FlagLoopback != 0 ||
			!lanPattern.MatchString(nic.Name) || hotspot && !bridgePattern.MatchString(nic.Name) {
			continue
		}
		addrs, err := nic.Addrs()
		if err != nil {
			continue
		}
		for _, address := range addrs {
			prefix, err := netip.ParsePrefix(address.String())
			if err == nil && prefix.Addr() == ip && prefix.Bits() >= 8 && prefix.Bits() <= 30 {
				return lanLease{nic.Name, nic.Index, ip, prefix.Masked()}, nil
			}
		}
	}
	return lanLease{}, failed
}

func (l lanLease) live(hotspot bool) bool {
	if !l.addr.IsValid() {
		return true
	}
	current, err := lookupLAN(l.addr.String(), hotspot)
	return err == nil && current == l
}

func (l lanLease) client(source netip.Addr) bool {
	return l.subnet.Contains(source) && source != l.addr && source.IsPrivate()
}

// A domain is an exact label or one of its subdomains. A rule is never
// interpreted as a regex, wildcard, URL, command, port or path.
var hostLabel = regexp.MustCompile(`^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$`)

func destinationRules(entries []string, outbound string) ([]object, error) {
	var domains, networks []string
	for _, entry := range entries {
		if entry == "" || len(entry) > 253 {
			return nil, failed
		}
		if ip, err := netip.ParseAddr(entry); err == nil && ip.Zone() == "" {
			networks = append(networks, netip.PrefixFrom(ip, ip.BitLen()).String())
		} else if netw, err := netip.ParsePrefix(entry); err == nil && netw.Bits() > 0 {
			networks = append(networks, netw.Masked().String())
		} else {
			domain := strings.ToLower(strings.TrimSuffix(entry, "."))
			labels := strings.Split(domain, ".")
			if len(labels) < 2 || strings.Trim(labels[len(labels)-1], "0123456789") == "" {
				return nil, failed
			}
			for _, label := range labels {
				if !hostLabel.MatchString(label) {
					return nil, failed
				}
			}
			domains = append(domains, domain)
		}
	}
	var rules []object
	if len(domains) > 0 {
		rules = append(rules, object{"domain_suffix": domains, "action": "route", "outbound": outbound})
	}
	if len(networks) > 0 {
		rules = append(rules, object{"ip_cidr": networks, "action": "route", "outbound": outbound})
	}
	return rules, nil
}

func appPatterns(paths []string) ([]string, error) {
	// Shared macOS networking helpers do not necessarily identify the
	// originating app. Keep them inside the tunnel, as for unknown owners.
	patterns := []string{`(?i)/(com\.apple\.WebKit\.[^/]+\.xpc/|mDNSResponder$|nsurlsessiond$|AppTranslocation/)`}
	for _, app := range paths {
		if !path.IsAbs(app) || path.Clean(app) != app || len(app) > 1024 ||
			app == "/" || strings.HasPrefix(app, "/etc/") || strings.HasPrefix(app, "/private/etc/") ||
			strings.HasPrefix(app, "/dev/") ||
			strings.IndexFunc(app, unicode.IsControl) >= 0 {
			return nil, failed
		}
		// A selected .app includes nested helper .apps and frameworks. Anchor
		// both sides so selecting A.app doesn't match A.app.backup or AA.app.
		// APFS firmlinks can expose a user-installed bundle under either the
		// merged root or the Data volume. Translocated paths stay protected
		// above, as a randomized path is not a reliable app identity.
		logical := strings.TrimPrefix(app, "/System/Volumes/Data/")
		if logical != app {
			logical = "/" + logical
		}
		// The unprivileged picker resolves files and verifies executable
		// permissions. Treat these paths as literals only. Never open them
		// from the privileged service, even to determine the file type.
		end := "$"
		if strings.HasSuffix(strings.ToLower(app), ".app") {
			end = "/"
		}
		patterns = append(patterns, `(?i)^(/System/Volumes/Data)?`+regexp.QuoteMeta(logical)+end)
		if strings.HasSuffix(strings.ToLower(app), "/safari.app") {
			patterns = append(patterns, `(?i)^/System/(Volumes/Preboot/)?Cryptexes/App/System/Applications/Safari\.app/`)
		}
	}
	return patterns, nil
}

type activePolicy struct {
	hotspot lanLease
	shield  shieldRules
}

func (p connectionPolicy) compile(cfg object, tun, haveAI, ipv4Only bool) (activePolicy, error) {
	var state activePolicy
	shield, err := compileShield(p.Shield)
	if err != nil {
		return state, err
	}
	state.shield = shield
	vpn, err := destinationRules(p.VPN, "pool")
	if err != nil {
		return state, err
	}
	direct, err := destinationRules(p.Direct, "direct")
	if err != nil {
		return state, err
	}
	route, dns := cfg["route"].(object), cfg["dns"].(object)
	// An authenticated, separate probe is the only inbound exempt from
	// policy. In particular gstatic is an AI suffix on Windows.
	rules := []object{{"inbound": "probe", "action": "route", "outbound": "pool"}}
	if tun {
		rules = append(rules, object{"inbound": "device", "port": 53, "action": "hijack-dns"})
		if len(p.Apps) > 0 && ipv4Only {
			rules = append(rules, object{"inbound": "device", "ip_version": 6, "action": "reject", "no_drop": true})
			dns["strategy"] = "ipv4_only"
		}
	}
	if p.session {
		route["find_process"] = true
		appendLANRules(&rules)
	}
	if tun && (p.Smart || len(vpn)+len(direct)+len(p.Shield) > 0) {
		dns["reverse_mapping"] = true
		rules = append(rules, object{"inbound": "device", "action": "sniff", "sniffer": []string{"tls", "http", "quic"}, "timeout": "300ms"})
	}
	if len(shield.route) > 0 {
		rules = append(rules, shield.route...)
		dns["rules"] = shield.dns
	}
	if p.session {
		rules = append(rules, object{"inbound": "lan", "action": "route", "outbound": "pool"})
	}
	if p.Hotspot != "" {
		state.hotspot, err = lookupLAN(p.Hotspot, true)
		if err != nil {
			return state, err
		}
		rules = append(rules, hotspotRule(state.hotspot))
	}
	var bypass object
	if len(p.Apps) > 0 {
		patterns, err := appPatterns(p.Apps)
		if err != nil {
			return state, err
		}
		route["find_process"] = true
		// Require a known owner. Inverting just the selected set could
		// disclose traffic when Darwin returns an empty connection owner.
		bypass = object{"type": "logical", "mode": "and", "rules": []object{
			{"inbound": "device", "process_path_regex": `^/`},
			{"process_path_regex": patterns, "invert": true},
		}, "action": "route", "outbound": "direct"}
		// Dedicated per-app mode takes precedence over destination rules.
		// Normal split mode still honors global secure destination rules.
		if p.PerApp {
			rules = append(rules, bypass)
		}
	}
	rules = append(rules, vpn...)
	if p.Smart {
		ai := object{"domain_suffix": smartDomains, "action": "reject"}
		if haveAI {
			ai["action"] = "route"
			ai["outbound"] = "ai-pool"
		}
		rules = append(rules, ai)
	}
	if len(p.Apps) > 0 || len(direct) > 0 || p.Gaming {
		cfg["outbounds"] = append(cfg["outbounds"].([]object), object{"type": "direct", "tag": "direct", "domain_resolver": "dns-direct"})
	}
	if len(p.Apps) > 0 {
		if !p.PerApp {
			rules = append(rules, bypass)
		}
		rules = append(rules, object{"inbound": "device", "action": "route", "outbound": "pool"})
	}
	rules = append(rules, direct...)
	if p.Gaming {
		rules = append(rules, object{"inbound": "device", "action": "route", "outbound": "direct"})
	}
	route["rules"] = rules
	return state, nil
}

func hotspotRule(l lanLease) object {
	return object{"type": "logical", "mode": "and", "rules": []object{
		{"inbound": "device", "source_ip_cidr": l.subnet.String()},
		{"source_ip_cidr": l.addr.String() + "/32", "invert": true},
	}, "action": "route", "outbound": "pool"}
}

func appendLANRules(rules *[]object) {
	// Listener checks the exact subnet before accepting the connection.
	// Defense in depth for traffic injected into the router. Require an
	// authenticated TCP stream per destination, not a datagram association
	// whose destination could change after the first packet. Resolve names
	// before checking local ranges to catch DNS aliases.
	*rules = append(*rules,
		object{"inbound": "lan", "network": "udp", "action": "reject"},
		object{"type": "logical", "mode": "and", "rules": []object{
			{"inbound": "lan"}, {"auth_user": "irspeedy", "invert": true},
		}, "action": "reject"},
		object{"type": "logical", "mode": "and", "rules": []object{
			{"inbound": "lan"}, {"source_ip_cidr": []string{"10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"}, "invert": true},
		}, "action": "reject"},
		object{"inbound": "lan", "domain_suffix": []string{"localhost", "local", "home.arpa", "internal"}, "action": "reject"},
		object{"inbound": "lan", "action": "resolve", "timeout": "4s"},
		object{"inbound": "lan", "ip_is_private": true, "action": "reject"},
		object{"inbound": "lan", "ip_cidr": []string{"0.0.0.0/8", "100.64.0.0/10", "224.0.0.0/3", "::/128", "ff00::/8"}, "action": "reject"},
	)
}
