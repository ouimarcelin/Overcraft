// engine.go: watches the apps' Overcraft extensions (panel buttons, plug-in, add-on) and runs
// the actions. Same behaviour as the Mac app's Engine.swift.
package main

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

type HostState struct {
	VCRunning, VCPort, VCPlugin, VCLibrary bool
	ECRunning, ECPort, ECPanel             bool
	FCRunning, FCPort, FCPlugin            bool
	DCRunning, DCPort, DCLibrary           bool
	PCRunning, PCPort, PCActions           bool
	BLRunning, BLPort, BLInstalled         bool
}

type Engine struct {
	mu          sync.Mutex
	work        sync.Mutex // one action at a time
	Hosts       HostState
	LastMessage string
	LastOK      bool
	Working     bool

	pluginStamp     time.Time
	panelRequestSeq string
	lastAlive       time.Time
	lastHostCheck   time.Time
	lastSymbolPoll  time.Time
	lastHostPoll    time.Time
	lastBlenderPoll time.Time
	fcLastPress     *string
	dcItemCount     int
	dcSelection     []any
	busy            bool
}

var engine = &Engine{LastMessage: "Prêt.", LastOK: true, dcItemCount: -1}

const figCraftPlugin = "app.overcraft.figcraft"
const paletteSymbol = "Overcraft · Panneau flottant"

func (e *Engine) start() {
	applyControlPortEnvironment()
	e.pluginStamp = pluginSettingsDate()
	if r := panelRequest(); r != nil {
		e.panelRequestSeq = r.seq
	}
	e.refreshHosts()
	go func() {
		for {
			if app := frontApp(); app != "" {
				for _, a := range []string{"VectorCraft", "FigCraft", "DesignCraft", "PhotoCraft"} {
					if strings.EqualFold(app, a) && lastSource() != a {
						prefSet("lastSource", a)
					}
				}
			}
			time.Sleep(700 * time.Millisecond)
		}
	}()
	go func() {
		for {
			e.work.Lock() // one action at a time, from here or from the windows
			e.tick()
			e.work.Unlock()
			time.Sleep(250 * time.Millisecond)
		}
	}()
}

func lastSource() string { return prefString("lastSource", "VectorCraft") }

func target() string { return prefString("target", "EffectCraft") }

func (e *Engine) report(ok bool, msg string, seq any) {
	reportToPanel(ok, msg, seq)
	e.mu.Lock()
	e.LastOK, e.LastMessage = ok, msg
	e.mu.Unlock()
}

func (e *Engine) setWorking(on bool) {
	e.mu.Lock()
	e.Working = on
	e.mu.Unlock()
}

// MARK: Watching

