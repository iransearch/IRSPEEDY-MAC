// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"encoding/json"
	"strings"

	"ThroneCore/internal/xray"
	xlog "github.com/xtls/xray-core/common/log"
	"golang.org/x/crypto/ssh"
)

// By default Xray writes asynchronous deprecation warnings to stdout
// before its configured logger exists. stdout is a strict IPC channel.
type silentXrayLog struct{}

func (silentXrayLog) Handle(xlog.Message) {}

func init() { xlog.RegisterHandler(silentXrayLog{}) }

// A rejected transport option must not make the entire pool's working links
// unusable. Check each Xray outbound with the exact compiler used at startup.
// This creates no listeners and all failures remain local to the parser.
func parseProfiles(links []string) []object {
	profiles := parseLinks(links)
	usable := profiles[:0]
	for _, node := range profiles {
		switch node["type"] {
		case "xray":
			out := object{"protocol": node["protocol"], "settings": node["settings"], "streamSettings": node["streamSettings"]}
			config, err := json.Marshal(object{"log": object{"loglevel": "none"}, "outbounds": []object{out}})
			if err != nil || xray.CheckXrayConfig(string(config)) != nil {
				continue
			}
		case "ssh":
			keys, ok := node["host_key"].([]string)
			if !ok || len(keys) != 1 {
				continue
			}
			key, _, options, rest, err := ssh.ParseAuthorizedKey([]byte(keys[0]))
			if err != nil || len(options) != 0 || len(rest) != 0 || !strings.HasPrefix(keys[0], key.Type()+" ") {
				continue
			}
		}
		usable = append(usable, node)
	}
	return usable
}
