// raster.go: draws shapes (VectorCraft path form) into a PNG, for DesignCraft's "Rasterize"
// (DesignCraft exports whole pages only; the Mac app draws the SVG with macOS). Fills (nonzero or
// even-odd), strokes (round joins), solid colours, gradients as their average colour, opacity;
// 4×4 samples per pixel.
package main

import (
	"image"
	"image/color"
	"image/png"
	"math"
	"os"
	"sort"
	"strings"
)

type poly []Point

const ss = 4 // samples per pixel, each way

// flatten turns a VectorCraft-form path into polygons, through f.
func flatten(path any, f func(Point) Point) ([]poly, []bool) {
	var out []poly
	var closed []bool
	for _, sub := range maps(mp(path)["subpaths"]) {
		anchors := maps(sub["anchors"])
		if len(anchors) == 0 {
			continue
		}
		var pl poly
		p0, ok := point(anchors[0]["p"])
		if !ok {
			continue
		}
		pl = append(pl, f(p0))
		seg := func(a, b M) {
			pa, _ := point(a["p"])
			pb, _ := point(b["p"])
			c1, h1 := point(a["out"])
			c2, h2 := point(b["in"])
			if !h1 && !h2 {
				pl = append(pl, f(pb))
				return
			}
			if !h1 {
				c1 = pa
			}
			if !h2 {
				c2 = pb
			}
			for i := 1; i <= 16; i++ {
				t := float64(i) / 16
				u := 1 - t
				x := u*u*u*pa.X + 3*u*u*t*c1.X + 3*u*t*t*c2.X + t*t*t*pb.X
				y := u*u*u*pa.Y + 3*u*u*t*c1.Y + 3*u*t*t*c2.Y + t*t*t*pb.Y
				pl = append(pl, f(Point{x, y}))
			}
		}
		for k := 1; k < len(anchors); k++ {
			seg(anchors[k-1], anchors[k])
		}
		isClosed := sub["closed"] == true
		if isClosed && len(anchors) > 1 {
			seg(anchors[len(anchors)-1], anchors[0])
		}
		out = append(out, pl)
		closed = append(closed, isClosed)
	}
	return out, closed
}

// coverage fills polygons (nonzero or even-odd) into a w×h mask of 0..1.
func coverage(polys []poly, evenOdd bool, w, h int) []float64 {
	mask := make([]float64, w*h)
	minY, maxY := math.Inf(1), math.Inf(-1)
	for _, p := range polys {
		for _, q := range p {
			minY, maxY = math.Min(minY, q.Y), math.Max(maxY, q.Y)
		}
	}
	y0, y1 := int(math.Max(0, math.Floor(minY*ss))), int(math.Min(float64(h*ss), math.Ceil(maxY*ss)))
	type cross struct {
		x   float64
		dir int
	}
	for sy := y0; sy < y1; sy++ {
		y := (float64(sy) + 0.5) / ss
		var xs []cross
		for _, p := range polys {
			n := len(p)
			for i := 0; i < n; i++ {
				a, b := p[i], p[(i+1)%n]
				if (a.Y <= y) == (b.Y <= y) {
					continue
				}
				x := a.X + (y-a.Y)/(b.Y-a.Y)*(b.X-a.X)
				d := 1
				if b.Y < a.Y {
					d = -1
				}
				xs = append(xs, cross{x, d})
			}
		}
		sort.Slice(xs, func(i, j int) bool { return xs[i].x < xs[j].x })
		wind := 0
		for i := 0; i+1 < len(xs); i++ {
			if evenOdd {
				wind ^= 1
			} else {
				wind += xs[i].dir
			}
			if wind == 0 {
				continue
			}
			// span xs[i].x → xs[i+1].x on this sub-row, with sub-sample precision
			a, b := xs[i].x*ss, xs[i+1].x*ss
			for sx := int(math.Max(0, math.Floor(a))); sx < int(math.Min(float64(w*ss), math.Ceil(b))); sx++ {
				c := (float64(sx) + 0.5)
				if c >= a && c < b {
					mask[(sy/ss)*w+sx/ss] += 1.0 / (ss * ss)
				}
			}
		}
	}
	return mask
}

// strokePolys: quads along each segment and round joins, as separate pieces to unite.
func strokePolys(polys []poly, closed []bool, width float64) []poly {
	var out []poly
	r := width / 2
	circle := func(c Point) poly {
		var p poly
		for i := 0; i < 16; i++ {
			a := float64(i) / 16 * 2 * math.Pi
			p = append(p, Point{c.X + r*math.Cos(a), c.Y + r*math.Sin(a)})
		}
		return p
	}
	for k, pl := range polys {
		n := len(pl)
		last := n - 1
		if closed[k] {
			last = n
		}
		for i := 0; i < last; i++ {
			a, b := pl[i], pl[(i+1)%n]
			dx, dy := b.X-a.X, b.Y-a.Y
			l := math.Hypot(dx, dy)
			if l == 0 {
				continue
			}
			nx, ny := -dy/l*r, dx/l*r
			out = append(out, poly{{a.X + nx, a.Y + ny}, {b.X + nx, b.Y + ny}, {b.X - nx, b.Y - ny}, {a.X - nx, a.Y - ny}})
		}
		for _, q := range pl {
			out = append(out, circle(q))
		}
	}
	return out
}

