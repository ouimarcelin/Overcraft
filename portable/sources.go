// sources.go: the design apps Overcraft sends from. Each adapter answers the same questions
// (selection, bounds, SVG, boards, guides, swatches…) through its app's control channel.
package main

import (
	"archive/zip"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"sort"
	"strings"
)

type Board struct {
	Rect Rect
	Name string
}

type SNode struct {
	ID       any
	Name     string
	IsGroup  bool
	Bounds   *Rect
	Children []SNode
}

type Guide struct {
	Vertical bool
	Pos      float64
}

type Swatch struct{ Name, Hex string }

// UpdateSource: what "Update properties" can take from the first selected object.
type UpdateSource struct {
	Path        M
	Fill        []float64
	Stroke      []float64
	StrokeWidth *float64
	Size        []float64
}

type Source interface {
	App() string
	Port() int
	Selection() ([]any, error)
	SetSelection(ids []any)
	Bounds(ids []any) (*Rect, error)
	Boards() ([]Board, error)
	SVG(ids []any) (string, error)
	Name(id any) string
	Tree(ids []any) ([]SNode, error)
	Guides() ([]Guide, error)
	Swatches() ([]Swatch, error)
	Raster(ids []any, path string) error
	ExportPDF(path string) (string, error)
	UpdateSource(id any) (UpdateSource, error)
}

func sourceFor(app string) Source {
	switch app {
	case "FigCraft":
		return &FigCraftSource{}
	case "DesignCraft":
		return &DesignCraftSource{}
	}
	return &VectorCraftSource{}
}

func readTemp(path string) (string, error) {
	b, err := os.ReadFile(path)
	os.Remove(path)
	return string(b), err
}

// MARK: VectorCraft

type VectorCraftSource struct{}

func (VectorCraftSource) App() string { return "VectorCraft" }
func (VectorCraftSource) Port() int   { return PortVectorCraft }

func (VectorCraftSource) Selection() ([]any, error) {
	r, err := vc("document.inspect", M{"depth": 0})
	return selectionIDs(mp(r)), err
}
func (VectorCraftSource) SetSelection(ids []any) { vc("select.set", M{"ids": ids}) }

func (VectorCraftSource) nodes(ids []any, depth int) ([]M, error) {
	r, err := vc("document.inspect", M{"ids": ids, "depth": depth})
	return maps(mp(r)["nodes"]), err
}

func (s VectorCraftSource) Bounds(ids []any) (*Rect, error) {
	ns, err := s.nodes(ids, 0)
	var rs []*Rect
	for _, n := range ns {
		rs = append(rs, rectOf(n["bounds"]))
	}
	return union(rs), err
}

func (VectorCraftSource) Boards() ([]Board, error) {
	r, err := vc("document.inspect", M{"depth": 0})
	var out []Board
	for _, d := range maps(mp(r)["artboards"]) {
		if rc := rectOf(d); rc != nil {
			out = append(out, Board{*rc, or(str(d["name"]), "Plan de travail")})
		}
	}
	return out, err
}

func (VectorCraftSource) SVG(ids []any) (string, error) {
	if _, err := vc("select.set", M{"ids": ids}); err != nil {
		return "", err
	}
	tmp := tempFile(".svg")
	if _, err := vc("document.exportSelection", M{"path": tmp, "format": "svg"}); err != nil {
		return "", err
	}
	return readTemp(tmp)
}

func (VectorCraftSource) Name(id any) string { return objectName(id) }

func (s VectorCraftSource) Tree(ids []any) ([]SNode, error) {
	var conv func(n M) SNode
	conv = func(n M) SNode {
		ch := maps(n["children"])
		var kids []SNode
		for i := len(ch) - 1; i >= 0; i-- { // inspect lists the top first
			kids = append(kids, conv(ch[i]))
		}
		name := str(n["name"])
		if strings.HasPrefix(name, "<") {
			name = ""
		}
		return SNode{n["id"], name, strings.ToLower(str(n["kind"])) == "group" && len(kids) > 0, rectOf(n["bounds"]), kids}
	}
	ns, err := s.nodes(ids, 64)
	var out []SNode
	for _, n := range ns {
		out = append(out, conv(n))
	}
	return out, err
}

