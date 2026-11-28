// tovectorcraft.go: EffectCraft → VectorCraft, Overlord's push back to the design app. The selected
// shape layers are read in EffectCraft (scripts/walker.js), written as SVG in comp coordinates,
// and placed in VectorCraft as editable paths.
package main

import (
	_ "embed"
	"encoding/json"
	"fmt"
	"strings"
)

//go:embed scripts/walker.js
var walkerJS string

func readECSelection() (M, error) {
	r, err := ec("script.run", M{"code": walkerJS})
	if err != nil {
		return nil, err
	}
	if e := str(mp(r)["error"]); e != "" {
		return nil, OCError{e}
	}
	var o M
	if json.Unmarshal([]byte(str(mp(r)["result"])), &o) != nil {
		return nil, oc("EffectCraft n'a pas renvoyé la sélection.")
	}
	if e := str(o["error"]); e != "" {
		return nil, OCError{e}
	}
	return o, nil
}

// compSVG: an invisible frame the comp's size (to keep the shapes' place), then one path per
// painted shape, bottom first.
func compSVG(o M) (string, int) {
	size := floats(o["comp"])
	if len(size) != 2 {
		size = []float64{1920, 1080}
	}
	shapes := maps(o["shapes"])
	w, h := fmtNum(size[0]), fmtNum(size[1])
	var s strings.Builder
	fmt.Fprintf(&s, `<svg xmlns="http://www.w3.org/2000/svg" width="%s" height="%s" viewBox="0 0 %s %s">`, w, h, w, h)
	fmt.Fprintf(&s, `<rect x="0" y="0" width="%s" height="%s" fill="#000000" fill-opacity="0"/>`, w, h)
	for i := len(shapes) - 1; i >= 0; i-- { // the walker lists the top layer first
		sh := shapes[i]
		a := `d="` + str(sh["d"]) + `"`
		if f := mp(sh["fill"]); len(f) > 0 {
			a += fmt.Sprintf(` fill="%s" fill-opacity="%s"`, or(str(f["color"]), "#000000"), fmtNum(numOr(f["opacity"], 1)))
		} else {
			a += ` fill="none"`
		}
		if st := mp(sh["stroke"]); len(st) > 0 {
			a += fmt.Sprintf(` stroke="%s" stroke-opacity="%s" stroke-width="%s"`, or(str(st["color"]), "#000000"),
				fmtNum(numOr(st["opacity"], 1)), fmtNum(numOr(st["width"], 1)))
		}
		if op, ok := num(sh["opacity"]); ok && op < 1 {
			a += ` opacity="` + fmtNum(op) + `"`
		}
		s.WriteString("<path " + a + "><title>" + xmlEsc(str(sh["layer"])) + "</title></path>")
	}
	return s.String() + "</svg>", len(shapes)
}

func findNode(id string, nodes []M) M {
	for _, n := range nodes {
		if key(n["id"]) == id {
			return n
		}
		if hit := findNode(id, maps(n["children"])); hit != nil {
			return hit
		}
	}
	return nil
}

func runToVectorCraft(action string, center bool) (string, error) {
	if !isOpen(PortVectorCraft) {
		return "", oc("VectorCraft n'est pas connecté (ouvre-le depuis le Setup).")
	}
	switch action {
	case "newdoc":
		comp, err := activeComp()
		if err != nil {
			return "", oc("Ouvre une composition d'abord.")
		}
		w, h := numOr(comp["width"], 1920), numOr(comp["height"], 1080)
		name := or(str(comp["name"]), "EffectCraft")
		if _, err := vc("file.new", M{"name": name, "width": w, "height": h, "units": "Pixels"}); err != nil {
			return "", err
		}
		return fmt.Sprintf("Document VectorCraft « %s » créé (%d×%d px).", name, int(w), int(h)), nil
	case "pushvc":
		o, err := readECSelection()
		if err != nil {
			return "", err
		}
		text, count := compSVG(o)
		if count == 0 {
			return "", oc("Aucune forme à envoyer : sélectionne des calques de forme.")
		}
		size := floats(o["comp"])
		if len(size) != 2 {
			size = []float64{1920, 1080}
		}
		compName := or(str(o["name"]), "EffectCraft")
		if _, err := vc("document.inspect", nil); err != nil { // no document: one the comp's size
			if _, err := vc("file.new", M{"name": compName, "width": size[0], "height": size[1], "units": "Pixels"}); err != nil {
				return "", err
			}
		}
		placed, err := vc("file.place", M{"name": compName + ".svg", "dataBase64": b64(text), "link": false})
		if err != nil {
			return "", err
		}
		ids := arr(mp(placed)["ids"])
		if len(ids) == 0 {
			return "", oc("VectorCraft n'a pas placé les formes.")
		}
		gid := ids[0]
		insR, _ := vc("document.inspect", nil)
		ins := mp(insR)
		boards := maps(ins["artboards"])
		ab := Rect{0, 0, size[0], size[1]}
		if len(boards) > 0 {
			i := int(numOr(ins["activeArtboard"], 0))
			if i < 0 || i >= len(boards) {
				i = 0
			}
			if r := rectOf(boards[i]); r != nil {
				ab = *r
			}
		}
		group := findNode(key(gid), maps(ins["layers"]))
		gb := rectOf(group["bounds"])
		if group == nil || gb == nil {
			return "", oc("Formes placées, mais introuvables dans le document.")
		}
		// The frame (the comp) goes centred on the artboard: the shapes keep their place in the comp.
		vc("object.move", M{"ids": []any{gid}, "dx": ab.X + (ab.W-size[0])/2 - gb.X, "dy": ab.Y + (ab.H-size[1])/2 - gb.Y})
		if kids := maps(group["children"]); len(kids) > 0 {
			vc("edit.clear", M{"ids": []any{kids[len(kids)-1]["id"]}})
		}
		if center { // the shapes' centre on the artboard's centre
			insR, _ = vc("document.inspect", nil)
			if g2 := findNode(key(gid), maps(mp(insR)["layers"])); g2 != nil {
				if b := rectOf(g2["bounds"]); b != nil {
					vc("object.move", M{"ids": []any{gid}, "dx": ab.X + ab.W/2 - (b.X + b.W/2), "dy": ab.Y + ab.H/2 - (b.Y + b.H/2)})
				}
			}
		}
		vc("object.setProps", M{"ids": []any{gid}, "name": compName})
		vc("select.set", M{"ids": []any{gid}})
		msg := fmt.Sprintf("%d forme%s envoyée%s vers VectorCraft", count, plural(count, "s"), plural(count, "s"))
		if sk := int(numOr(o["skipped"], 0)); sk > 0 {
			return msg + fmt.Sprintf(" (%d calque%s sans forme ignoré%s).", sk, plural(sk, "s"), plural(sk, "s")), nil
		}
		return msg + ".", nil
	}
	return "", oc("Action inconnue : %s", action)
}
