// svgwriter.go: SVG from objects in VectorCraft's form (the plug-in's cache, DesignCraft's
// document). With a control port, the apps' own SVG exporters are used instead.
package main

import (
	"fmt"
	"math"
	"strings"
)

func svgFromObjects(objects []M) string {
	minX, minY, maxX, maxY := math.Inf(1), math.Inf(1), math.Inf(-1), math.Inf(-1)
	for _, o := range objects {
		b := arr(o["bounds"])
		if len(b) != 4 {
			continue
		}
		x0, ok1 := num(b[0])
		y0, ok2 := num(b[1])
		x1, ok3 := num(b[2])
		y1, ok4 := num(b[3])
		if ok1 && ok2 && ok3 && ok4 {
			pad := strokePad(o)
			minX, minY = math.Min(minX, x0-pad), math.Min(minY, y0-pad)
			maxX, maxY = math.Max(maxX, x1+pad), math.Max(maxY, y1+pad)
		}
	}
	if math.IsInf(minX, 0) {
		minX, minY, maxX, maxY = 0, 0, 100, 100
	}
	w, h := maxX-minX, maxY-minY
	var defs, body []string
	for i, o := range objects {
		d := pathData(o["path"], -minX, -minY)
		if d == "" {
			continue
		}
		attrs := []string{`d="` + d + `"`}
		if n := str(o["name"]); n != "" && !strings.HasPrefix(n, "<") {
			attrs = append(attrs, `id="`+xmlEsc(n)+`"`)
		}
		if f := lastMap(o["fills"]); f != nil {
			attrs = append(attrs, `fill="`+paint(f, fmt.Sprintf("f%d", i), &defs)+`"`)
		} else {
			attrs = append(attrs, `fill="none"`)
		}
		if strings.ToLower(str(o["fillRule"])) == "evenodd" {
			attrs = append(attrs, `fill-rule="evenodd"`)
		}
		if s := lastMap(o["strokes"]); s != nil && s["paint"] != nil {
			attrs = append(attrs, `stroke="`+paint(mp(s["paint"]), fmt.Sprintf("s%d", i), &defs)+`"`,
				`stroke-width="`+fmtNum(numOr(s["width"], 1))+`"`)
			if j := str(s["join"]); j != "" {
				attrs = append(attrs, `stroke-linejoin="`+j+`"`)
			}
			if c := str(s["cap"]); c != "" {
				attrs = append(attrs, `stroke-linecap="`+c+`"`)
			}
			if m, ok := num(s["miterLimit"]); ok {
				attrs = append(attrs, `stroke-miterlimit="`+fmtNum(m)+`"`)
			}
		}
		if op, ok := num(o["opacity"]); ok && op < 1 {
			attrs = append(attrs, `opacity="`+fmtNum(op)+`"`)
		}
		body = append(body, "  <path "+strings.Join(attrs, " ")+"/>")
	}
	out := "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
	out += fmt.Sprintf("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%s\" height=\"%s\" viewBox=\"0 0 %s %s\">\n", fmtNum(w), fmtNum(h), fmtNum(w), fmtNum(h))
	if len(defs) > 0 {
		out += "  <defs>\n" + strings.Join(defs, "\n") + "\n  </defs>\n"
	}
	return out + strings.Join(body, "\n") + "\n</svg>\n"
}

func lastMap(v any) M {
	a := arr(v)
	for i := len(a) - 1; i >= 0; i-- {
		if m, ok := a[i].(map[string]any); ok {
			return m
		}
	}
	return nil
}

func strokePad(o M) float64 {
	w := 0.0
	for _, s := range maps(o["strokes"]) {
		w = math.Max(w, numOr(s["width"], 0))
	}
	return w / 2
}

func point(v any) (Point, bool) {
	a := arr(v)
	if len(a) < 2 {
		return Point{}, false
	}
	x, ok1 := num(a[0])
	y, ok2 := num(a[1])
	return Point{x, y}, ok1 && ok2
}