func (VectorCraftSource) Guides() ([]Guide, error) {
	r, err := vc("guide.list", nil)
	var out []Guide
	for _, g := range maps(r) {
		out = append(out, Guide{boolOr(g["vertical"], false), numOr(g["pos"], 0)})
	}
	return out, err
}

func (VectorCraftSource) Swatches() ([]Swatch, error) {
	r, err := vc("swatch.list", nil)
	var out []Swatch
	for _, s := range maps(mp(r)["swatches"]) {
		if str(s["kind"]) == "color" && !strings.HasPrefix(str(s["name"]), "[") {
			out = append(out, Swatch{str(s["name"]), hexColor(s["color"])})
		}
	}
	return out, err
}

func (VectorCraftSource) Raster(ids []any, path string) error {
	if _, err := vc("select.set", M{"ids": ids}); err != nil {
		return err
	}
	_, err := vc("document.exportSelection", M{"path": path, "format": "png", "scale": exportScale()})
	return err
}

func (VectorCraftSource) ExportPDF(path string) (string, error) {
	if _, err := vc("document.export", M{"path": path, "format": "pdf"}); err != nil {
		return "", err
	}
	r, _ := vc("document.inspect", M{"depth": 0})
	return or(str(mp(r)["title"]), "VectorCraft"), nil
}

func (s VectorCraftSource) UpdateSource(id any) (UpdateSource, error) {
	r, err := vc("document.node", M{"id": id})
	if err != nil {
		return UpdateSource{}, err
	}
	node := mp(r)
	u := UpdateSource{Path: pathValue(node), Fill: colorValue(node, false), Stroke: colorValue(node, true), StrokeWidth: strokeWidth(node)}
	if b, _ := s.Bounds([]any{id}); b != nil {
		u.Size = []float64{b.W, b.H}
	}
	return u, nil
}

// MARK: FigCraft

type FigCraftSource struct{}

func (FigCraftSource) App() string { return "FigCraft" }
func (FigCraftSource) Port() int   { return PortFigCraft }

func (FigCraftSource) call(cmd string, p M) (any, error) {
	return execOn(PortFigCraft, "FigCraft", cmd, p, 30)
}

func (f FigCraftSource) node(id any, fields []string) M {
	p := M{"id": id}
	if fields != nil {
		p["fields"] = fields
	}
	r, _ := f.call("node.get", p)
	return mp(r)
}

func (FigCraftSource) Selection() ([]any, error) {
	r, err := call(PortFigCraft, "FigCraft", "ui.inspect", nil, 30)
	return arr(mp(mp(r)["status"])["selection"]), err
}
func (f FigCraftSource) SetSelection(ids []any) { f.call("select.set", M{"ids": ids}) }

func (f FigCraftSource) Bounds(ids []any) (*Rect, error) {
	var rs []*Rect
	for _, id := range ids {
		rs = append(rs, rectOf(f.node(id, nil)["absoluteBounds"]))
	}
	return union(rs), nil
}

func (f FigCraftSource) Boards() ([]Board, error) {
	r, err := f.call("node.find", M{"type": "FRAME", "limit": 500})
	var out []Board
	for _, id := range arr(mp(r)["ids"]) {
		n := f.node(id, nil)
		if rc := rectOf(n["absoluteBounds"]); rc != nil {
			out = append(out, Board{*rc, or(str(n["name"]), "Cadre")})
		}
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].Rect.W*out[i].Rect.H > out[j].Rect.W*out[j].Rect.H })
	return out, err
}

func (f FigCraftSource) SVG(ids []any) (string, error) {
	tmp := tempFile(".svg")
	if _, err := f.call("file.exportSvg", M{"ids": ids, "path": tmp}); err != nil {
		return "", err
	}
	return readTemp(tmp)
}

