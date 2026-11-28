// ui.go: Overcraft's windows (Setup, palette, help) as pages served on 127.0.0.1 only. Every call
// that changes something carries the session's token in a header, which another site's page
// can't send, and the Host must be this computer.
package main

import (
	"encoding/json"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

var uiToken string

func tokenPath() string { return filepath.Join(Paths.Overcraft, "ui.token") }

func pageURL(page string) string {
	return fmt.Sprintf("http://127.0.0.1:%d/%s#t=%s", PortUI, page, uiToken)
}

func openSetup(page string) {
	if page != "" {
		prefSet("setupPage", page)
	}
	openWindow(pageURL("setup.html"), "Overcraft", 1040, 740, false)
}

var paletteMu sync.Mutex
var paletteSeen time.Time // the palette page asks for the state every second while open

func paletteVisible() bool {
	paletteMu.Lock()
	defer paletteMu.Unlock()
	return time.Since(paletteSeen) < 3*time.Second
}

func openPalette() {
	prefSet("paletteOpen", true)
	if paletteVisible() {
		prefSet("paletteFocus", float64(time.Now().UnixMilli()))
		return
	}
	openWindow(pageURL("palette.html"), "Overcraft · Palette", 600, 360, true)
}

func togglePalette() {
	if paletteVisible() {
		prefSet("paletteOpen", false) // the page closes itself
		return
	}
	openPalette()
}

func openHelp() { openWindow(pageURL("help.html"), "Overcraft · Aide", 900, 800, false) }

func uiHandler() http.Handler {
	web, _ := fs.Sub(resFS, "res/web")
	files := http.FileServer(http.FS(web))
	glyphs, _ := fs.Sub(resFS, "res/Glyphs")
	glyphServer := http.StripPrefix("/glyphs/", http.FileServer(http.FS(glyphs)))
	mux := http.NewServeMux()
	mux.Handle("/glyphs/", glyphServer)
	mux.HandleFunc("/readme.md", func(w http.ResponseWriter, r *http.Request) {
		b, _ := resFS.ReadFile("res/README.md")
		w.Header().Set("Content-Type", "text/markdown; charset=utf-8")
		w.Write(b)
	})
	mux.HandleFunc("/api/state", api(func(r *http.Request) (any, error) {
		if strings.Contains(r.URL.RawQuery, "palette") {
			paletteMu.Lock()
			paletteSeen = time.Now()
			paletteMu.Unlock()
		}
		return state(), nil
	}))
	mux.HandleFunc("/api/do", api(func(r *http.Request) (any, error) {
		if r.Method != "POST" {
			return nil, oc("POST attendu")
		}
		b, _ := io.ReadAll(io.LimitReader(r.Body, 1<<20))
		var req M
		if json.Unmarshal(b, &req) != nil {
			return nil, oc("requête illisible")
		}
		return nil, do(req)
	}))
	mux.Handle("/", files)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		host := r.Host
		if host != fmt.Sprintf("127.0.0.1:%d", PortUI) && host != fmt.Sprintf("localhost:%d", PortUI) {
			http.Error(w, "forbidden", http.StatusForbidden)
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Frame-Options", "DENY")
		mux.ServeHTTP(w, r)
	})
}

func api(f func(r *http.Request) (any, error)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("X-Overcraft") != uiToken || uiToken == "" {
			http.Error(w, "forbidden", http.StatusForbidden)
			return
		}
		v, err := f(r)
		w.Header().Set("Content-Type", "application/json")
		if err != nil {
			json.NewEncoder(w).Encode(M{"ok": false, "error": err.Error()})
			return
		}
		json.NewEncoder(w).Encode(M{"ok": true, "result": v})
	}
}

