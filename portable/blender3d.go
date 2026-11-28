// blender3d.go: Blender's 3D objects into EffectCraft. The add-on exports .glb file(s) and a .json
// sidecar; this builds an Advanced 3D comp with the model layer(s), cameras and lights, and, in
// "Clés d'animation" mode, EffectCraft keyframes from the Blender keys (scripts/keys3d.js).
package main

import (
	_ "embed"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

//go:embed scripts/keys3d.js
var keys3dJS string

const pixelsPerMetre = 100.0

func moveFile(src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	out, err := os.Create(dst)
	if err != nil {
		in.Close()
		return err
	}
	_, err = io.Copy(out, in)
	in.Close()
	out.Close()
	if err == nil {
		os.Remove(src)
	}
	return err
}

func lightIntensity(l M) float64 {
	e := numOr(l["energy"], 1)
	if str(l["type"]) == "SUN" {
		return e * 100 / 3
	}
	return e / 10
}

func runBlender3D(req M) (string, error) {
	glbPath, jsonPath := str(req["glb"]), str(req["json"])
	raw, err := os.ReadFile(jsonPath)
	var info M
	if err != nil || json.Unmarshal(raw, &info) != nil {
		return "", oc("Export Blender introuvable.")
	}
	// Keep the models beside the EffectCraft project (the project links to the files).
	folder := filepath.Join(outputFolder(), "Blender")
	os.MkdirAll(folder, 0o755)
	keep := func(p string) string {
		if p == "" || !exists(p) {
			return ""
		}
		dst := filepath.Join(folder, filepath.Base(p))
		if moveFile(p, dst) != nil {
			return ""
		}
		return dst
	}
	mainGlb := keep(glbPath)
	tracks := maps(info["tracks"])
	for _, t := range tracks {
		if g := str(t["glb"]); g != "" {
			t["glb"] = keep(g)
		}
	}
	os.Remove(jsonPath)

	fps := numOr(info["fps"], 25)
	frames := numOr(info["frameEnd"], 250) - numOr(info["frameStart"], 1) + 1
	if frames < 1 {
		frames = 1
	}
	file := strings.TrimSuffix(or(str(info["file"]), "Blender"), filepath.Ext(str(info["file"])))
	cameras, lights := maps(info["cameras"]), maps(info["lights"])

	// 1. The comp: a new one shaped like the Blender scene, or the active one.
	var comp any
	size := []float64{numOr(info["width"], 1920), numOr(info["height"], 1080)}
	if boolOr(info["newComp"], true) {
		r, err := ec("comp.new", M{"name": file + " (Blender)", "width": size[0], "height": size[1],
			"pixelAspect": numOr(info["pixelAspect"], 1), "frameRate": fps, "duration": frames / fps,
			"renderer": "advanced3D", "open": true})
		if err != nil {
			return "", err
		}
		if comp = mp(r)["comp"]; comp == nil {
			return "", oc("EffectCraft n'a pas créé la composition.")
		}
	} else {
		a, err := activeComp()
		if err != nil {
			return "", err
		}
		comp = a["id"]
		size = []float64{numOr(a["width"], size[0]), numOr(a["height"], size[1])}
	}
	if str(info["mode"]) == "keys" {
		return blenderWithKeys(info, tracks, mainGlb, comp, size, file)
	}
	if mainGlb == "" {
		return "", oc("Export Blender introuvable.")
	}

	// 2. The model layer (switches a Classic 3D comp to Advanced 3D).
	r, err := ec("layer.newModel", M{"path": mainGlb, "name": file})
	if err != nil {
		return "", err
	}
	model := mp(r)["layer"]
	if model == nil {
		return "", oc("EffectCraft n'a pas pu lire le modèle 3D.")
	}
	// 3. Cameras and lights from the file, back under their Blender names.
	type made struct {
		id   any
		kind string
	}
	var all []made
	if len(cameras) > 0 {
		if r, err := ec("camera.fromModel", M{"comp": comp, "layers": []any{model}}); err == nil {
			for _, id := range arr(mp(r)["layers"]) {
				all = append(all, made{id, "camera"})
			}
		}
	}
	if len(lights) > 0 {
		if r, err := ec("light.fromModel", M{"comp": comp, "layers": []any{model}}); err == nil {
			for _, id := range arr(mp(r)["layers"]) {
				all = append(all, made{id, "light"})
			}
		}
	}
	ci, _ := ec("comp.info", M{"comp": comp})
	names := map[string]string{}
	for _, l := range maps(mp(ci)["layers"]) {
		names[key(l["id"])] = str(l["name"])
	}
	shadows := false
	cams, lits := 0, 0
	for _, m := range all {
		pool := lights
		if m.kind == "camera" {
			pool, cams = cameras, cams+1
		} else {
			lits++
		}
		var src M
		for _, s := range pool {
			if str(s["data"]) == names[key(m.id)] {
				src = s
			}
		}
		if src == nil {
			continue
		}
		if n := str(src["name"]); n != "" {
			ec("layer.rename", M{"layer": m.id, "name": n})
		}
		if m.kind == "light" {
			ec("prop.set", M{"layer": m.id, "path": "lightOptions/intensity", "value": lightIntensity(src)})
			if c := arr(src["color"]); c != nil {
				ec("prop.set", M{"layer": m.id, "path": "lightOptions/color", "value": append(c, 1.0)})
			}
			if boolOr(src["shadow"], true) {
				ec("layer.lightSettings", M{"layer": m.id, "castsShadows": true})
				shadows = true
			}
		} else if src["dof"] == true {
			ec("layer.cameraSettings", M{"layer": m.id, "dof": true, "fStop": numOr(src["fStop"], 2.8)})
		}
	}
	if shadows {
		ec("material.set", M{"layers": []any{model}, "castsShadows": "on", "acceptsShadows": "on"})
	}
	return summary3D(info, cams, lits, -1), nil
}

func summary3D(info M, cams, lits, keys int) string {
	n := len(arr(info["objects"]))
	parts := []string{fmt.Sprintf("%d objet%s 3D", n, plural(n, "s"))}
	if cams > 0 {
		parts = append(parts, fmt.Sprintf("%d caméra%s", cams, plural(cams, "s")))
	}
	if lits > 0 {
		parts = append(parts, fmt.Sprintf("%d lumière%s", lits, plural(lits, "s")))
	}
	if keys >= 0 {
		parts = append(parts, fmt.Sprintf("%d clé%s", keys, plural(keys, "s")))
	}
	msg := "Blender → EffectCraft : " + strings.Join(parts, ", ") + "."
	var bent []string
	for _, b := range arr(info["deforming"]) {
		bent = append(bent, str(b))
	}
	if len(bent) > 0 {
		msg += " Animation interne gardée pour : " + strings.Join(bent, ", ") + "."
	}
	return msg
}

// existingItem: the project item of a file imported before (EffectCraft doesn't import a file twice).
func existingItem(path string) any {
	code := "var r=0;for(var i=1;i<=app.project.numItems;i++){var it=app.project.item(i);if(it.file&&it.file.fsName==" +
		jsonString(path) + ")r=it.id;}r"
	r, err := ec("script.run", M{"code": code})
	if err != nil {
		return nil
	}
	if id, ok := num(mp(r)["result"]); ok && id != 0 {
		return id
	}
	return nil
}

func blenderWithKeys(info M, tracks []M, main string, comp any, size []float64, name string) (string, error) {
	var paths []string
	if main != "" {
		paths = append(paths, main)
	}
	for _, t := range tracks {
		if g := str(t["glb"]); g != "" {
			paths = append(paths, g)
		}
	}
	var items []any
	for _, p := range paths { // one by one: the reply doesn't keep the order of several
		r, err := ec("file.import", M{"paths": []any{p}})
		if err != nil {
			return "", err
		}
		var item any
		if got := arr(mp(r)["items"]); len(got) > 0 {
			item = got[0]
		} else {
			item = existingItem(p)
		}
		if item == nil {
			return "", oc("EffectCraft n'a pas pu lire le modèle 3D %s.", filepath.Base(p))
		}
		items = append(items, item)
	}
	data := M{"comp": comp, "s": pixelsPerMetre, "origin": []float64{size[0] / 2, size[1] / 2, 0},
		"size": size, "name": name, "tracks": tracks}
	next := 0
	if main != "" {
		data["main"], next = items[0], 1
	}
	data["items"] = items[next:]
	r, err := ec("script.run", M{"code": strings.Replace(keys3dJS, "__DATA__", jsonString(data), 1)})
	if err != nil {
		return "", err
	}
	if e := mp(r)["error"]; e != nil {
		return "", oc("EffectCraft : %v", e)
	}
	var made M
	if json.Unmarshal([]byte(str(mp(r)["result"])), &made) != nil {
		return "", oc("EffectCraft n'a pas construit la scène.")
	}
	if models := arr(made["models"]); len(models) > 0 {
		ec("material.set", M{"layers": models, "castsShadows": "on", "acceptsShadows": "on"})
	}
	for _, l := range maps(made["lights"]) {
		p := M{"layer": l["id"], "castsShadows": boolOr(l["shadow"], true)}
		if c, ok := l["cone"]; ok {
			p["coneAngle"] = c
		}
		if f, ok := l["feather"]; ok {
			p["coneFeather"] = f
		}
		ec("layer.lightSettings", p)
	}
	for _, c := range maps(made["cameras"]) {
		if c["dof"] == true {
			ec("layer.cameraSettings", M{"layer": c["id"], "dof": true, "fStop": numOr(c["fStop"], 2.8)})
		}
	}
	return summary3D(info, len(arr(made["cameras"])), len(arr(made["lights"])), int(numOr(made["keys"], 0))), nil
}