func (f FigCraftSource) Name(id any) string { return str(f.node(id, nil)["name"]) }

func (f FigCraftSource) Tree(ids []any) ([]SNode, error) {
	var conv func(id any) SNode
	conv = func(id any) SNode {
		n := f.node(id, nil)
		t := strings.ToUpper(str(n["type"]))
		var kidIDs []any
		for _, c := range arr(n["children"]) {
			if m, ok := c.(map[string]any); ok {
				kidIDs = append(kidIDs, m["id"])
			} else {
				kidIDs = append(kidIDs, c)
			}
		}
		isGroup := strings.Contains(" GROUP FRAME SECTION COMPONENT INSTANCE ", " "+t+" ") && len(kidIDs) > 0
		var kids []SNode
		if isGroup {
			for _, k := range kidIDs {
				kids = append(kids, conv(k))
			}
		}
		return SNode{id, str(n["name"]), isGroup, rectOf(n["absoluteBounds"]), kids}
	}
	var out []SNode
	for _, id := range ids {
		out = append(out, conv(id))
	}
	return out, nil
}

func (FigCraftSource) Guides() ([]Guide, error) {
	return nil, oc("FigCraft ne permet pas de relire ses repères (son API ne fait que les créer).")
}

// figHex: "#rrggbb" from FigCraft's {r, g, b} (0–1), or a hex string as it is.
func figHex(c any) string {
	if s, ok := c.(string); ok {
		return s
	}
	d := mp(c)
	r, ok1 := num(d["r"])
	g, ok2 := num(d["g"])
	b, ok3 := num(d["b"])
	if !ok1 || !ok2 || !ok3 {
		return ""
	}
	return hexColor(M{"model": "rgb", "r": r, "g": g, "b": b})
}

func (f FigCraftSource) Swatches() ([]Swatch, error) {
	styles, err := f.call("style.list", M{"type": "fill"})
	list := maps(styles)
	if list == nil {
		list = maps(mp(styles)["styles"])
	}
	var out []Swatch
	for _, s := range list {
		paints := arr(s["fills"])
		if paints == nil {
			paints = arr(s["paints"])
		}
		if len(paints) > 0 {
			if h := figHex(mp(paints[0])["color"]); h != "" {
				out = append(out, Swatch{or(str(s["name"]), "Style"), h})
			}
		}
	}
	if len(out) == 0 { // no colour styles: the selection's colours
		r, _ := f.call("selection.colors", M{})
		for i, c := range maps(mp(r)["colors"]) {
			if h := figHex(mp(c["paint"])["color"]); h != "" {
				out = append(out, Swatch{or(str(c["style"]), fmt.Sprintf("Couleur %d", i+1)), h})
			}
		}
	}
	return out, err
}

func (f FigCraftSource) Raster(ids []any, path string) error {
	_, err := f.call("file.export", M{"ids": ids, "format": "png", "scale": exportScale(), "path": path})
	return err
}

func (f FigCraftSource) ExportPDF(path string) (string, error) {
	if _, err := f.call("file.exportFramesPdf", M{"path": path}); err != nil {
		return "", err
	}
	docs, _ := f.call("doc.list", nil)
	for _, d := range maps(docs) {
		if d["active"] == true {
			return or(str(d["name"]), "FigCraft"), nil
		}
	}
	return "FigCraft", nil
}

func (f FigCraftSource) UpdateSource(id any) (UpdateSource, error) {
	n := f.node(id, nil)
	var u UpdateSource
	if fl := maps(n["fills"]); len(fl) > 0 {
		u.Fill = rgba(figHex(fl[0]["color"]))
	}
	if st := maps(n["strokes"]); len(st) > 0 {
		u.Stroke = rgba(figHex(st[0]["color"]))
	}
	if w, ok := num(n["strokeWeight"]); ok {
		u.StrokeWidth = &w
	}
	w, ok1 := num(n["width"])
	h, ok2 := num(n["height"])
	if ok1 && ok2 {
		u.Size = []float64{w, h}
	}
	return u, nil
}