func (e *Engine) tick() {
	if e.busy {
		return
	}
	h := e.hosts()
	// 1. The VectorCraft plug-in ran: its settings file changed.
	if st := pluginSettingsDate(); !st.IsZero() && !st.Equal(e.pluginStamp) {
		e.pluginStamp = st
		center := boolOr(panelOptions()["center"], true)
		switch pluginCommand() {
		case "panel":
			opened := false
			if h.VCLibrary {
				_, err := vc("window.symbolLibrary", M{"library": "Overcraft"})
				opened = err == nil
			}
			if !opened {
				openPalette()
			}
		case "separate":
			if h.VCPort {
				e.perform("split", "VectorCraft", nil, nil, nil)
			} else {
				e.runFromPlugin(center, true)
			}
		default:
			if h.VCPort {
				e.perform("push", "VectorCraft", nil, nil, nil)
			} else {
				e.runFromPlugin(center, true)
			}
		}
	}
	// 1b. A button of the Overcraft panel in VectorCraft: the symbol library added a symbol.
	if h.VCPort && time.Since(e.lastSymbolPoll) > 300*time.Millisecond {
		e.lastSymbolPoll = time.Now()
		e.pollPanelButtons()
	}
	// 1c. FigCraft's Overcraft panel, DesignCraft's Overcraft library, PhotoCraft's actions.
	if time.Since(e.lastHostPoll) > 300*time.Millisecond {
		e.lastHostPoll = time.Now()
		if h.FCPort {
			e.pollFigCraft()
		}
		if h.DCPort {
			e.pollDesignCraft()
		}
		if h.PCPort {
			e.pollPhotoCraft()
		}
	}
	// 1d. The Blender add-on's buttons.
	if h.BLPort && time.Since(e.lastBlenderPoll) > 400*time.Millisecond {
		e.lastBlenderPoll = time.Now()
		for _, req := range blenderPending() {
			action := str(req["action"])
			if action == "toEffectCraft" {
				e.sendBlender3D(req)
			} else if blenderActions[action] {
				src := lastSource()
				if h.VCPort {
					src = "VectorCraft"
				}
				t := true
				e.perform(action, src, nil, nil, &t)
			}
		}
	}
	// 2. The EffectCraft panel asked for an action (from the design app used last).
	if r := panelRequest(); r != nil && r.seq != e.panelRequestSeq {
		e.panelRequestSeq = r.seq
		action := r.action
		if action == "pull" {
			action = "push"
		}
		if action != "" {
			f := false
			c := r.center
			e.perform(action, lastSource(), &c, r.seq, &f)
		}
	}
	// 3. Tell the panel Overcraft is here, and refresh host state.
	if time.Since(e.lastAlive) > 4*time.Second {
		e.lastAlive = time.Now()
		if h.ECPort {
			heartbeat(true)
			tellPanel("source", lastSource())
		}
	}
	if time.Since(e.lastHostCheck) > 3*time.Second {
		e.refreshHosts()
	}
}

func (e *Engine) hosts() HostState {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.Hosts
}

func (e *Engine) runFromPlugin(center, separate bool) {
	e.busy = true
	e.setWorking(true)
	defer func() { e.busy = false; e.setWorking(false) }()
	var msg string
	var err error
	if isOpen(PortVectorCraft) {
		var p []Piece
		p, err = piecesFromControlForPlugin(separate)
		if err == nil {
			msg, err = paste(p, center)
		}
	} else {
		var p []Piece
		p, err = piecesFromPlugin(separate)
		if err == nil {
			msg, err = paste(p, center)
		}
	}
	if err != nil {
		e.report(false, err.Error(), nil)
		beep()
		return
	}
	e.report(true, msg, nil)
}

// piecesFromControlForPlugin: the plug-in started a transfer while the port is open.
func piecesFromControlForPlugin(separate bool) ([]Piece, error) {
	s := VectorCraftSource{}
	ids, err := requireSelection(s)
	if err != nil {
		return nil, err
	}
	defer s.SetSelection(ids)
	all, _ := s.Bounds(ids)
	b := boardFor(s, all)
	group := centreIn(all, b)
	if !separate || len(ids) == 1 {
		svg, err := s.SVG(ids)
		name := fmt.Sprintf("VectorCraft (%d formes)", len(ids))
		if len(ids) == 1 {
			name = or(s.Name(ids[0]), "VectorCraft")
		}
		return []Piece{{svg, name, Placement{group, group}}}, err
	}
	var out []Piece
	for i, id := range ids {
		svg, err := s.SVG([]any{id})
		if err != nil {
			return nil, err
		}
		r, _ := s.Bounds([]any{id})
		out = append(out, Piece{svg, or(s.Name(id), fmt.Sprintf("Forme %d", i+1)), Placement{centreIn(r, b), group}})
	}
	return out, nil
}

// panelButtons: VectorCraft panel symbol name → action.
func panelButtons() map[string]string {
	m := map[string]string{paletteSymbol: "palette"}
	for _, a := range AllActions {
		m["Overcraft · "+a.Name] = a.ID
	}
	return m
}

