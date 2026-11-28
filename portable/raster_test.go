package main

import (
	"image/png"
	"os"
	"path/filepath"
	"testing"
)

// A filled square, a stroked circle (beziers) and an even-odd ring: the PNG has the right
// size and colours where expected. OVERCRAFT_RASTER_OUT keeps the picture for a look.
func TestRasterizeObjects(t *testing.T) {
	k := 0.5523 * 50
	circle := M{"subpaths": []any{M{"closed": true, "anchors": []any{
		M{"p": []any{150.0, 50.0}, "in": []any{150.0 - k, 50.0}, "out": []any{150.0 + k, 50.0}},
		M{"p": []any{200.0, 100.0}, "in": []any{200.0, 100.0 - k}, "out": []any{200.0, 100.0 + k}},
		M{"p": []any{150.0, 150.0}, "in": []any{150.0 + k, 150.0}, "out": []any{150.0 - k, 150.0}},
		M{"p": []any{100.0, 100.0}, "in": []any{100.0, 100.0 + k}, "out": []any{100.0, 100.0 - k}},
	}}}}
	sq := func(x, y, s float64) M {
		return M{"closed": true, "anchors": []any{M{"p": []any{x, y}}, M{"p": []any{x + s, y}}, M{"p": []any{x + s, y + s}}, M{"p": []any{x, y + s}}}}
	}
	red := M{"type": "solid", "color": M{"model": "rgb", "r": 1.0, "g": 0.0, "b": 0.0}}
	blue := M{"type": "solid", "color": M{"model": "rgb", "r": 0.0, "g": 0.0, "b": 1.0}}
	objs := []M{
		{"path": M{"subpaths": []any{sq(0, 0, 80)}}, "bounds": []any{0.0, 0.0, 80.0, 80.0}, "fills": []any{red}},
		{"path": circle, "bounds": []any{100.0, 50.0, 200.0, 150.0}, "fills": []any{blue},
			"strokes": []any{M{"paint": red, "width": 10.0}}},
		{"path": M{"subpaths": []any{sq(0, 100, 80), sq(20, 120, 40)}}, "bounds": []any{0.0, 100.0, 80.0, 180.0},
			"fills": []any{blue}, "fillRule": "evenodd"},
	}
	out := os.Getenv("OVERCRAFT_RASTER_OUT")
	if out == "" {
		out = filepath.Join(t.TempDir(), "r.png")
	}
	if err := rasterizeObjects(objs, 2, out); err != nil {
		t.Fatal(err)
	}
	f, _ := os.Open(out)
	defer f.Close()
	img, err := png.Decode(f)
	if err != nil {
		t.Fatal(err)
	}
	b := img.Bounds()
	if b.Dx() != 410 || b.Dy() != 360 { // 205×2 by 180×2: bounds, the circle widened by half its stroke
		t.Fatalf("size %v", b)
	}
	at := func(x, y float64) (uint32, uint32, uint32, uint32) { return img.At(int(x*2), int(y*2)).RGBA() }
	if r, g, bl, a := at(40, 40); r>>8 != 255 || g != 0 || bl != 0 || a>>8 != 255 {
		t.Errorf("square not red: %d %d %d %d", r, g, bl, a)
	}
	if _, _, bl, _ := at(150, 100); bl>>8 != 255 {
		t.Errorf("circle not blue")
	}
	if r, _, _, _ := at(150, 50); r>>8 < 200 {
		t.Errorf("stroke not red at the top of the circle")
	}
	if _, _, _, a := at(40, 140); a != 0 {
		t.Errorf("even-odd hole is filled")
	}
	if _, _, bl, _ := at(10, 140); bl>>8 != 255 {
		t.Errorf("ring not blue")
	}
}
