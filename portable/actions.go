// actions.go: the Overcraft buttons, modelled on Overlord's Illustrator panel. They run from any
// source app (VectorCraft, FigCraft, DesignCraft) into the active EffectCraft comp.
package main

import (
	"fmt"
	"math"
	"os"
	"path/filepath"
	"strings"
	"time"
)

type Action struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}

var AllActions = []Action{
	{"setup", "Système"},
	{"rasterize", "Rastériser la sélection"},
	{"update", "Mettre à jour les propriétés"},
	{"importdoc", "Importer le document VectorCraft"},
	{"newcomp", "Nouvelle compo depuis le plan de travail"},
	{"guides", "Transférer les repères"},
	{"swatches", "Transférer les nuances"},
	{"push", "Transférer vers EffectCraft"},
	{"split", "Diviser en calques"},
	{"combine", "Combiner en un seul calque"},
}

// actionsFor: the buttons an app's panel offers (PhotoCraft has its own set).
func actionsFor(app string) []Action {
	if app == "PhotoCraft" {
		return PhotoCraftActions
	}
	return AllActions
}

func runAction(action string, center bool, app string) (string, error) {
	if app == "PhotoCraft" {
		if !isOpen(PortPhotoCraft) {
			return "", oc("PhotoCraft n'est pas connecté (Setup › Connecter PhotoCraft automatiquement, puis relance-le).")
		}
		return runPhotoCraft(action, center)
	}
	s := sourceFor(app)
	if !isOpen(s.Port()) {
		return "", oc("%s n'est pas connecté (Setup › Connecter %s automatiquement, puis relance-le).", s.App(), s.App())
	}
	switch action {
	case "push":
		return transfer(s, center, true)
	case "combine":
		return transfer(s, center, false)
	case "split":
		return split(s, center)
	case "newcomp":
		return newComp(s)
	case "importdoc":
		return importDocument(s)
	case "rasterize":
		return rasterize(s, center)
	case "guides":
		return guides(s, center)
	case "swatches":
		sw, err := s.Swatches()
		if err != nil {
			return "", err
		}
		return swatchLayer(sw, s.App())
	case "update":
		return updateProperties(s)
	}
	return "", oc("Action inconnue : %s", action)
}

// MARK: Placement

// boardFor: the board holding r's centre, else the first one.
func boardFor(s Source, r *Rect) Board {
	boards, _ := s.Boards()
	if r != nil {
		cx, cy := r.X+r.W/2, r.Y+r.H/2
		for _, b := range boards {
			if cx >= b.Rect.X && cx <= b.Rect.X+b.Rect.W && cy >= b.Rect.Y && cy <= b.Rect.Y+b.Rect.H {
				return b
			}
		}
	}
	if len(boards) > 0 {
		return boards[0]
	}
	return Board{Rect{0, 0, 1920, 1080}, "Plan de travail"}
}

func centreIn(r *Rect, b Board) *Point {
	if r == nil {
		return nil
	}
	return &Point{r.X + r.W/2 - b.Rect.X, r.Y + r.H/2 - b.Rect.Y}
}

// compPosition: the board maps onto the comp; with center, the selection's centre goes to the comp's.
func compPosition(p Point, group *Point, cw, ch float64, center bool) []float64 {
	if !center || group == nil {
		return []float64{p.X, p.Y}
	}
	return []float64{cw/2 + p.X - group.X, ch/2 + p.Y - group.Y}
}

func requireSelection(s Source) ([]any, error) {
	ids, err := s.Selection()
	if err != nil {
		return nil, err
	}
	if len(ids) == 0 {
		return nil, oc("Rien n'est sélectionné dans %s.", s.App())
	}
	return ids, nil
}