func (e *Engine) pollPanelButtons() {
	r, err := vc("symbol.list", nil)
	if err != nil {
		return
	}
	buttons := panelButtons()
	var clicked []string
	for _, s := range maps(mp(r)["symbols"]) {
		if _, ok := buttons[str(s["name"])]; ok {
			clicked = append(clicked, str(s["name"]))
		}
	}
	if len(clicked) == 0 {
		return
	}
	vc("symbol.delete", M{"names": clicked, "expandInstances": false})
	e.perform(buttons[clicked[0]], "VectorCraft", nil, nil, nil)
}

// FigCraft: a press writes "▶ <label> · #<n> <action>" in the panel's État field.
func (e *Engine) pollFigCraft() {
	r, err := execOn(PortFigCraft, "FigCraft", "plugin.ui", M{"id": figCraftPlugin}, 3)
	if err != nil {
		return
	}
	status := str(mp(mp(r)["values"])["status"])
	i := strings.Index(status, " · #")
	if i < 0 {
		return
	}
	tail := status[i+len(" · #"):]
	if e.fcLastPress != nil && *e.fcLastPress == tail {
		return
	}
	first := e.fcLastPress == nil
	e.fcLastPress = &tail
	if first && !strings.HasPrefix(status, "▶") {
		return
	}
	parts := strings.Fields(tail)
	if len(parts) == 0 {
		return
	}
	e.perform(parts[len(parts)-1], "FigCraft", nil, nil, nil)
}

func tellFigCraft(text string) {
	execOn(PortFigCraft, "FigCraft", "plugin.event", M{"id": figCraftPlugin, "control": "status", "value": text}, 5)
}

// DesignCraft: Place in the Library panel puts an object labelled "overcraft:<action>".
func (e *Engine) pollDesignCraft() {
	r, err := execOn(PortDesignCraft, "DesignCraft", "document.inspect", nil, 3)
	if err != nil {
		return
	}
	info := mp(r)
	count := 0
	for _, s := range maps(info["spreads"]) {
		count += len(arr(s["items"]))
	}
	selection := arr(mp(info["selection"])["items"])
	if e.dcItemCount < 0 || count <= e.dcItemCount {
		e.dcItemCount, e.dcSelection = count, selection
		return
	}
	dc := &DesignCraftSource{}
	clicked, removed := "", 0
	for _, a := range AllActions {
		found, _ := dc.call("object.findByLabel", M{"label": "overcraft:" + a.ID})
		ids := arr(found)
		if ids == nil {
			ids = arr(mp(found)["ids"])
		}
		if len(ids) == 0 {
			continue
		}
		dc.call("edit.clear", M{"ids": ids})
		removed += len(ids)
		if clicked == "" {
			clicked = a.ID
		}
	}
	e.dcItemCount = count - removed
	if clicked == "" {
		e.dcSelection = selection
		return
	}
	dc.SetSelection(e.dcSelection)
	e.perform(clicked, "DesignCraft", nil, nil, nil)
}

// PhotoCraft: a button of the Overcraft action set adds a swatch named "overcraft:<action>".
func (e *Engine) pollPhotoCraft() {
	r, err := execOn(PortPhotoCraft, "PhotoCraft", "swatches.list", nil, 3)
	if err != nil {
		return
	}
	var names []any
	first := ""
	for _, g := range maps(mp(r)["groups"]) {
		for _, s := range maps(g["swatches"]) {
			if n := str(s["name"]); strings.HasPrefix(n, "overcraft:") {
				names = append(names, n)
				if first == "" {
					first = n
				}
			}
		}
	}
	if first == "" {
		return
	}
	pc("swatches.delete", M{"swatch": names})
	e.perform(strings.TrimPrefix(first, "overcraft:"), "PhotoCraft", nil, nil, nil)
}

func (e *Engine) sendBlender3D(req M) {
	e.busy = true
	e.setWorking(true)
	defer func() { e.busy = false; e.setWorking(false) }()
	if !isOpen(PortEffectCraft) {
		msg := "EffectCraft n'est pas ouvert avec Overcraft."
		e.report(false, msg, nil)
		blenderStatus(false, msg)
		return
	}
	msg, err := runBlender3D(req)
	if err != nil {
		e.report(false, err.Error(), nil)
		blenderStatus(false, err.Error())
		beep()
		return
	}
	e.report(true, msg, nil)
	blenderStatus(true, msg)
}