// MARK: DesignCraft
// DesignCraft has no SVG export: Overcraft reads the geometry from a copy of the document
// (file.saveACopy, a zip whose document.json holds every item's path) and writes the SVG.

type DesignCraftSource struct{ model M }

type dcItem struct {
	item M
	xf   []float64
}

func (*DesignCraftSource) App() string { return "DesignCraft" }
func (*DesignCraftSource) Port() int   { return PortDesignCraft }

func (d *DesignCraftSource) call(cmd string, p M) (any, error) {
	return execOn(PortDesignCraft, "DesignCraft", cmd, p, 30)
}

func (d *DesignCraftSource) inspect() (M, error) {
	r, err := d.call("document.inspect", nil)
	return mp(r), err
}

func (d *DesignCraftSource) Model() (M, error) {
	if d.model != nil {
		return d.model, nil
	}
	tmp := tempFile(".designcraft")
	defer os.Remove(tmp)
	if _, err := d.call("file.saveACopy", M{"path": tmp}); err != nil {
		return nil, err
	}
	z, err := zip.OpenReader(tmp)
	if err != nil {
		return nil, oc("DesignCraft : copie du document illisible.")
	}
	defer z.Close()
	for _, f := range z.File {
		if f.Name != "document.json" {
			continue
		}
		rc, err := f.Open()
		if err != nil {
			return nil, err
		}
		b, _ := io.ReadAll(rc)
		rc.Close()
		var m M
		if json.Unmarshal(b, &m) != nil {
			return nil, oc("DesignCraft : document.json illisible.")
		}
		d.model = m
		return m, nil
	}
	return nil, oc("DesignCraft : document.json absent de la copie.")
}

func compose(a, b []float64) []float64 {
	if len(a) != 6 || len(b) != 6 {
		if len(b) == 6 {
			return b
		}
		return a
	}
	return []float64{a[0]*b[0] + a[2]*b[1], a[1]*b[0] + a[3]*b[1], a[0]*b[2] + a[2]*b[3], a[1]*b[2] + a[3]*b[3],
		a[0]*b[4] + a[2]*b[5] + a[4], a[1]*b[4] + a[3]*b[5] + a[5]}
}

func floats(v any) []float64 {
	var out []float64
	for _, x := range arr(v) {
		if f, ok := num(x); ok {
			out = append(out, f)
		}
	}
	return out
}

func (d *DesignCraftSource) items() (map[string]dcItem, error) {
	m, err := d.Model()
	if err != nil {
		return nil, err
	}
	out := map[string]dcItem{}
	var walk func(list []M, parent []float64)
	walk = func(list []M, parent []float64) {
		for _, it := range list {
			own := floats(it["xf"])
			if len(own) != 6 {
				own = []float64{1, 0, 0, 1, 0, 0}
			}
			xf := compose(parent, own)
			if it["id"] != nil {
				out[key(it["id"])] = dcItem{it, xf}
			}
			c := mp(it["content"])
			if str(c["type"]) == "group" {
				walk(maps(c["items"]), xf)
			}
		}
	}
	for _, s := range maps(m["spreads"]) {
		walk(maps(s["items"]), []float64{1, 0, 0, 1, 0, 0})
	}
	return out, nil
}

func applyXf(xf []float64, p any) []any {
	q, ok := point(p)
	if !ok {
		return nil
	}
	return []any{xf[0]*q.X + xf[2]*q.Y + xf[4], xf[1]*q.X + xf[3]*q.Y + xf[5]}
}