// pathData: VectorCraft path form {subpaths: [{closed, anchors: [{p, in?, out?}]}]}.
func pathData(path any, dx, dy float64) string {
	var d strings.Builder
	pt := func(q Point) string { return fmtNum(q.X+dx) + "," + fmtNum(q.Y+dy) }
	for _, sub := range maps(mp(path)["subpaths"]) {
		anchors := maps(sub["anchors"])
		if len(anchors) == 0 {
			continue
		}
		p0, ok := point(anchors[0]["p"])
		if !ok {
			continue
		}
		d.WriteString("M" + pt(p0))
		seg := func(a, b M) {
			pa, ok1 := point(a["p"])
			pb, ok2 := point(b["p"])
			if !ok1 || !ok2 {
				return
			}
			c1, h1 := point(a["out"])
			c2, h2 := point(b["in"])
			if !h1 && !h2 {
				d.WriteString("L" + pt(pb))
				return
			}
			if !h1 {
				c1 = pa
			}
			if !h2 {
				c2 = pb
			}
			d.WriteString("C" + pt(c1) + " " + pt(c2) + " " + pt(pb))
		}
		for k := 1; k < len(anchors); k++ {
			seg(anchors[k-1], anchors[k])
		}
		if sub["closed"] == true {
			if len(anchors) > 1 {
				seg(anchors[len(anchors)-1], anchors[0])
			}
			d.WriteString("Z")
		}
	}
	return d.String()
}

func paint(p M, id string, defs *[]string) string {
	switch str(p["type"]) {
	case "solid":
		return hexColor(p["color"])
	case "gradient":
		g := mp(p["gradient"])
		if len(g) == 0 {
			return "none"
		}
		var stops []string
		for _, s := range maps(g["stops"]) {
			stops = append(stops, fmt.Sprintf(`      <stop offset="%s" stop-color="%s" stop-opacity="%s"/>`,
				fmtNum(numOr(s["offset"], 0)), hexColor(s["color"]), fmtNum(numOr(s["opacity"], 1))))
		}
		st := strings.Join(stops, "\n")
		if str(g["kind"]) == "Radial" {
			*defs = append(*defs, fmt.Sprintf("    <radialGradient id=\"%s\">\n%s\n    </radialGradient>", id, st))
		} else {
			a := numOr(p["angle"], 0) * math.Pi / 180
			*defs = append(*defs, fmt.Sprintf("    <linearGradient id=\"%s\" x1=\"%s\" y1=\"%s\" x2=\"%s\" y2=\"%s\">\n%s\n    </linearGradient>",
				id, fmtNum(0.5-math.Cos(a)/2), fmtNum(0.5+math.Sin(a)/2), fmtNum(0.5+math.Cos(a)/2), fmtNum(0.5-math.Sin(a)/2), st))
		}
		return "url(#" + id + ")"
	}
	return "#808080" // patterns: no SVG equivalent here
}

func hexColor(color any) string {
	c := mp(color)
	if len(c) == 0 {
		return "#000000"
	}
	var r, g, b float64
	switch str(c["model"]) {
	case "rgb":
		r, g, b = numOr(c["r"], 0), numOr(c["g"], 0), numOr(c["b"], 0)
	case "gray":
		r = 1 - numOr(c["k"], 0)
		g, b = r, r
	case "cmyk":
		k := numOr(c["k"], 0)
		r, g, b = (1-numOr(c["c"], 0))*(1-k), (1-numOr(c["m"], 0))*(1-k), (1-numOr(c["y"], 0))*(1-k)
	case "lab":
		r, g, b = labToRGB(numOr(c["l"], 0), numOr(c["a"], 0), numOr(c["b"], 0))
	}
	h := func(v float64) string { return fmt.Sprintf("%02x", int(math.Round(math.Min(math.Max(v, 0), 1)*255))) }
	return "#" + h(r) + h(g) + h(b)
}

func labToRGB(l, a, bb float64) (float64, float64, float64) {
	fy := (l + 16) / 116
	fx, fz := fy+a/500, fy-bb/200
	f := func(t float64) float64 {
		if t*t*t > 0.008856 {
			return t * t * t
		}
		return (t - 16.0/116) / 7.787
	}
	x, y, z := 0.95047*f(fx), f(fy), 1.08883*f(fz)
	g := func(c float64) float64 {
		if c <= 0.0031308 {
			return 12.92 * c
		}
		return 1.055*math.Pow(c, 1/2.4) - 0.055
	}
	return g(3.2406*x - 1.5372*y - 0.4986*z), g(-0.9689*x + 1.8758*y + 0.0415*z), g(0.0557*x - 0.2040*y + 1.0570*z)
}

// rgba: 0–1 from "#rrggbb" or "#rrggbbaa".
func rgba(hex string) []float64 {
	h := strings.TrimPrefix(strings.TrimSpace(hex), "#")
	if len(h) < 6 {
		return nil
	}
	var v uint32
	if _, err := fmt.Sscanf(h[:6], "%06x", &v); err != nil {
		return nil
	}
	a := 1.0
	if len(h) == 8 {
		var av uint32
		if _, err := fmt.Sscanf(h[6:], "%02x", &av); err == nil {
			a = float64(av) / 255
		}
	}
	return []float64{float64(v>>16&255) / 255, float64(v>>8&255) / 255, float64(v&255) / 255, a}
}