// perform runs one action. toBlender nil: follows the palette's target (EffectCraft or Blender).
func (e *Engine) perform(action, source string, center *bool, seq any, toBlender *bool) {
	app := source
	if app == "" {
		app = lastSource()
	}
	toBl := target() == "Blender"
	if toBlender != nil {
		toBl = *toBlender
	}
	blender := blenderActions[action] && toBl
	switch action {
	case "palette":
		togglePalette()
		return
	case "help":
		openHelp()
		e.report(true, "Aide ouverte.", seq)
		return
	case "setup":
		openSetup("")
		e.report(true, "Setup ouvert.", seq)
		if app == "FigCraft" {
			tellFigCraft("Setup ouvert.")
		}
		return
	}
	e.busy = true
	e.setWorking(true)
	defer func() { e.busy = false; e.setWorking(false) }()
	c := boolOr(panelOptions()["center"], true)
	if center != nil {
		c = *center
	}
	var msg string
	var err error
	switch {
	case blender:
		msg, err = sendToBlender(action, app)
	case action == "pushvc" || action == "newdoc":
		msg, err = runToVectorCraft(action, c)
	default:
		msg, err = runAction(action, c, app)
	}
	if err != nil {
		e.report(false, err.Error(), seq)
		if blender && e.hosts().BLPort {
			blenderStatus(false, err.Error())
		}
		if app == "FigCraft" {
			tellFigCraft("⚠ " + err.Error())
		}
		beep()
		return
	}
	e.report(true, msg, seq)
	if blender {
		blenderStatus(true, msg)
	}
	if app == "FigCraft" {
		tellFigCraft("✓ " + msg)
	}
}

// runAction from the palette, the Setup window or an overcraft:// link.
func (e *Engine) run(action string) {
	go func() {
		e.work.Lock()
		defer e.work.Unlock()
		if !e.busy {
			e.perform(action, "", nil, nil, nil)
		}
	}()
}

// pluginCommand: the plug-in command that ran last (setting `last` = "<counter>:<command>",
// kept base64-encoded by VectorCraft in settings.json).
func pluginCommand() string {
	b, err := os.ReadFile(filepath.Join(vcStorage(), "settings.json"))
	var m M
	if err != nil || json.Unmarshal(b, &m) != nil {
		return "push"
	}
	raw := str(m["last"])
	text := raw
	if d, err := base64.StdEncoding.DecodeString(raw); err == nil {
		text = string(d)
	}
	parts := strings.Split(text, ":")
	return or(parts[len(parts)-1], "push")
}

func pluginSettingsDate() time.Time {
	fi, err := os.Stat(filepath.Join(vcStorage(), "settings.json"))
	if err != nil {
		return time.Time{}
	}
	return fi.ModTime()
}

type panelReq struct {
	seq, action string
	center      bool
}

func panelRequest() *panelReq {
	var o M
	if json.Unmarshal([]byte(panelSetting("request")), &o) != nil || o == nil {
		return nil
	}
	return &panelReq{key(o["seq"]), str(o["action"]), boolOr(o["center"], true)}
}

// MARK: Hosts