// outputFolder: where Overcraft's files go, from the panel's System section. "Relatif" puts the
// path beside the EffectCraft project (else Documents); otherwise it is used as it is (~ allowed).
func outputFolder() string {
	o := panelOptions()
	path := strings.TrimSpace(str(o["folder"]))
	if path == "" {
		path = "./Overcraft"
	}
	var out string
	if boolOr(o["relative"], true) {
		dir := filepath.Join(Paths.Home, "Documents")
		if r, err := ec("script.run", M{"code": "app.project.file ? app.project.file.parent.fsName : ''"}); err == nil {
			if d := str(mp(r)["result"]); d != "" {
				dir = d
			}
		}
		out = filepath.Clean(filepath.Join(dir, path))
	} else {
		if strings.HasPrefix(path, "~") {
			path = filepath.Join(Paths.Home, path[1:])
		}
		out = filepath.Clean(path)
	}
	os.MkdirAll(out, 0o755)
	return out
}

func stamp() string { return time.Now().Format("20060102-150405") }

// MARK: Transfer / Combine

func transfer(s Source, center, separate bool) (string, error) {
	ids, err := requireSelection(s)
	if err != nil {
		return "", err
	}
	defer s.SetSelection(ids)
	all, err := s.Bounds(ids)
	if err != nil {
		return "", err
	}
	b := boardFor(s, all)
	group := centreIn(all, b)
	var pieces []Piece
	if separate {
		for i, id := range ids {
			svg, err := s.SVG([]any{id})
			if err != nil {
				return "", err
			}
			r, _ := s.Bounds([]any{id})
			pieces = append(pieces, Piece{svg, or(s.Name(id), fmt.Sprintf("Forme %d", i+1)), Placement{centreIn(r, b), group}})
		}
	} else {
		name := fmt.Sprintf("%s (%d formes)", s.App(), len(ids))
		if len(ids) == 1 {
			name = or(s.Name(ids[0]), s.App())
		}
		svg, err := s.SVG(ids)
		if err != nil {
			return "", err
		}
		pieces = append(pieces, Piece{svg, name, Placement{group, group}})
	}
	return paste(pieces, center)
}

// MARK: Layer split: every element its own layer, groups rebuilt as parented nulls

func split(s Source, center bool) (string, error) {
	ids, err := requireSelection(s)
	if err != nil {
		return "", err
	}
	defer s.SetSelection(ids)
	all, err := s.Bounds(ids)
	if err != nil {
		return "", err
	}
	b := boardFor(s, all)
	group := centreIn(all, b)
	cw, ch, err := compSize()
	if err != nil {
		return "", err
	}
	count := 0
	place := func(layer any, r *Rect) error {
		if c := centreIn(r, b); c != nil {
			_, err := ec("prop.set", M{"layer": layer, "path": "transform/position", "value": compPosition(*c, group, cw, ch, center)})
			return err
		}
		return nil
	}
	var build func(n SNode) (any, error)
	build = func(n SNode) (any, error) {
		if n.IsGroup {
			r, err := ec("layer.newNull", M{"name": or(n.Name, "Groupe")})
			if err != nil {
				return nil, err
			}
			null := mp(r)["layer"]
			if null == nil {
				return nil, nil
			}
			if err := place(null, n.Bounds); err != nil {
				return nil, err
			}
			for _, child := range n.Children { // bottom first
				layer, err := build(child)
				if err != nil {
					return nil, err
				}
				if layer != nil {
					if _, err := ec("layer.setParent", M{"layers": []any{layer}, "parent": null, "compensate": true}); err != nil {
						return nil, err
					}
				}
			}
			return null, nil
		}
		svg, err := s.SVG([]any{n.ID})
		if err != nil {
			return nil, err
		}
		r, err := ec("edit.pasteSvg", M{"svg": svg, "name": or(n.Name, fmt.Sprintf("Forme %d", count+1))})
		if err != nil {
			return nil, err
		}
		layer := mp(r)["layer"]
		if layer == nil {
			return nil, nil
		}
		if _, err := ec("layer.transform", M{"layers": []any{layer}, "op": "center"}); err != nil {
			return nil, err
		}
		bounds, _ := s.Bounds([]any{n.ID})
		if bounds == nil {
			bounds = n.Bounds
		}
		if err := place(layer, bounds); err != nil {
			return nil, err
		}
		count++
		return layer, nil
	}
	tree, err := s.Tree(ids)
	if err != nil {
		return "", err
	}
	for _, n := range tree {
		if _, err := build(n); err != nil {
			return "", err
		}
	}
	return fmt.Sprintf("%d calque%s créé%s, groupes en nulls parents.", count, plural(count, "s"), plural(count, "s")), nil
}