func paintColor(p M) (color.NRGBA, bool) {
	var hex string
	switch str(p["type"]) {
	case "solid":
		hex = hexColor(p["color"])
	case "gradient":
		stops := maps(mp(p["gradient"])["stops"])
		if len(stops) == 0 {
			return color.NRGBA{}, false
		}
		var r, g, b float64
		for _, s := range stops {
			c := rgba(hexColor(s["color"]))
			r, g, b = r+c[0], g+c[1], b+c[2]
		}
		n := float64(len(stops))
		return color.NRGBA{uint8(r / n * 255), uint8(g / n * 255), uint8(b / n * 255), 255}, true
	default:
		hex = "#808080"
	}
	c := rgba(hex)
	if c == nil {
		return color.NRGBA{}, false
	}
	return color.NRGBA{uint8(c[0]*255 + 0.5), uint8(c[1]*255 + 0.5), uint8(c[2]*255 + 0.5), 255}, true
}

func rasterizeObjects(objs []M, scale float64, out string) error {
	minX, minY, maxX, maxY := math.Inf(1), math.Inf(1), math.Inf(-1), math.Inf(-1)
	for _, o := range objs {
		if b := floats(o["bounds"]); len(b) == 4 {
			pad := strokePad(o)
			minX, minY = math.Min(minX, b[0]-pad), math.Min(minY, b[1]-pad)
			maxX, maxY = math.Max(maxX, b[2]+pad), math.Max(maxY, b[3]+pad)
		}
	}
	if math.IsInf(minX, 0) {
		return oc("Rastérisation impossible : formes sans limites.")
	}
	w, h := int(math.Ceil((maxX-minX)*scale)), int(math.Ceil((maxY-minY)*scale))
	if w < 1 || h < 1 || w*h > 64e6 {
		return oc("Rastérisation impossible : taille %d×%d.", w, h)
	}
	acc := make([]float64, w*h*4) // premultiplied RGBA, 0..1
	over := func(mask []float64, c color.NRGBA, op float64) {
		cr, cg, cb := float64(c.R)/255, float64(c.G)/255, float64(c.B)/255
		for i, m := range mask {
			a := math.Min(m, 1) * op
			if a <= 0 {
				continue
			}
			j := i * 4
			acc[j] = cr*a + acc[j]*(1-a)
			acc[j+1] = cg*a + acc[j+1]*(1-a)
			acc[j+2] = cb*a + acc[j+2]*(1-a)
			acc[j+3] = a + acc[j+3]*(1-a)
		}
	}
	tf := func(p Point) Point { return Point{(p.X - minX) * scale, (p.Y - minY) * scale} }
	for _, o := range objs {
		polys, closed := flatten(o["path"], tf)
		op := numOr(o["opacity"], 1)
		if f := lastMap(o["fills"]); f != nil {
			if c, ok := paintColor(f); ok {
				over(coverage(polys, strings.ToLower(str(o["fillRule"])) == "evenodd", w, h), c, op)
			}
		}
		if s := lastMap(o["strokes"]); s != nil && s["paint"] != nil {
			if c, ok := paintColor(mp(s["paint"])); ok {
				// union of the stroke's pieces: the largest coverage of each pixel
				mask := make([]float64, w*h)
				for _, piece := range strokePolys(polys, closed, numOr(s["width"], 1)*scale) {
					for i, v := range coverage([]poly{piece}, false, w, h) {
						if v > mask[i] {
							mask[i] = v
						}
					}
				}
				over(mask, c, op)
			}
		}
	}
	img := image.NewNRGBA(image.Rect(0, 0, w, h))
	for i := 0; i < w*h; i++ {
		a := acc[i*4+3]
		if a <= 0 {
			continue
		}
		img.Pix[i*4] = uint8(math.Min(acc[i*4]/a, 1)*255 + 0.5)
		img.Pix[i*4+1] = uint8(math.Min(acc[i*4+1]/a, 1)*255 + 0.5)
		img.Pix[i*4+2] = uint8(math.Min(acc[i*4+2]/a, 1)*255 + 0.5)
		img.Pix[i*4+3] = uint8(math.Min(a, 1)*255 + 0.5)
	}
	f, err := os.Create(out)
	if err != nil {
		return err
	}
	defer f.Close()
	return png.Encode(f, img)
}