func (e *Engine) refreshHosts() {
	e.lastHostCheck = time.Now()
	run := runningApps()
	var h HostState
	h.VCRunning, h.ECRunning = run["vectorcraft"], run["effectcraft"]
	h.FCRunning, h.DCRunning, h.PCRunning, h.BLRunning = run["figcraft"], run["designcraft"], run["photocraft"], run["blender"]
	// A port that answers means the app is open, whatever the process list says.
	h.VCPort = isOpen(PortVectorCraft)
	h.ECPort = isOpen(PortEffectCraft)
	h.FCPort = isOpen(PortFigCraft)
	h.DCPort = isOpen(PortDesignCraft)
	h.PCPort = h.PCRunning && isOpen(PortPhotoCraft)
	h.VCRunning = h.VCRunning || h.VCPort
	h.ECRunning = h.ECRunning || h.ECPort
	h.FCRunning = h.FCRunning || h.FCPort
	h.DCRunning = h.DCRunning || h.DCPort
	h.VCPlugin = vcPluginInstalled(h.VCPort)
	h.ECPanel = exists(Paths.ECPanel)
	h.VCLibrary = exists(Paths.VCLibrary)
	h.FCPlugin = exists(Paths.FCPluginFolder)
	if h.FCPort {
		if r, err := execOn(PortFigCraft, "FigCraft", "plugin.list", nil, 5); err == nil {
			h.FCPlugin = false
			for _, p := range maps(mp(r)["plugins"]) {
				if str(p["id"]) == figCraftPlugin {
					h.FCPlugin = true
				}
			}
		}
	}
	h.DCLibrary = exists(Paths.DCLibrary)
	h.PCActions = prefBool("pcActionsInstalled", false)
	if h.PCPort {
		if r, err := pc("actions.list", nil); err == nil {
			h.PCActions = false
			for _, a := range maps(mp(r)["actions"]) {
				if str(a["set"]) == "Overcraft" {
					h.PCActions = true
				}
			}
		}
	}
	h.BLPort = blenderOpen()
	h.BLRunning = h.BLRunning || h.BLPort
	h.BLInstalled = blenderInstalled()
	e.mu.Lock()
	e.Hosts = h
	e.mu.Unlock()
}

func vcPluginInstalled(portOpen bool) bool {
	if portOpen {
		if r, err := vc("plugin.list", nil); err == nil {
			for _, p := range maps(mp(r)["plugins"]) {
				if str(p["id"]) == PluginID {
					return true
				}
			}
			return false
		}
	}
	folder := vcPlugins()
	entries, _ := os.ReadDir(folder)
	for _, en := range entries {
		if strings.HasSuffix(en.Name(), ".wasm") {
			if b, err := os.ReadFile(filepath.Join(folder, en.Name())); err == nil && strings.Contains(string(b), PluginID) {
				return true
			}
		}
	}
	return false
}

// MARK: Installs (each returns the message to show)

func installVCPlugin() (string, error) {
	f := filepath.Join(Paths.Overcraft, "Overcraft.wasm")
	if err := copyEmbedded("res/Overcraft.wasm", f); err != nil {
		return "", err
	}
	if err := openApp("VectorCraft", PortVectorCraft, f); err != nil {
		return "", err
	}
	return "VectorCraft s'ouvre avec le plug-in : confirme son installation dans VectorCraft.", nil
}

func uninstallVCPlugin() error {
	_, err := vc("plugin.remove", M{"id": PluginID})
	return err
}

func installVCLibrary() (string, error) {
	os.MkdirAll(filepath.Dir(Paths.VCLibrary), 0o755)
	os.Remove(Paths.VCLibrary)
	if err := copyEmbedded("res/Overcraft.vectorcraft", Paths.VCLibrary); err != nil {
		return "", err
	}
	if isOpen(PortVectorCraft) {
		vc("symbol.libraries", nil) // rescans the User Defined folder
		if r, err := vc("window.symbolLibrary", M{"library": "Overcraft"}); err == nil {
			if panel := mp(r)["panel"]; panel != nil {
				vc("ui.libraryPanel", M{"panel": panel, "view": "largeThumb", "showFind": false, "persistent": true})
				vc("window.panel.dock", M{"panel": panel, "anchor": "properties", "zone": "tab"})
			}
		}
	}
	return "Panneau VectorCraft installé : Fenêtre › Bibliothèques de symboles › Overcraft.", nil
}

func uninstallVCLibrary() {
	vc("window.symbolLibrary", M{"library": nil})
	os.Remove(Paths.VCLibrary)
}

