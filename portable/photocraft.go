// photocraft.go: PhotoCraft → EffectCraft, modelled on Overlord's Photoshop buttons. Layers travel
// as pixels. PhotoCraft writes files only beneath its automation write root (Overcraft's exchange
// folder), and app.save re-targets the document it saves, so Overcraft always saves a duplicate
// (Image › Duplicate), then closes it: the person's document is never touched.
package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

var PhotoCraftActions = []Action{
	{"setup", "Système"},
	{"combine", "Rastériser la sélection"},
	{"sequence", "Séquence d'images"},
	{"importdoc", "Importer le document PhotoCraft"},
	{"newcomp", "Nouvelle compo depuis le document"},
	{"guides", "Transférer les repères"},
	{"swatches", "Transférer les nuances"},
	{"push", "Transférer les calques vers EffectCraft"},
}

func pc(cmd string, p M) (any, error) { return execOn(PortPhotoCraft, "PhotoCraft", cmd, p, 30) }

func pcMethod(m string, p M) (any, error) { return call(PortPhotoCraft, "PhotoCraft", m, p, 55) }

// saveDuplicate saves a duplicate of the active document as name in the exchange folder.
// keep: layer names left visible (nil: all, as they are).
func saveDuplicate(name string, keep map[string]bool) (string, error) {
	tmp := filepath.Join(Paths.PCExchange, "tmp")
	os.MkdirAll(tmp, 0o755)
	if _, err := pc("image.duplicate", M{"name": "overcraft-tmp"}); err != nil {
		return "", err
	}
	defer pc("file.close", M{"save": "discard"}) // closes the duplicate
	if keep != nil {
		r, _ := pc("layer.list", M{"flat": true})
		for _, l := range maps(mp(r)["layers"]) {
			if !keep[str(l["name"])] && str(l["kind"]) != "Group" {
				pc("layer.hideLayers", M{"layer": l["id"]})
			}
		}
	}
	if _, err := pcMethod("app.save", M{"path": "tmp/" + name, "maximizeCompatibility": true}); err != nil {
		return "", err
	}
	return filepath.Join(tmp, name), nil
}

func pcSelectedLayers() ([]M, error) {
	info, err := pc("document.inspect", nil)
	if err != nil {
		return nil, err
	}
	ids := map[string]bool{}
	for _, id := range arr(mp(info)["selectedLayers"]) {
		ids[key(id)] = true
	}
	r, _ := pc("layer.list", M{"flat": true})
	var out []M
	for _, l := range maps(mp(r)["layers"]) {
		if ids[key(l["id"])] && str(l["kind"]) != "Group" {
			out = append(out, l)
		}
	}
	if len(out) == 0 {
		return nil, oc("Aucun calque sélectionné dans PhotoCraft.")
	}
	return out, nil
}

func pcRect(l M) *Rect {
	b := arr(l["bounds"])
	if len(b) != 4 {
		return nil
	}
	x, ok1 := num(b[0])
	y, ok2 := num(b[1])
	w, ok3 := num(b[2])
	h, ok4 := num(b[3])
	if ok1 && ok2 && ok3 && ok4 {
		return &Rect{x, y, w, h}
	}
	return nil
}

// pcPosition: a canvas-sized footage layer maps onto the comp, or, with center, the
// selection's centre goes to the comp's centre.
func pcPosition(canW, canH, cw, ch float64, group *Rect, center bool) []float64 {
	if !center || group == nil {
		return []float64{canW/2 + (cw-canW)/2, canH/2 + (ch-canH)/2}
	}
	return []float64{cw/2 - (group.X + group.W/2) + canW/2, ch/2 - (group.Y + group.H/2) + canH/2}
}

