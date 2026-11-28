// prefs.go: Overcraft's own settings, one JSON file (the Mac app keeps them in UserDefaults).
package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
)

var prefsMu sync.Mutex

func prefsLoad() M {
	b, err := os.ReadFile(Paths.Prefs)
	var m M
	if err != nil || json.Unmarshal(b, &m) != nil || m == nil {
		m = M{}
	}
	return m
}

func prefGet(k string) any {
	prefsMu.Lock()
	defer prefsMu.Unlock()
	return prefsLoad()[k]
}

func prefSet(k string, v any) {
	prefsMu.Lock()
	defer prefsMu.Unlock()
	m := prefsLoad()
	if v == nil {
		delete(m, k)
	} else {
		m[k] = v
	}
	os.MkdirAll(filepath.Dir(Paths.Prefs), 0o755)
	b, _ := json.MarshalIndent(m, "", "  ")
	os.WriteFile(Paths.Prefs, b, 0o644)
}

func prefBool(k string, d bool) bool { return boolOr(prefGet(k), d) }

func prefString(k, d string) string {
	if s := str(prefGet(k)); s != "" {
		return s
	}
	return d
}

func prefReset() {
	prefsMu.Lock()
	defer prefsMu.Unlock()
	os.Remove(Paths.Prefs)
}