func installECPanel() (string, error) {
	os.MkdirAll(Paths.ECPanelDir, 0o755)
	os.Remove(Paths.ECPanel)
	if err := copyEmbedded("res/Overcraft.jsx", Paths.ECPanel); err != nil {
		return "", err
	}
	go ec("window.scriptPanel", M{"name": "Overcraft/Overcraft.jsx"})
	return "Panneau installé : EffectCraft › Fenêtre › Overcraft.", nil
}

func uninstallECPanel() { os.RemoveAll(Paths.ECPanelDir) }

func installFigCraft() (string, error) {
	os.MkdirAll(Paths.FCPluginFolder, 0o755)
	if err := copyEmbedded("res/FigCraft", Paths.FCPluginFolder); err != nil {
		return "", err
	}
	if !isOpen(PortFigCraft) {
		return "", oc("Ouvre FigCraft (connecté) puis clique à nouveau sur Installer.")
	}
	fc := FigCraftSource{}
	if _, err := fc.call("plugin.import", M{"path": filepath.Join(Paths.FCPluginFolder, "figcraft-plugin.json")}); err != nil {
		return "", err
	}
	fc.call("plugin.run", M{"id": figCraftPlugin, "command": "panel"})
	return "Plug-in FigCraft installé : Plug-ins › Overcraft.", nil
}

func uninstallFigCraft() {
	FigCraftSource{}.call("plugin.remove", M{"id": figCraftPlugin})
	os.RemoveAll(Paths.FCPluginFolder)
}

func installDesignCraft() (string, error) {
	os.MkdirAll(filepath.Dir(Paths.DCLibrary), 0o755)
	os.Remove(Paths.DCLibrary)
	if err := copyEmbedded("res/Overcraft.dclib", Paths.DCLibrary); err != nil {
		return "", err
	}
	if !isOpen(PortDesignCraft) {
		return "", oc("Ouvre DesignCraft (connecté) puis clique à nouveau sur Installer.")
	}
	dc := &DesignCraftSource{}
	if _, err := dc.call("library.open", M{"path": Paths.DCLibrary}); err != nil {
		return "", err
	}
	dc.call("window.panel.dock", M{"panel": "library", "anchor": "properties", "zone": "tab"})
	dc.call("window.panel.activate", M{"panel": "library"})
	return "Bibliothèque DesignCraft installée : panneau Bibliothèque › Place.", nil
}

func uninstallDesignCraft() { os.Remove(Paths.DCLibrary) }

func installPhotoCraft() (string, error) {
	if !isOpen(PortPhotoCraft) {
		return "", oc("Ouvre PhotoCraft (connecté) puis clique à nouveau sur Installer.")
	}
	if err := buildPhotoCraftActions(hiddenFor("PhotoCraft")); err != nil {
		return "", err
	}
	prefSet("pcActionsInstalled", true)
	return "Actions PhotoCraft installées : Fenêtre › Actions › Overcraft (mode Boutons).", nil
}

func uninstallPhotoCraft() {
	all := map[string]bool{}
	for _, a := range PhotoCraftActions {
		all[a.ID] = true
	}
	buildPhotoCraftActions(all)
	prefSet("pcActionsInstalled", false)
}

// MARK: Button visibility (Hôtes page)

func hiddenFor(app string) map[string]bool {
	out := map[string]bool{}
	for _, id := range arr(prefGet("hidden." + app)) {
		out[str(id)] = true
	}
	return out
}

func visibleActions(app string) []Action {
	h := hiddenFor(app)
	var out []Action
	for _, a := range actionsFor(app) {
		if !h[a.ID] {
			out = append(out, a)
		}
	}
	return out
}

// saveVisibility saves the Hôtes page and rebuilds each app's Overcraft panel with the buttons kept.
func (e *Engine) saveVisibility(hidden map[string][]string) {
	for app, ids := range hidden {
		sort.Strings(ids)
		prefSet("hidden."+app, ids)
	}
	var notes []string
	for _, app := range []string{"FigCraft", "DesignCraft", "PhotoCraft"} {
		if err := applyVisibility(app, hiddenFor(app)); err != nil {
			notes = append(notes, app+" : "+err.Error())
		}
	}
	if len(notes) > 0 {
		e.report(false, strings.Join(notes, " · "), nil)
	} else {
		e.report(true, "Boutons enregistrés.", nil)
	}
}