func (d *DesignCraftSource) swatchColor(name string, tint float64) M {
	if name == "" || name == "[None]" {
		return nil
	}
	m, _ := d.Model()
	for _, s := range maps(m["swatches"]) {
		if str(s["name"]) != name {
			continue
		}
		c := rgba(hexColor(mp(s["value"])["color"]))
		if c == nil {
			return nil
		}
		t := numOr(tint, 1)
		if t < 0 {
			t = 0
		} else if t > 1 {
			t = 1
		}
		return M{"model": "rgb", "r": 1 - t*(1-c[0]), "g": 1 - t*(1-c[1]), "b": 1 - t*(1-c[2])}
	}
	return nil
}

// objects: the leaves under id in SVG-writer form (paths in spread coordinates).
func (d *DesignCraftSource) objects(id any, all map[string]dcItem) []M {
	e, ok := all[key(id)]
	if !ok {
		return nil
	}
	it, xf := e.item, e.xf
	c := mp(it["content"])
	if str(c["type"]) == "group" {
		var out []M
		for _, child := range maps(c["items"]) {
			out = append(out, d.objects(child["id"], all)...)
		}
		return out
	}
	var subs []any
	var xs, ys []float64
	for _, sub := range maps(mp(it["path"])["subpaths"]) {
		var anchors []any
		for _, a := range maps(sub["anchors"]) {
			o := M{}
			for _, k := range []string{"p", "in", "out"} {
				if p := applyXf(xf, a[k]); p != nil {
					o[k] = p
					if k == "p" {
						xs, ys = append(xs, p[0].(float64)), append(ys, p[1].(float64))
					}
				}
			}
			anchors = append(anchors, o)
		}
		subs = append(subs, M{"closed": boolOr(sub["closed"], false), "anchors": anchors})
	}
	if len(subs) == 0 {
		return nil
	}
	minmax := func(v []float64) (float64, float64) {
		lo, hi := 0.0, 0.0
		for i, x := range v {
			if i == 0 || x < lo {
				lo = x
			}
			if i == 0 || x > hi {
				hi = x
			}
		}
		return lo, hi
	}
	x0, x1 := minmax(xs)
	y0, y1 := minmax(ys)
	o := M{"path": M{"subpaths": subs}, "bounds": []any{x0, y0, x1, y1}, "opacity": numOr(it["opacity"], 1)}
	fill, stroke := mp(it["fill"]), mp(it["stroke"])
	if col := d.swatchColor(str(fill["swatch"]), numOr(fill["tint"], 1)); col != nil {
		o["fills"] = []any{M{"type": "solid", "color": col}}
	}
	if col := d.swatchColor(str(stroke["swatch"]), numOr(stroke["tint"], 1)); col != nil {
		o["strokes"] = []any{M{"paint": M{"type": "solid", "color": col}, "width": numOr(stroke["weight"], 1),
			"join": or(str(stroke["join"]), "miter"), "cap": or(str(stroke["cap"]), "butt"), "miterLimit": numOr(stroke["miterLimit"], 4)}}
	}
	if n := str(it["name"]); n != "" {
		o["name"] = n
	}
	return []M{o}
}

func (d *DesignCraftSource) Selection() ([]any, error) {
	d.model = nil
	in, err := d.inspect()
	return arr(mp(in["selection"])["items"]), err
}
func (d *DesignCraftSource) SetSelection(ids []any) { d.call("selection.set", M{"ids": ids}) }

func (d *DesignCraftSource) Bounds(ids []any) (*Rect, error) {
	all, err := d.items()
	if err != nil {
		return nil, err
	}
	var rs []*Rect
	for _, id := range ids {
		for _, o := range d.objects(id, all) {
			rs = append(rs, rectOf(o["bounds"]))
		}
	}
	return union(rs), nil
}

func (d *DesignCraftSource) Boards() ([]Board, error) {
	in, err := d.inspect()
	var out []Board
	for _, s := range maps(in["spreads"]) {
		for _, p := range maps(s["pages"]) {
			if r := rectOf(p["bounds"]); r != nil {
				out = append(out, Board{*r, "Page " + str(p["name"])})
			}
		}
	}
	return out, err
}