func state() M {
	engine.mu.Lock()
	h, msg, ok, working := engine.Hosts, engine.LastMessage, engine.LastOK, engine.Working
	engine.mu.Unlock()
	acts := M{}
	hidden := M{}
	for _, app := range []string{"VectorCraft", "FigCraft", "DesignCraft", "PhotoCraft"} {
		var list []M
		for _, a := range actionsFor(app) {
			list = append(list, M{"id": a.ID, "name": a.Name})
		}
		acts[app] = list
		hidden[app] = sortedKeys(hiddenFor(app))
	}
	auto := M{}
	for _, p := range portEnv {
		auto[p.pref] = prefBool(p.pref, true)
	}
	o := panelOptions()
	return M{
		"hosts": h, "message": msg, "ok": ok, "working": working, "version": Version, "os": osName,
		"target": target(), "source": lastSource(), "actions": acts, "hidden": hidden,
		"visible": visibleActions(lastSource()), "auto": auto, "launchAtLogin": launchAtLogin(),
		"options": M{"relative": boolOr(o["relative"], true), "folder": or(str(o["folder"]), "./Overcraft"),
			"scale": exportScale(), "center": boolOr(o["center"], true)},
		"paletteOpen": prefBool("paletteOpen", false), "paletteFocus": prefGet("paletteFocus"),
		"setupPage": prefString("setupPage", "setup"), "folder": Paths.Overcraft,
		"ports": M{"VectorCraft": PortVectorCraft, "EffectCraft": PortEffectCraft, "FigCraft": PortFigCraft,
			"DesignCraft": PortDesignCraft, "PhotoCraft": PortPhotoCraft, "Blender": PortBlender},
	}
}

func later(f func() (string, error), what string) {
	go func() {
		msg, err := f()
		if err != nil {
			engine.report(false, what+err.Error(), nil)
		} else if msg != "" {
			engine.report(true, msg, nil)
		}
		engine.refreshHosts()
	}()
}

func doInstall(what string, install bool) {
	type pair struct {
		in  func() (string, error)
		out func()
	}
	m := map[string]pair{
		"vectorcraft": {installVCLibrary, uninstallVCLibrary},
		"vcplugin":    {installVCPlugin, func() { uninstallVCPlugin() }},
		"effectcraft": {installECPanel, uninstallECPanel},
		"figcraft":    {installFigCraft, uninstallFigCraft},
		"designcraft": {installDesignCraft, uninstallDesignCraft},
		"photocraft":  {installPhotoCraft, uninstallPhotoCraft},
		"blender":     {installBlender, uninstallBlender},
	}
	p, ok := m[what]
	if !ok {
		return
	}
	if install {
		later(p.in, "")
	} else {
		later(func() (string, error) { p.out(); return "Retiré.", nil }, "")
	}
}

func do(req M) error {
	switch str(req["op"]) {
	case "action":
		engine.run(str(req["id"]))
	case "install":
		doInstall(str(req["what"]), true)
	case "uninstall":
		doInstall(str(req["what"]), false)
	case "open":
		app := str(req["app"])
		later(func() (string, error) {
			if app == "Blender" {
				return "", openBlenderApp()
			}
			port, ok := appPorts[app]
			if !ok {
				return "", oc("App inconnue.")
			}
			return "", openApp(app, port, "")
		}, app+" : ")
	case "target":
		prefSet("target", str(req["value"]))
	case "source":
		prefSet("lastSource", str(req["value"]))
	case "auto":
		prefSet(str(req["key"]), boolOr(req["value"], true))
		go applyControlPortEnvironment()
	case "launchAtLogin":
		if err := setLaunchAtLogin(boolOr(req["value"], false)); err != nil {
			return err
		}
	case "options":
		savePanelOptions(mp(req["value"]))
	case "visibility":
		hidden := map[string][]string{}
		for app, ids := range mp(req["hidden"]) {
			for _, id := range arr(ids) {
				hidden[app] = append(hidden[app], str(id))
			}
			if hidden[app] == nil {
				hidden[app] = []string{}
			}
		}
		go engine.saveVisibility(hidden)
	case "palette":
		if boolOr(req["value"], true) {
			openPalette()
		} else {
			prefSet("paletteOpen", false)
		}
	case "setup":
		openSetup(str(req["page"]))
	case "page":
		prefSet("setupPage", str(req["page"]))
	case "help":
		openHelp()
	case "reveal":
		os.MkdirAll(Paths.Overcraft, 0o755)
		revealPath(Paths.Overcraft)
	case "reset":
		prefReset()
		engine.report(true, "Réglages réinitialisés.", nil)
	case "refresh":
		go engine.refreshHosts()
	case "url":
		handleURL(str(req["url"]))
	case "quit":
		go func() {
			heartbeat(false)
			time.Sleep(200 * time.Millisecond)
			os.Exit(0)
		}()
	default:
		return oc("opération inconnue")
	}
	return nil
}
