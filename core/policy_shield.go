// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"bytes"
	"embed"
	"strings"

	"github.com/sagernet/sing-box/common/srs"
	"github.com/sagernet/sing-box/option"
)

// Use only data in the signed executable. No filesystem reads, downloads,
// scripts or caller-supplied rule tags at runtime (including privileged TUN).
//
//go:embed shield/*.srs
var shieldData embed.FS

var shieldFiles = map[string][]string{
	"google-ads":              {"geosite-google@ads"},
	"category-ads-all":        {"geosite-category-ads-all"},
	"category-porn":           {"geosite-category-porn", "geosite-nsfw"},
	"social":                  {"geosite-social"},
	"category-cryptocurrency": {"geosite-category-cryptocurrency"},
	"category-gambling":       {},
	"phishing":                {"geosite-phishing", "geoip-phishing"},
	"malware":                 {"geosite-malware", "geoip-malware"},
}

// Windows b3957697, Services/SingBox/Samples.cs and Services/Xray/SmartIpRouting.cs.
// Match apex and subdomains together. Omit the non-host wildcard placeholder.
var gamblingDomains = []string{
	"hotbetdonya.org", "bitcoin-haz.com", "tnnforu.casa", "iranshartbandi.com",
	"shirbet.info", "shartbaz.com", "pabllobttt.club", "gorgbet.info",
	"takbetaddress.com", "shart303.com", "jetbet.site", "topbetiran.vip",
	"shartbazi.com", "iranbet.games", "baxiran.com", "hivanews.com",
	"vbmgimir.com", "betmajic.com", "btl90.com", "bia.bet",
	"portobbt.club", "locoooooo90.pw", "bersoferesv.pw", "donresebar.xyz",
	"bia2rch.info", "kz102020.club", "cocoosuydusna.online", "aab18btt.info",
	"upoup.xyz", "s21.site", "cndifnigjiyjyyuu.casa", "nscdjunrfuj.fun",
	"shart90.com", "1xbet.com", "fa-1xbet.com", "betforward.com",
	"bet365.com", "berry-bet.net", "bakht.org", "melbet.com",
	"betwinner.com", "pinnacle.com", "williamhill.com", "betway.com",
	"22bet.com", "betfair.com", "parimatch.com",
}

var smartDomains = []string{
	"labs.google", "antigravity.google", "google.com", "googleapis.com",
	"gstatic.com", "google-analytics.com", "googleusercontent.com", "generativelanguage.googleapis.com",
	"ai.google.dev", "bard.google.com", "gemini.google.com", "makersuite.google.com",
	"aistudio.google.com", "ggpht.com", "withgoogle.com", "openai.com",
	"apple.com", "icloud.com", "showip.net", "cdn-apple.com",
	"reddit.com", "flow.google.com", "accounts.google.com", "fonts.googleapis.com",
	"lh3.googleusercontent.com", "www.googletagmanager.com", "auditrecording-pa.googleapis.com", "csp.withgoogle.com",
	"flow.google", "flow-content.google", "aisandbox-pa.googleapis.com", "www.gstatic.com",
	"fonts.gstatic.com", "www.google.com", "ogads-pa.clients6.google.com", "ogs.google.com",
	"mail.google.com", "support.google.com",
}

type shieldRules struct {
	sets       []option.RuleSet
	route, dns []object
}

func (s shieldRules) install(options *option.Options) {
	if len(s.sets) != 0 {
		options.Route.RuleSet = append(options.Route.RuleSet, s.sets...)
	}
}

func compileShield(categories []string) (shieldRules, error) {
	var result shieldRules
	seen := make(map[string]bool)
	var domainTags, allTags []string
	for _, key := range categories {
		files, known := shieldFiles[key]
		if !known || seen[key] {
			return shieldRules{}, failed
		}
		seen[key] = true
		if key == "category-gambling" {
			result.route = append(result.route, object{"domain_suffix": gamblingDomains, "action": "reject"})
			result.dns = append(result.dns, object{"domain_suffix": gamblingDomains, "action": "reject"})
		}
		for _, tag := range files {
			data, err := shieldData.ReadFile("shield/" + tag + ".srs")
			if err != nil {
				return shieldRules{}, failed
			}
			parsed, err := srs.Read(bytes.NewReader(data), false)
			if err != nil || len(parsed.Options.Rules) == 0 {
				return shieldRules{}, failed
			}
			set := option.RuleSet{Type: "inline", InlineOptions: parsed.Options}
			set.Tag = append(set.Tag, tag)
			result.sets = append(result.sets, set)
			allTags = append(allTags, tag)
			if strings.HasPrefix(tag, "geosite-") {
				domainTags = append(domainTags, tag)
			}
		}
	}
	if len(allTags) > 0 {
		result.route = append(result.route, object{"rule_set": allTags, "action": "reject"})
		// Never feed IP-only rules into a DNS query matcher.
		result.dns = append(result.dns, object{"rule_set": domainTags, "action": "reject"})
	}
	return result, nil
}
