#!/usr/bin/env python3
"""From svg/iconN.svg (pdf2svg output): glyph-only SVGs per action, a JS table of polygons
for the EffectCraft panel, and a tile sheet for the VectorCraft/DesignCraft libraries."""
import re, json, os

MAP = {8: "push", 2: "rasterize", 3: "update", 4: "importdoc", 5: "newcomp", 6: "guides", 7: "swatches", 1: "setup"}
SIZE = 37.835

def parse(d):
    toks = re.findall(r'[MLCZ]|-?\d+\.?\d*', d)
    subs, cur, i, last = [], None, 0, (0, 0)
    while i < len(toks):
        t = toks[i]; i += 1
        if t == 'M':
            cur = {"closed": False, "pts": []}; subs.append(cur)
            last = (float(toks[i]), float(toks[i+1])); i += 2; cur["pts"].append(last)
        elif t == 'L':
            last = (float(toks[i]), float(toks[i+1])); i += 2; cur["pts"].append(last)
        elif t == 'C':
            p = [float(x) for x in toks[i:i+6]]; i += 6
            p0, p1, p2, p3 = last, (p[0], p[1]), (p[2], p[3]), (p[4], p[5])
            for k in range(1, 9):
                u = k / 8; a = (1-u)**3; b = 3*(1-u)**2*u; c = 3*(1-u)*u*u; e = u**3
                cur["pts"].append((a*p0[0]+b*p1[0]+c*p2[0]+e*p3[0], a*p0[1]+b*p1[1]+c*p2[1]+e*p3[1]))
            last = p3
        elif t == 'Z':
            cur["closed"] = True
    return subs

# The second set (custom/<id>.svg, drawn for Overcraft in the same 37.835 box) replaces or adds
# glyphs: vcpush / vcrasterize / vcupdate (the design apps' panels), pull (EffectCraft's import
# from the design app) and guides.
CUSTOM = ["vcpush", "vcrasterize", "vcupdate", "pull", "guides", "ecupdate"]
SOURCES = [(action, f"svg/icon{n}.svg") for n, action in MAP.items() if action not in CUSTOM]
SOURCES += [(action, f"custom/{action}.svg") for action in CUSTOM]

os.makedirs("glyphs", exist_ok=True)
table = {}
for action, src in SOURCES:
    elems = re.findall(r'<path d="([^"]+)" fill="([^"]+)"(?: fill-rule="[^"]+")?(?: stroke="[^"]+" stroke-width="([^"]+)")?', open(src).read())[1:]  # [0]: tile
    body = []
    for d, fill, sw in elems:
        if sw:
            body.append(f'<path d="{d}" fill="none" stroke="#ffffff" stroke-width="{sw}" stroke-linecap="round" stroke-linejoin="round"/>')
        else:
            body.append(f'<path d="{d}" fill="#ffffff" fill-rule="evenodd"/>')
    open(f"glyphs/{action}.svg", "w").write(
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{SIZE}" height="{SIZE}" viewBox="0 0 {SIZE} {SIZE}">\n' + "\n".join(body) + "\n</svg>\n")
    polys, strokes = [], []
    for d, fill, sw in elems:
        for sub in parse(d):
            flat = [round(v / SIZE, 4) for pt in sub["pts"] for v in pt]
            if sw:
                strokes.append({"w": round(float(sw) / SIZE, 4), "closed": sub["closed"], "pts": flat})
            else:
                polys.append(flat)
    # ScriptUI fills without even-odd: a filled polygon's nesting level decides fill or hole.
    def inside(pt, poly):
        x, y, c = pt[0], pt[1], False
        k = len(poly) // 2
        for a in range(k):
            x1, y1, x2, y2 = poly[2*a], poly[2*a+1], poly[2*((a+1) % k)], poly[2*((a+1) % k)+1]
            if (y1 > y) != (y2 > y) and x < (x2 - x1) * (y - y1) / (y2 - y1 + 1e-12) + x1:
                c = not c
        return c
    depth = [sum(1 for j in range(len(polys)) if j != i and inside((p[0], p[1]), polys[j])) for i, p in enumerate(polys)]
    levels = [[p for p, d in zip(polys, depth) if d == level] for level in range(max(depth) + 1)] if polys else []
    table[action] = {"levels": levels, "strokes": strokes}
open("glyphs/icons.js", "w").write("var Overcraft_ICONS = " + json.dumps(table, separators=(",", ":")) + ";\n")
print({k: ([len(l) for l in v["levels"]], len(v["strokes"])) for k, v in table.items()}, os.path.getsize("glyphs/icons.js"), "bytes")
