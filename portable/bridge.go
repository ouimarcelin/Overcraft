// bridge.go: VectorCraft and EffectCraft sides of a transfer, and the messages to the
// EffectCraft panel (its script settings, section "Overcraft").
package main

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

type Point struct{ X, Y float64 }

// Placement: where a pasted layer goes. Centres are relative to the board.
type Placement struct {
	Center, Group *Point
}

type Piece struct {
	SVG, Name string
	Place     Placement
}

type Rect struct{ X, Y, W, H float64 }

// rectOf reads {x,y,width,height}, {left,top,right,bottom} or [x0,y0,x1,y1].
func rectOf(v any) *Rect {
	if d, ok := v.(map[string]any); ok {
		x, okx := num(d["x"])
		y, oky := num(d["y"])
		w, okw := num(d["width"])
		h, okh := num(d["height"])
		if okx && oky && okw && okh {
			return &Rect{x, y, w, h}
		}
		l, ok1 := num(d["left"])
		t, ok2 := num(d["top"])
		r, ok3 := num(d["right"])
		b, ok4 := num(d["bottom"])
		if ok1 && ok2 && ok3 && ok4 {
			return &Rect{l, t, r - l, b - t}
		}
		return nil
	}
	if a := arr(v); len(a) == 4 {
		x0, ok1 := num(a[0])
		y0, ok2 := num(a[1])
		x1, ok3 := num(a[2])
		y1, ok4 := num(a[3])
		if ok1 && ok2 && ok3 && ok4 {
			return &Rect{x0, y0, x1 - x0, y1 - y0}
		}
	}
	return nil
}

func union(rs []*Rect) *Rect {
	var out *Rect
	for _, r := range rs {
		if r == nil {
			continue
		}
		if out == nil {
			c := *r
			out = &c
			continue
		}
		x0, y0 := math.Min(out.X, r.X), math.Min(out.Y, r.Y)
		x1, y1 := math.Max(out.X+out.W, r.X+r.W), math.Max(out.Y+out.H, r.Y+r.H)
		*out = Rect{x0, y0, x1 - x0, y1 - y0}
	}
	return out
}

func selectionIDs(info M) []any { return arr(info["selection"]) }

// objectName: a VectorCraft object's own name.
func objectName(id any) string {
	r, err := vc("document.node", M{"id": id, "summary": true})
	if err != nil {
		return ""
	}
	n := str(mp(r)["name"])
	if strings.HasPrefix(n, "<") {
		return ""
	}
	return n
}

func tempFile(ext string) string {
	return filepath.Join(os.TempDir(), fmt.Sprintf("overcraft-%d%s", time.Now().UnixNano(), ext))
}

// piecesFromPlugin: the selection the VectorCraft plug-in left in its cache (no control port).
func piecesFromPlugin(separate bool) ([]Piece, error) {
	cache := filepath.Join(vcStorage(), "cache")
	entries, _ := os.ReadDir(cache)
	var newest string
	var when time.Time
	for _, e := range entries {
		if fi, err := e.Info(); err == nil && fi.ModTime().After(when) {
			when, newest = fi.ModTime(), filepath.Join(cache, e.Name())
		}
	}
	b, err := os.ReadFile(newest)
	var doc M
	if newest == "" || err != nil || json.Unmarshal(b, &doc) != nil {
		return nil, oc("Aucune sélection reçue du plug-in VectorCraft.")
	}
	if doc["tooLarge"] == true {
		return nil, oc("Sélection trop lourde : coche « Connecter VectorCraft automatiquement » dans Setup.")
	}
	objects := maps(doc["objects"])
	if len(objects) == 0 {
		return nil, oc("Rien n'est sélectionné dans VectorCraft (ou aucun tracé).")
	}
	ctx := mp(doc["context"])
	var ox, oy float64
	if a := rectOf(ctx["artboard"]); a != nil {
		ox, oy = a.X, a.Y
	}
	centre := func(v any) *Point {
		if r := rectOf(v); r != nil {
			return &Point{r.X + r.W/2 - ox, r.Y + r.H/2 - oy}
		}
		return nil
	}
	group := centre(ctx["bounds"])
	name := func(o M) string {
		n := str(o["name"])
		if strings.HasPrefix(n, "<") {
			return ""
		}
		return n
	}
	if !separate || len(objects) == 1 {
		n := fmt.Sprintf("VectorCraft (%d formes)", len(objects))
		if len(objects) == 1 {
			n = or(name(objects[0]), "VectorCraft")
		}
		return []Piece{{svgFromObjects(objects), n, Placement{group, group}}}, nil
	}
	var out []Piece
	for i, o := range objects {
		out = append(out, Piece{svgFromObjects([]M{o}), or(name(o), fmt.Sprintf("Forme %d", i+1)), Placement{centre(o["bounds"]), group}})
	}
	return out, nil
}

func or(a, b string) string {
	if a != "" {
		return a
	}
	return b
}

// MARK: EffectCraft side

func activeComp() (M, error) {
	st, err := ec("editor.state", nil)
	if err != nil {
		return nil, err
	}
	comp := mp(st)["active_comp"]
	if comp == nil {
		return nil, oc("Aucune composition ouverte dans EffectCraft.")
	}
	r, err := ec("comp.info", M{"comp": comp})
	return mp(r), err
}