// MARK: Create new comp

func newComp(s Source) (string, error) {
	sel, _ := s.Selection()
	var r *Rect
	if len(sel) > 0 {
		r, _ = s.Bounds(sel)
	}
	b := boardFor(s, r)
	w, h := int(math.Round(b.Rect.W)), int(math.Round(b.Rect.H))
	p := M{"name": b.Name, "width": w, "height": h}
	if c, err := activeComp(); err == nil && c["frameRate"] != nil {
		p["frameRate"] = c["frameRate"]
	}
	if _, err := ec("comp.new", p); err != nil {
		return "", err
	}
	return fmt.Sprintf("Compo « %s » créée (%d×%d).", b.Name, w, h), nil
}

// MARK: Import the document

func importDocument(s Source) (string, error) {
	if _, err := activeComp(); err != nil {
		return "", err
	}
	pdf := filepath.Join(outputFolder(), s.App()+" "+stamp()+".pdf")
	title, err := s.ExportPDF(pdf)
	if err != nil {
		return "", err
	}
	if _, err := ec("file.import", M{"paths": []any{pdf}, "importAs": "composition", "addToComp": true}); err != nil {
		return "", err
	}
	return "Document « " + title + " » importé dans la compo.", nil
}

// MARK: Rasterize

func layerIDs() (map[string]bool, error) {
	c, err := activeComp()
	out := map[string]bool{}
	for _, l := range maps(c["layers"]) {
		out[key(l["id"])] = true
	}
	return out, err
}

// importNewLayer imports a file into the active comp and returns the new layer (file.import puts
// it above the selected layer, not always on top).
func importNewLayer(params M) (any, error) {
	before, err := layerIDs()
	if err != nil {
		return nil, err
	}
	params["addToComp"] = true
	if _, err := ec("file.import", params); err != nil {
		return nil, err
	}
	c, err := activeComp()
	if err != nil {
		return nil, err
	}
	for _, l := range maps(c["layers"]) {
		if !before[key(l["id"])] {
			return l["id"], nil
		}
	}
	return nil, oc("EffectCraft n'a pas ajouté le calque.")
}

func rasterize(s Source, center bool) (string, error) {
	ids, err := requireSelection(s)
	if err != nil {
		return "", err
	}
	defer s.SetSelection(ids)
	cw, ch, err := compSize()
	if err != nil {
		return "", err
	}
	r, err := s.Bounds(ids)
	if err != nil {
		return "", err
	}
	c := centreIn(r, boardFor(s, r))
	png := filepath.Join(outputFolder(), "Rastérisation "+stamp()+".png")
	if err := s.Raster(ids, png); err != nil {
		return "", err
	}
	layer, err := importNewLayer(M{"paths": []any{png}})
	if err != nil {
		return "", err
	}
	k := 100 / exportScale()
	if _, err := ec("prop.set", M{"layer": layer, "path": "transform/scale", "value": []float64{k, k}}); err != nil {
		return "", err
	}
	if c != nil {
		if _, err := ec("prop.set", M{"layer": layer, "path": "transform/position", "value": compPosition(*c, c, cw, ch, center)}); err != nil {
			return "", err
		}
	}
	return "Sélection rastérisée : " + filepath.Base(png) + ".", nil
}

// MARK: Guides