func (d *DesignCraftSource) leaves(ids []any) ([]M, error) {
	all, err := d.items()
	if err != nil {
		return nil, err
	}
	var objs []M
	for _, id := range ids {
		objs = append(objs, d.objects(id, all)...)
	}
	return objs, nil
}

func (d *DesignCraftSource) SVG(ids []any) (string, error) {
	objs, err := d.leaves(ids)
	if err != nil {
		return "", err
	}
	if len(objs) == 0 {
		return "", oc("DesignCraft : la sélection n'a aucun tracé (les blocs de texte et les images ne passent pas).")
	}
	return svgFromObjects(objs), nil
}

func (d *DesignCraftSource) Name(id any) string {
	all, err := d.items()
	if err != nil {
		return ""
	}
	return str(all[key(id)].item["name"])
}

func (d *DesignCraftSource) Tree(ids []any) ([]SNode, error) {
	all, err := d.items()
	if err != nil {
		return nil, err
	}
	var conv func(id any) SNode
	conv = func(id any) SNode {
		it := all[key(id)].item
		c := mp(it["content"])
		isGroup := str(c["type"]) == "group"
		var kids []SNode
		if isGroup {
			for _, ch := range maps(c["items"]) {
				kids = append(kids, conv(ch["id"]))
			}
		}
		var rs []*Rect
		for _, o := range d.objects(id, all) {
			rs = append(rs, rectOf(o["bounds"]))
		}
		return SNode{id, str(it["name"]), isGroup && len(kids) > 0, union(rs), kids}
	}
	var out []SNode
	for _, id := range ids {
		out = append(out, conv(id))
	}
	return out, nil
}

func (d *DesignCraftSource) Guides() ([]Guide, error) {
	r, err := d.call("guide.list", nil)
	var out []Guide
	for _, g := range maps(r) {
		out = append(out, Guide{strings.HasPrefix(strings.ToLower(str(g["orientation"])), "v"), numOr(g["position"], 0)})
	}
	return out, err
}

func (d *DesignCraftSource) Swatches() ([]Swatch, error) {
	m, err := d.Model()
	var out []Swatch
	for _, s := range maps(m["swatches"]) {
		v := mp(s["value"])
		n := str(s["name"])
		if str(v["kind"]) == "color" && n != "" && !strings.HasPrefix(n, "[") {
			out = append(out, Swatch{n, hexColor(v["color"])})
		}
	}
	return out, err
}

// Raster: DesignCraft exports pages only, so the selection's shapes are drawn into a PNG here.
func (d *DesignCraftSource) Raster(ids []any, path string) error {
	objs, err := d.leaves(ids)
	if err != nil {
		return err
	}
	if len(objs) == 0 {
		return oc("Rastérisation impossible : aucun tracé.")
	}
	return rasterizeObjects(objs, exportScale(), path)
}

func (d *DesignCraftSource) ExportPDF(path string) (string, error) {
	if _, err := d.call("file.exportPdf", M{"path": path}); err != nil {
		return "", err
	}
	in, _ := d.inspect()
	return or(str(in["title"]), "DesignCraft"), nil
}

func (d *DesignCraftSource) UpdateSource(id any) (UpdateSource, error) {
	all, err := d.items()
	var u UpdateSource
	if err != nil {
		return u, err
	}
	objs := d.objects(id, all)
	if len(objs) == 0 {
		return u, nil
	}
	o := objs[0]
	u.Path = pathValue(M{"kind": M{"path": o["path"]}})
	if f := maps(o["fills"]); len(f) > 0 {
		u.Fill = rgba(hexColor(f[0]["color"]))
	}
	if s := maps(o["strokes"]); len(s) > 0 {
		u.Stroke = rgba(hexColor(mp(s[0]["paint"])["color"]))
		if w, ok := num(s[0]["width"]); ok {
			u.StrokeWidth = &w
		}
	}
	if b, _ := d.Bounds([]any{id}); b != nil {
		u.Size = []float64{b.W, b.H}
	}
	return u, nil
}
