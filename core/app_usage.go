// SPDX-License-Identifier: GPL-3.0-only
package main

import (
	"encoding/json"
	"path"
	"strings"
	"sync"
	"sync/atomic"
	"unicode"
	"unicode/utf8"
)

const (
	otherLabel    = "__other__"
	sharedLabel   = "__shared__"
	maxUsageNames = 224
)

// Only a display label survives a lookup, never the source path, connection
// destination, account, PID or arguments. Prefer the outer .app over helpers.
func usageName(paths []string) string {
	fallback := ""
	for _, file := range paths {
		if !path.IsAbs(file) || path.Clean(file) != file || len(file) > 4096 || file == "/" {
			continue
		}
		for _, part := range strings.Split(file, "/") {
			if len(part) > 4 && strings.HasSuffix(strings.ToLower(part), ".app") {
				return cleanAppName(part[:len(part)-4])
			}
		}
		if fallback == "" {
			fallback = path.Base(file)
		}
	}
	return cleanAppName(fallback)
}

func cleanAppName(raw string) string {
	var name strings.Builder
	for _, r := range raw {
		if !unicode.IsLetter(r) && !unicode.IsNumber(r) && !unicode.IsMark(r) && !strings.ContainsRune(" ._-+()[]", r) {
			continue
		}
		if name.Len()+utf8.RuneLen(r) > 64 {
			break
		}
		name.WriteRune(r)
	}
	key := strings.TrimSpace(name.String())
	if key == "" || key == sharedLabel || key == otherLabel || key == "." || key == ".." {
		return otherLabel
	}
	return key
}

type usagePair struct{ upload, download atomic.Int64 }

type appUsage struct {
	mu            sync.Mutex
	apps          map[string]*usagePair
	other, shared usagePair
}

func (u *appUsage) forName(name string) *usagePair {
	if name == otherLabel {
		return &u.other
	}
	if name == sharedLabel {
		return &u.shared
	}
	u.mu.Lock()
	defer u.mu.Unlock()
	if counter, ok := u.apps[name]; ok {
		return counter
	}
	if len(u.apps) >= maxUsageNames {
		return &u.other
	}
	if u.apps == nil {
		u.apps = make(map[string]*usagePair)
	}
	count := new(usagePair)
	u.apps[name] = count
	return count
}

func (u *appUsage) frame() string {
	totals := make(map[string][2]int64)
	add := func(key string, value *usagePair) {
		up, down := value.upload.Load(), value.download.Load()
		if up > 0 || down > 0 {
			totals[key] = [2]int64{up, down}
		}
	}
	u.mu.Lock()
	for key, counter := range u.apps {
		add(key, counter)
	}
	u.mu.Unlock()
	add(sharedLabel, &u.shared)
	add(otherLabel, &u.other)
	encoded, _ := json.Marshal(totals)
	return "APPS " + string(encoded)
}