func guides(s Source, center bool) (string, error) {
	cw, ch, err := compSize()
	if err != nil {
		return "", err
	}
	list, err := s.Guides()
	if err != nil {
		return "", err
	}
	if len(list) == 0 {
		return "", oc("Aucun repère lisible dans %s.", s.App())
	}
	sel, _ := s.Selection()
	var r *Rect
	if len(sel) > 0 {
		r, _ = s.Bounds(sel)
	}
	b := boardFor(s, r)
	dx, dy := 0.0, 0.0
	if center {
		dx, dy = (cw-b.Rect.W)/2, (ch-b.Rect.H)/2
	}
	for _, g := range list {
		p := M{"orientation": "horizontal", "position": g.Pos - b.Rect.Y + dy}
		if g.Vertical {
			p = M{"orientation": "vertical", "position": g.Pos - b.Rect.X + dx}
		}
		if _, err := ec("view.addGuide", p); err != nil {
			return "", err
		}
	}
	n := len(list)
	return fmt.Sprintf("%d repère%s transféré%s.", n, plural(n, "s"), plural(n, "s")), nil
}

// MARK: Swatches: the colours as squares on a guide layer to the right of the comp

func swatchLayer(colors []Swatch, app string) (string, error) {
	cw, _, err := compSize()
	if err != nil {
		return "", err
	}
	if len(colors) == 0 {
		return "", oc("Aucune couleur à transférer dans %s.", app)
	}
	size, gap, perColumn := 60.0, 10.0, 12
	cols := (len(colors) + perColumn - 1) / perColumn
	rows := len(colors)
	if rows > perColumn {
		rows = perColumn
	}
	w, h := float64(cols)*(size+gap)-gap, float64(rows)*(size+gap)-gap
	var body strings.Builder
	for i, s := range colors {
		x, y := float64(i/perColumn)*(size+gap), float64(i%perColumn)*(size+gap)
		hex := s.Hex
		if len(hex) > 7 {
			hex = hex[:7]
		}
		fmt.Fprintf(&body, "<rect id=\"%s\" x=\"%s\" y=\"%s\" width=\"%s\" height=\"%s\" fill=\"%s\"/>\n",
			xmlEsc(s.Name), fmtNum(x), fmtNum(y), fmtNum(size), fmtNum(size), hex)
	}
	svg := fmt.Sprintf("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%s\" height=\"%s\" viewBox=\"0 0 %s %s\">\n%s</svg>",
		fmtNum(w), fmtNum(h), fmtNum(w), fmtNum(h), body.String())
	r, err := ec("edit.pasteSvg", M{"svg": svg, "name": "Nuances " + app})
	if err != nil {
		return "", err
	}
	layer := mp(r)["layer"]
	if layer == nil {
		return "", oc("EffectCraft n'a pas créé le calque des nuances.")
	}
	ec("layer.transform", M{"layers": []any{layer}, "op": "center"})
	ec("prop.set", M{"layer": layer, "path": "transform/position", "value": []float64{cw + 40 + w/2, 40 + h/2}})
	ec("layer.setSwitch", M{"layers": []any{layer}, "switch": "guide", "value": true})
	n := len(colors)
	return fmt.Sprintf("%d couleur%s en calque guide, à droite de la compo.", n, plural(n, "s")), nil
}

// MARK: Update properties: the selected EffectCraft properties take the first selected object's
// path, size, fill or stroke colour, or stroke width.