func applyVisibility(app string, hidden map[string]bool) error {
	switch app {
	case "PhotoCraft":
		if !engine.hosts().PCActions || !isOpen(PortPhotoCraft) {
			return nil
		}
		return buildPhotoCraftActions(hidden)
	case "FigCraft":
		if !isOpen(PortFigCraft) {
			return nil
		}
		_, err := FigCraftSource{}.call("plugin.event", M{"id": figCraftPlugin, "control": "status",
			"value": "config:hide=" + strings.Join(sortedKeys(hidden), ",")})
		return err
	case "DesignCraft":
		if !exists(Paths.DCLibrary) {
			return nil
		}
		os.Remove(Paths.DCLibrary)
		if err := copyEmbedded("res/Overcraft.dclib", Paths.DCLibrary); err != nil {
			return err
		}
		if !isOpen(PortDesignCraft) {
			return nil
		}
		dc := &DesignCraftSource{}
		if _, err := dc.call("library.open", M{"path": Paths.DCLibrary}); err != nil {
			return err
		}
		for i := len(AllActions) - 1; i >= 0; i-- { // library rows are in AllActions order
			if hidden[AllActions[i].ID] {
				if _, err := dc.call("library.remove", M{"index": i}); err != nil {
					return err
				}
			}
		}
	}
	return nil
}

// MARK: Control ports at launch
// The apps read their port from the environment at launch (VECTORCRAFT_CONTROL_PORT, …): with it
// in the user's environment, an app opened from the Start menu, the dock or the desktop has it.

var portEnv = []struct {
	pref, name string
	port       int
}{
	{"autoControlPortVC", "VECTORCRAFT_CONTROL_PORT", PortVectorCraft},
	{"autoControlPort", "EFFECTCRAFT_CONTROL_PORT", PortEffectCraft},
	{"autoControlPortFC", "FIGCRAFT_CONTROL_PORT", PortFigCraft},
	{"autoControlPortDC", "DESIGNCRAFT_CONTROL_PORT", PortDesignCraft},
	{"autoControlPortPC", "PHOTOCRAFT_CONTROL_PORT", PortPhotoCraft},
}

func applyControlPortEnvironment() {
	vars := map[string]string{}
	for _, p := range portEnv {
		if prefBool(p.pref, true) {
			vars[p.name] = fmt.Sprint(p.port)
		} else {
			vars[p.name] = ""
		}
	}
	// PhotoCraft authenticates its control channel: a token file of Overcraft's own (PhotoCraft
	// creates it) and an exchange folder it may write in.
	os.MkdirAll(Paths.PCExchange, 0o700)
	os.Chmod(Paths.PCFolder, 0o700)
	pcOn := prefBool("autoControlPortPC", true)
	for k, v := range map[string]string{"PHOTOCRAFT_CONTROL_TOKEN_FILE": Paths.PCToken,
		"PHOTOCRAFT_AUTOMATION_WRITE_ROOT": Paths.PCExchange, "PHOTOCRAFT_AUTOMATION_READ_ROOT": Paths.PCExchange} {
		if pcOn {
			vars[k] = v
		} else {
			vars[k] = ""
		}
	}
	setUserEnv(vars)
}

// appArgs: the command line that opens an app with its control port.
func appArgs(app string, port int) []string {
	args := []string{"--control", fmt.Sprint(port)}
	if app == "PhotoCraft" {
		args = append(args, "--control-token-file", Paths.PCToken,
			"--automation-write-root", Paths.PCExchange, "--automation-read-root", Paths.PCExchange)
	}
	return args
}

var appPorts = map[string]int{"VectorCraft": PortVectorCraft, "EffectCraft": PortEffectCraft, "FigCraft": PortFigCraft,
	"DesignCraft": PortDesignCraft, "PhotoCraft": PortPhotoCraft}