func runPhotoCraft(action string, center bool) (string, error) {
	r, err := pc("document.inspect", nil)
	if err != nil {
		return "", err
	}
	info := mp(r)
	canW, canH := numOr(info["width"], 1920), numOr(info["height"], 1080)
	title := strings.ReplaceAll(or(str(info["name"]), "PhotoCraft"), "/", "-")
	st := stamp()
	rects := func(ls []M) *Rect {
		var rs []*Rect
		for _, l := range ls {
			rs = append(rs, pcRect(l))
		}
		return union(rs)
	}
	switch action {
	case "push":
		layers, err := pcSelectedLayers()
		if err != nil {
			return "", err
		}
		cw, ch, err := compSize()
		if err != nil {
			return "", err
		}
		psd, err := saveDuplicate(title+" "+st+".psd", nil)
		if err != nil {
			return "", err
		}
		for i := len(layers) - 1; i >= 0; i-- { // bottom first, each import lands above
			id, err := importNewLayer(M{"paths": []any{psd}, "layer": str(layers[i]["name"])})
			if err != nil {
				return "", err
			}
			ec("prop.set", M{"layer": id, "path": "transform/position", "value": pcPosition(canW, canH, cw, ch, rects(layers), center)})
		}
		n := len(layers)
		return fmt.Sprintf("%d calque%s PhotoCraft transféré%s.", n, plural(n, "s"), plural(n, "s")), nil
	case "combine":
		layers, err := pcSelectedLayers()
		if err != nil {
			return "", err
		}
		cw, ch, err := compSize()
		if err != nil {
			return "", err
		}
		keep := map[string]bool{}
		for _, l := range layers {
			keep[str(l["name"])] = true
		}
		png, err := saveDuplicate(title+" "+st+".png", keep)
		if err != nil {
			return "", err
		}
		id, err := importNewLayer(M{"paths": []any{png}})
		if err != nil {
			return "", err
		}
		ec("prop.set", M{"layer": id, "path": "transform/position", "value": pcPosition(canW, canH, cw, ch, rects(layers), center)})
		n := len(layers)
		return fmt.Sprintf("Sélection rastérisée en un calque (%d calque%s PhotoCraft).", n, plural(n, "s")), nil
	case "sequence":
		if _, err := activeComp(); err != nil {
			return "", err
		}
		t, _ := pc("timeline.info", nil)
		tl := mp(mp(t)["timeline"])
		if len(tl) == 0 {
			return "", oc("Ce document PhotoCraft n'a pas de timeline (Fenêtre › Timeline).")
		}
		fps := numOr(tl["fps"], 30)
		frames := int(numOr(tl["frames"], numOr(tl["duration"], 1)*fps))
		if frames > 600 {
			return "", oc("Séquence trop longue (%d images, 600 au plus).", frames)
		}
		start := numOr(tl["current"], 0)
		defer pc("timeline.setFrame", M{"frame": start})
		if frames < 1 {
			frames = 1
		}
		var first string
		for f := 0; f < frames; f++ {
			pc("timeline.setFrame", M{"frame": f})
			p, err := saveDuplicate(fmt.Sprintf("%s %s %04d.png", title, st, f), nil)
			if err != nil {
				return "", err
			}
			if first == "" {
				first = p
			}
		}
		cw, ch, _ := compSize()
		id, err := importNewLayer(M{"paths": []any{first}, "sequence": true, "frameRate": fps})
		if err != nil {
			return "", err
		}
		ec("prop.set", M{"layer": id, "path": "transform/position", "value": pcPosition(canW, canH, cw, ch, nil, false)})
		return fmt.Sprintf("Séquence de %d images importée à %d i/s.", frames, int(fps)), nil
	case "newcomp":
		p := M{"name": title, "width": int(canW), "height": int(canH)}
		if c, err := activeComp(); err == nil && c["frameRate"] != nil {
			p["frameRate"] = c["frameRate"]
		}
		if _, err := ec("comp.new", p); err != nil {
			return "", err
		}
		return fmt.Sprintf("Compo « %s » créée (%d×%d).", title, int(canW), int(canH)), nil
	case "importdoc":
		if _, err := activeComp(); err != nil {
			return "", err
		}
		psd, err := saveDuplicate(title+" "+st+".psd", nil)
		if err != nil {
			return "", err
		}
		if _, err := ec("file.import", M{"paths": []any{psd}, "importAs": "composition", "addToComp": true}); err != nil {
			return "", err
		}
		return "Document « " + title + " » importé dans la compo (calques gardés).", nil
	case "guides":
		return "", oc("PhotoCraft ne permet pas de relire ses repères (son API ne fait que les créer).")
	case "swatches":
		r, _ := pc("swatches.list", nil)
		var colors []Swatch
		for _, g := range maps(mp(r)["groups"]) {
			for _, s := range maps(g["swatches"]) {
				if !strings.HasPrefix(str(s["name"]), "overcraft:") && str(s["hex"]) != "" {
					colors = append(colors, Swatch{str(s["name"]), str(s["hex"])})
				}
			}
		}
		return swatchLayer(colors, "PhotoCraft")
	}
	return "", oc("Action inconnue : %s", action)
}

// buildPhotoCraftActions builds (or rebuilds) the "Overcraft" action set: one action per visible
// button, coloured for the Actions panel's Button Mode.
func buildPhotoCraftActions(hidden map[string]bool) error {
	colors := map[string]string{"push": "violet", "combine": "orange", "sequence": "red", "newcomp": "green",
		"importdoc": "green", "guides": "yellow", "swatches": "yellow", "setup": "gray"}
	r, err := pc("actions.list", nil)
	if err != nil {
		return err
	}
	for _, a := range maps(mp(r)["actions"]) {
		if str(a["set"]) == "Overcraft" {
			pc("actions.delete", M{"action": a["name"]})
		}
	}
	r, _ = pc("actions.list", nil)
	has := false
	for _, s := range arr(mp(r)["sets"]) {
		if str(s) == "Overcraft" {
			has = true
		}
	}
	if !has {
		if _, err := pc("actions.newSet", M{"name": "Overcraft"}); err != nil {
			return err
		}
	}
	for _, a := range PhotoCraftActions {
		if hidden[a.ID] {
			continue
		}
		name := "Overcraft · " + a.Name
		if _, err := pc("actions.record", M{"name": name, "set": "Overcraft"}); err != nil {
			return err
		}
		pc("actions.stop", nil)
		if _, err := pc("actions.insert", M{"action": name, "id": "swatches.add",
			"params": M{"color": "#000000", "name": "overcraft:" + a.ID}}); err != nil {
			return err
		}
		pc("actions.setColor", M{"action": name, "color": colors[a.ID]})
	}
	return nil
}