func compSize() (float64, float64, error) {
	c, err := activeComp()
	if err != nil {
		return 0, 0, err
	}
	return numOr(c["width"], 1920), numOr(c["height"], 1080), nil
}

// paste: the pieces as shape layers in the active comp, then placed. center: the selection's
// centre goes to the comp's centre (pieces keep their layout); else each keeps its place.
func paste(pieces []Piece, center bool) (string, error) {
	cw, ch, err := compSize()
	if err != nil {
		return "", err
	}
	var skipped []string
	for _, p := range pieces {
		r, err := ec("edit.pasteSvg", M{"svg": p.SVG, "name": p.Name})
		if err != nil {
			return "", err
		}
		layer := mp(r)["layer"]
		if layer == nil {
			return "", oc("EffectCraft n'a pas créé de calque.")
		}
		if _, err := ec("layer.transform", M{"layers": []any{layer}, "op": "center"}); err != nil {
			return "", err
		}
		for _, s := range arr(mp(r)["skipped"]) {
			skipped = append(skipped, fmt.Sprint(s))
		}
		c := p.Place.Center
		if c == nil {
			continue
		}
		var pos []float64
		if !center {
			pos = []float64{c.X, c.Y}
		} else if len(pieces) > 1 && p.Place.Group != nil {
			g := p.Place.Group
			pos = []float64{cw/2 + c.X - g.X, ch/2 + c.Y - g.Y}
		}
		if pos != nil {
			if _, err := ec("prop.set", M{"layer": layer, "path": "transform/position", "value": pos}); err != nil {
				return "", err
			}
		}
	}
	msg := fmt.Sprintf("%d calques ajoutés", len(pieces))
	if len(pieces) == 1 {
		msg = "« " + pieces[0].Name + " » ajouté"
	}
	if center {
		msg += ", centré."
	} else {
		msg += "."
	}
	if len(skipped) > 0 {
		msg += " Ignoré : " + strings.Join(skipped, ", ")
	}
	return msg, nil
}

// MARK: Panel messages

func panelSetting(k string) string {
	b, err := os.ReadFile(Paths.ECScriptSettings)
	var m M
	if err != nil || json.Unmarshal(b, &m) != nil {
		return ""
	}
	return str(mp(m["Overcraft"])[k])
}

// panelOptions: the options shared by the EffectCraft panel and the palette (center, relative,
// folder, scale): the copy changed last wins.
func panelOptions() M {
	var ecOpts M
	json.Unmarshal([]byte(panelSetting("options")), &ecOpts)
	mine := mp(prefGet("options"))
	out := M{}
	first, second := mine, ecOpts
	if numOr(mine["t"], 0) > numOr(ecOpts["t"], 0) {
		first, second = ecOpts, mine
	}
	for k, v := range first {
		out[k] = v
	}
	for k, v := range second {
		out[k] = v
	}
	return out
}

func savePanelOptions(changes M) {
	o := panelOptions()
	for k, v := range changes {
		o[k] = v
	}
	o["t"] = float64(time.Now().UnixMilli()) / 1000
	prefSet("options", o)
	go tellPanel("options", jsonString(o))
}

func exportScale() float64 {
	return math.Min(math.Max(numOr(panelOptions()["scale"], 2), 0.1), 16)
}

func tellPanel(k, v string) {
	ec("script.settings.save", M{"section": "Overcraft", "key": k, "value": v})
}

func reportToPanel(ok bool, msg string, seq any) {
	tellPanel("status", jsonString(M{"ok": ok, "msg": msg, "seq": seq, "t": float64(time.Now().UnixMilli()) / 1000}))
	mark := "✓ "
	if !ok {
		mark = "⚠ "
	}
	setPanelText("status", mark+msg)
}

// panelWindows: the open Overcraft panels (EffectCraft runs their scheduled tasks only while
// it draws frames, so Overcraft writes the panel's texts itself).
func panelWindows() []any {
	r, err := execOn(PortEffectCraft, "EffectCraft", "scriptui.list", nil, 5)
	if err != nil {
		return nil
	}
	var out []any
	for _, w := range maps(r) {
		if strings.HasSuffix(str(w["script"]), "Overcraft.jsx") && w["window"] != nil {
			out = append(out, w["window"])
		}
	}
	return out
}

func setPanelText(widget, text string) {
	for _, w := range panelWindows() {
		ec("scriptui.set", M{"window": w, "widget": widget, "value": text})
	}
}

func heartbeat(connected bool) {
	if connected {
		tellPanel("alive", fmt.Sprint(time.Now().Unix()))
		setPanelText("link", "● Overcraft connecté")
	} else {
		tellPanel("alive", "0")
		setPanelText("link", "○ Overcraft n'est pas lancé")
	}
}

func b64(s string) string { return base64.StdEncoding.EncodeToString([]byte(s)) }

func sortedKeys(m map[string]bool) []string {
	var out []string
	for k := range m {
		out = append(out, k)
	}
	sort.Strings(out)
	return out
}