func updateProperties(s Source) (string, error) {
	st, err := ec("editor.state", nil)
	if err != nil {
		return "", err
	}
	selected := arr(mp(st)["selected_props"])
	if len(selected) == 0 {
		return "", oc("Sélectionne une propriété dans EffectCraft (tracé, taille, couleur ou épaisseur).")
	}
	sel, err := s.Selection()
	if err != nil {
		return "", err
	}
	if len(sel) == 0 {
		return "", oc("Sélectionne une forme dans %s.", s.App())
	}
	u, err := s.UpdateSource(sel[0])
	if err != nil {
		return "", err
	}
	updated := 0
	for _, p := range selected {
		pair := arr(p)
		if len(pair) != 2 {
			continue
		}
		layer, uid := pair[0], pair[1]
		prop := findProp(layer, uid)
		if prop == nil {
			continue
		}
		path := str(prop["path"])
		var value any
		switch str(prop["type"]) {
		case "path":
			if u.Path != nil {
				value = u.Path
			}
		case "color":
			if strings.Contains(path, "stroke") {
				if u.Stroke != nil {
					value = u.Stroke
				}
			} else if u.Fill != nil {
				value = u.Fill
			}
		case "vec2":
			if strings.HasSuffix(path, "/size") && u.Size != nil {
				value = u.Size
			}
		default:
			if strings.HasSuffix(path, "/width") && u.StrokeWidth != nil {
				value = *u.StrokeWidth
			}
		}
		if value == nil {
			continue
		}
		if _, err := ec("prop.set", M{"layer": layer, "prop": uid, "value": value}); err != nil {
			return "", err
		}
		updated++
	}
	if updated == 0 {
		return "", oc("Aucune propriété compatible (tracé, taille, couleur, épaisseur de contour).")
	}
	return fmt.Sprintf("%d propriété%s mise%s à jour.", updated, plural(updated, "s"), plural(updated, "s")), nil
}

func findProp(layer, uid any) M {
	r, err := ec("layer.tree", M{"layer": layer})
	if err != nil {
		return nil
	}
	want := key(uid)
	var walk func(n any) M
	walk = func(n any) M {
		d, ok := n.(map[string]any)
		if !ok {
			return nil
		}
		if d["uid"] != nil && key(d["uid"]) == want && d["type"] != nil {
			return d
		}
		for _, c := range arr(d["children"]) {
			if f := walk(c); f != nil {
				return f
			}
		}
		return nil
	}
	return walk(mp(r)["properties"])
}

// pathValue: the first subpath of a VectorCraft-form path, centred on its bounds, in EffectCraft's form.
func pathValue(node M) M {
	subs := maps(mp(mp(node["kind"])["path"])["subpaths"])
	if len(subs) == 0 {
		return nil
	}
	anchors := maps(subs[0]["anchors"])
	var pts []Point
	for _, a := range anchors {
		if p, ok := point(a["p"]); ok {
			pts = append(pts, p)
		}
	}
	if len(pts) == 0 {
		return nil
	}
	minX, maxX, minY, maxY := pts[0].X, pts[0].X, pts[0].Y, pts[0].Y
	for _, p := range pts {
		minX, maxX, minY, maxY = math.Min(minX, p.X), math.Max(maxX, p.X), math.Min(minY, p.Y), math.Max(maxY, p.Y)
	}
	cx, cy := (minX+maxX)/2, (minY+maxY)/2
	var vertices, ins, outs [][]float64
	for _, a := range anchors {
		p, ok := point(a["p"])
		if !ok {
			continue
		}
		vertices = append(vertices, []float64{p.X - cx, p.Y - cy})
		i, ok1 := point(a["in"])
		if !ok1 {
			i = p
		}
		o, ok2 := point(a["out"])
		if !ok2 {
			o = p
		}
		ins = append(ins, []float64{i.X - p.X, i.Y - p.Y})
		outs = append(outs, []float64{o.X - p.X, o.Y - p.Y})
	}
	return M{"closed": boolOr(subs[0]["closed"], false), "vertices": vertices, "in_tangents": ins, "out_tangents": outs}
}

func appearance(node M, kind string) M {
	items := maps(mp(node["appearance"])["items"])
	for i := len(items) - 1; i >= 0; i-- {
		if str(items[i]["kind"]) == kind {
			return items[i]
		}
	}
	return nil
}

func colorValue(node M, stroke bool) []float64 {
	k := "fill"
	if stroke {
		k = "stroke"
	}
	item := appearance(node, k)
	p := mp(item["paint"])
	if item == nil || str(p["type"]) != "solid" {
		return nil
	}
	return rgba(hexColor(p["color"]))
}

func strokeWidth(node M) *float64 {
	if w, ok := num(appearance(node, "stroke")["width"]); ok {
		return &w
	}
	return nil
}
