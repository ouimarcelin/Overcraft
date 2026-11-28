"""Reads an SVG into plain shapes for Blender: no bpy here, so it can be tested on its own.

Each shape is one painted element (path, rect, circle, ellipse, polygon…) with:
  key      the id of the VectorCraft object it belongs to ("overcraft-<id>"), or None
  name     the element's own id, or its tag
  fill     (r, g, b, a) in 0..1, or None
  subpaths [{"closed": bool, "pts": [(x, y)…], "segs": [((x0,y0),(c1),(c2),(x1,y1))…]}]
           every segment a cubic Bézier, in SVG user units after all transforms
  rule     "nonzero" or "evenodd" (already applied: see fix_winding)

It deals with the SVG troubles Blender's own importer has: viewBox scale counted twice,
quadratic and arc segments, CSS classes, gradients (averaged to one colour), <use>, and
nonzero compound paths whose inner contours Blender would wrongly punch out as holes.
"""
import math
import re
import xml.etree.ElementTree as ET

NAMED = {
    "black": "#000000", "white": "#ffffff", "red": "#ff0000", "green": "#008000", "blue": "#0000ff",
    "yellow": "#ffff00", "gray": "#808080", "grey": "#808080", "orange": "#ffa500", "purple": "#800080",
    "currentcolor": "#000000",
}
NUM = re.compile(r"[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?")


def _local(tag):
    return tag.split("}", 1)[-1]


# --- colours ------------------------------------------------------------------------

def parse_color(v):
    if v is None:
        return None
    v = v.strip().lower()
    if v in ("none", "transparent", ""):
        return None
    v = NAMED.get(v, v)
    if v.startswith("#"):
        h = v[1:]
        if len(h) == 3:
            h = "".join(c * 2 for c in h)
        if len(h) >= 6:
            try:
                return tuple(int(h[i:i + 2], 16) / 255 for i in (0, 2, 4))
            except ValueError:
                return None
    m = re.match(r"rgba?\(([^)]*)\)", v)
    if m:
        parts = [p.strip() for p in m.group(1).split(",")]
        out = []
        for p in parts[:3]:
            out.append(float(p[:-1]) / 100 if p.endswith("%") else float(p) / 255)
        return tuple(out)
    return None


def _srgb_to_linear(c):
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def linear(rgb):
    """sRGB colour (as SVG gives it) to the linear values Blender's colour fields take."""
    return tuple(_srgb_to_linear(c) for c in rgb)


# --- transforms ---------------------------------------------------------------------

IDENT = (1.0, 0.0, 0.0, 1.0, 0.0, 0.0)


def mul(m, n):
    a, b, c, d, e, f = m
    g, h, i, j, k, l = n
    return (a * g + c * h, b * g + d * h, a * i + c * j, b * i + d * j, a * k + c * l + e, b * k + d * l + f)


def apply(m, p):
    return (m[0] * p[0] + m[2] * p[1] + m[4], m[1] * p[0] + m[3] * p[1] + m[5])


def parse_transform(s):
    m = IDENT
    if not s:
        return m
    for name, args in re.findall(r"(matrix|translate|scale|rotate|skewX|skewY)\s*\(([^)]*)\)", s):
        v = [float(x) for x in NUM.findall(args)]
        if name == "matrix" and len(v) == 6:
            t = tuple(v)
        elif name == "translate":
            t = (1, 0, 0, 1, v[0], v[1] if len(v) > 1 else 0)
        elif name == "scale":
            t = (v[0], 0, 0, v[1] if len(v) > 1 else v[0], 0, 0)
        elif name == "rotate":
            r = math.radians(v[0]); cs, sn = math.cos(r), math.sin(r)
            t = (cs, sn, -sn, cs, 0, 0)
            if len(v) == 3:
                t = mul(mul((1, 0, 0, 1, v[1], v[2]), t), (1, 0, 0, 1, -v[1], -v[2]))
        elif name == "skewX":
            t = (1, 0, math.tan(math.radians(v[0])), 1, 0, 0)
        elif name == "skewY":
            t = (1, math.tan(math.radians(v[0])), 0, 1, 0, 0)
        else:
            continue
        m = mul(m, t)
    return m


# --- path data ----------------------------------------------------------------------

def _arc_to_cubics(p0, rx, ry, phi, large, sweep, p1):
    """SVG elliptical arc as cubic Béziers (endpoint parameterisation, SVG spec F.6)."""
    if p0 == p1:
        return []
    if rx == 0 or ry == 0:
        return [(p0, p0, p1, p1)]
    rx, ry = abs(rx), abs(ry)
    cp, sp = math.cos(phi), math.sin(phi)
    dx, dy = (p0[0] - p1[0]) / 2, (p0[1] - p1[1]) / 2
    x1, y1 = cp * dx + sp * dy, -sp * dx + cp * dy
    lam = (x1 / rx) ** 2 + (y1 / ry) ** 2
    if lam > 1:
        s = math.sqrt(lam); rx *= s; ry *= s
    num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
    den = rx * rx * y1 * y1 + ry * ry * x1 * x1
    co = math.sqrt(max(0, num / den)) if den else 0
    if large == sweep:
        co = -co
    cx1, cy1 = co * rx * y1 / ry, -co * ry * x1 / rx
    cx = cp * cx1 - sp * cy1 + (p0[0] + p1[0]) / 2
    cy = sp * cx1 + cp * cy1 + (p0[1] + p1[1]) / 2

    def ang(u, v):
        a = math.atan2(u[0] * v[1] - u[1] * v[0], u[0] * v[0] + u[1] * v[1])
        return a
    t1 = ang((1, 0), ((x1 - cx1) / rx, (y1 - cy1) / ry))
    dt = ang(((x1 - cx1) / rx, (y1 - cy1) / ry), ((-x1 - cx1) / rx, (-y1 - cy1) / ry))
    if not sweep and dt > 0:
        dt -= 2 * math.pi
    elif sweep and dt < 0:
        dt += 2 * math.pi
    n = max(1, int(math.ceil(abs(dt) / (math.pi / 2) - 1e-9)))
    step = dt / n
    k = 4 / 3 * math.tan(step / 4)
    out, a = [], t1

    def pt(t):
        x, y = rx * math.cos(t), ry * math.sin(t)
        return (cp * x - sp * y + cx, sp * x + cp * y + cy)

    def dpt(t):
        x, y = -rx * math.sin(t), ry * math.cos(t)
        return (cp * x - sp * y, sp * x + cp * y)
    for _ in range(n):
        b = a + step
        pa, pb, da, db = pt(a), pt(b), dpt(a), dpt(b)
        out.append((pa, (pa[0] + k * da[0], pa[1] + k * da[1]), (pb[0] - k * db[0], pb[1] - k * db[1]), pb))
        a = b
    if out:   # exact ends
        s0 = out[0]; out[0] = (p0, s0[1], s0[2], s0[3])
        s1 = out[-1]; out[-1] = (s1[0], s1[1], s1[2], p1)
    return out


def parse_path(d):
    """Path data → subpaths of cubic segments (absolute, untransformed)."""
    toks = re.findall(r"[MmLlHhVvCcSsQqTtAaZz]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?", d or "")
    subs, cur = [], None
    x = y = sx = sy = 0.0
    lastc = lastq = None
    i, cmd = 0, None

    def nums(k):
        nonlocal i
        v = [float(t) for t in toks[i:i + k]]
        i += k
        return v

    def line(p0, p1):
        return (p0, (p0[0] + (p1[0] - p0[0]) / 3, p0[1] + (p1[1] - p0[1]) / 3),
                (p0[0] + 2 * (p1[0] - p0[0]) / 3, p0[1] + 2 * (p1[1] - p0[1]) / 3), p1)

    while i < len(toks):
        t = toks[i]
        if re.match(r"[A-Za-z]", t):
            cmd = t; i += 1
            if cmd in "Zz":
                if cur:
                    if (x, y) != (sx, sy):
                        cur["segs"].append(line((x, y), (sx, sy)))
                    cur["closed"] = True
                x, y = sx, sy
                cur = None
                lastc = lastq = None
                continue
        if cmd is None or i >= len(toks) or re.match(r"[A-Za-z]", toks[i]):
            if cmd in ("Z", "z"):
                continue
            i += 1 if cmd is None else 0
            if cmd is None:
                continue
        rel = cmd.islower(); C = cmd.upper()
        ox, oy = (x, y) if rel else (0.0, 0.0)
        if C == "M":
            px, py = nums(2)
            x, y = px + ox, py + oy; sx, sy = x, y
            cur = {"closed": False, "segs": [], "start": (x, y)}; subs.append(cur)
            cmd = "l" if rel else "L"; lastc = lastq = None
            continue
        if cur is None:   # drawing after Z without M: starts where the last subpath started
            cur = {"closed": False, "segs": [], "start": (x, y)}; subs.append(cur)
        if C == "L":
            px, py = nums(2); p1 = (px + ox, py + oy)
            cur["segs"].append(line((x, y), p1)); x, y = p1; lastc = lastq = None
        elif C == "H":
            (px,) = nums(1); p1 = (px + ox, y)
            cur["segs"].append(line((x, y), p1)); x, y = p1; lastc = lastq = None
        elif C == "V":
            (py,) = nums(1); p1 = (x, py + oy)
            cur["segs"].append(line((x, y), p1)); x, y = p1; lastc = lastq = None
        elif C == "C":
            a = nums(6)
            c1, c2, p1 = (a[0] + ox, a[1] + oy), (a[2] + ox, a[3] + oy), (a[4] + ox, a[5] + oy)
            cur["segs"].append(((x, y), c1, c2, p1)); lastc = c2; lastq = None; x, y = p1
        elif C == "S":
            a = nums(4)
            c1 = (2 * x - lastc[0], 2 * y - lastc[1]) if lastc else (x, y)
            c2, p1 = (a[0] + ox, a[1] + oy), (a[2] + ox, a[3] + oy)
            cur["segs"].append(((x, y), c1, c2, p1)); lastc = c2; lastq = None; x, y = p1
        elif C in "QT":
            if C == "Q":
                a = nums(4); q, p1 = (a[0] + ox, a[1] + oy), (a[2] + ox, a[3] + oy)
            else:
                a = nums(2); q = (2 * x - lastq[0], 2 * y - lastq[1]) if lastq else (x, y); p1 = (a[0] + ox, a[1] + oy)
            c1 = (x + 2 / 3 * (q[0] - x), y + 2 / 3 * (q[1] - y))
            c2 = (p1[0] + 2 / 3 * (q[0] - p1[0]), p1[1] + 2 / 3 * (q[1] - p1[1]))
            cur["segs"].append(((x, y), c1, c2, p1)); lastq = q; lastc = None; x, y = p1
        elif C == "A":
            a = nums(7); p1 = (a[5] + ox, a[6] + oy)
            cur["segs"].extend(_arc_to_cubics((x, y), a[0], a[1], math.radians(a[2]), int(a[3]) != 0, int(a[4]) != 0, p1))
            x, y = p1; lastc = lastq = None
        else:
            i += 1
    return [s for s in subs if s["segs"]]


def _ellipse(cx, cy, rx, ry):
    k = 0.5522847498
    p = [(cx + rx, cy), (cx, cy + ry), (cx - rx, cy), (cx, cy - ry)]
    h = [(0, ry * k), (-rx * k, 0), (0, -ry * k), (rx * k, 0)]
    segs = []
    for n in range(4):
        a, b = p[n], p[(n + 1) % 4]
        ha, hb = h[n], h[(n + 1) % 4]
        segs.append((a, (a[0] + ha[0], a[1] + ha[1]), (b[0] - hb[0], b[1] - hb[1]), b))
    return [{"closed": True, "segs": segs}]


def _poly(pts, closed):
    d = "M" + " L".join(f"{x} {y}" for x, y in pts) + (" Z" if closed else "")
    return parse_path(d)


def _rect(x, y, w, h, rx, ry):
    if rx <= 0 and ry <= 0:
        return _poly([(x, y), (x + w, y), (x + w, y + h), (x, y + h)], True)
    rx = min(rx or ry, w / 2); ry = min(ry or rx, h / 2)
    d = (f"M{x+rx} {y} H{x+w-rx} A{rx} {ry} 0 0 1 {x+w} {y+ry} V{y+h-ry} A{rx} {ry} 0 0 1 {x+w-rx} {y+h} "
         f"H{x+rx} A{rx} {ry} 0 0 1 {x} {y+h-ry} V{y+ry} A{rx} {ry} 0 0 1 {x+rx} {y} Z")
    return parse_path(d)


# --- fill rule ------------------------------------------------------------------------

def _flatten(sub, n=8):
    pts = []
    for p0, c1, c2, p1 in sub["segs"]:
        for k in range(n):
            t = k / n; u = 1 - t
            pts.append((u**3 * p0[0] + 3*u*u*t*c1[0] + 3*u*t*t*c2[0] + t**3 * p1[0],
                        u**3 * p0[1] + 3*u*u*t*c1[1] + 3*u*t*t*c2[1] + t**3 * p1[1]))
    return pts


def _area(pts):
    return sum(pts[i][0] * pts[(i + 1) % len(pts)][1] - pts[(i + 1) % len(pts)][0] * pts[i][1] for i in range(len(pts))) / 2


def _winding(p, poly):
    w = 0
    x, y = p
    for i in range(len(poly)):
        x1, y1 = poly[i]; x2, y2 = poly[(i + 1) % len(poly)]
        if y1 <= y < y2 or y2 <= y < y1:
            xi = x1 + (y - y1) * (x2 - x1) / (y2 - y1)
            if xi > x:
                w += 1 if y2 > y1 else -1
    return w


def fix_winding(subs, rule):
    """Blender fills a 2D curve even-odd: every contour inside another becomes a hole. Under
    SVG's nonzero rule, a contour wound like the one around it is no hole; such contours
    are dropped (the area stays filled, as in the design app)."""
    if rule == "evenodd" or len(subs) < 2:
        return subs
    polys = [_flatten(s) for s in subs]
    keep = []
    for i, poly in enumerate(polys):
        if len(poly) < 3 or abs(_area(poly)) < 1e-9:
            continue
        # a point just inside and just outside this contour, near the middle of its longest edge
        best = max(range(len(poly)), key=lambda k: (poly[(k+1) % len(poly)][0]-poly[k][0])**2 + (poly[(k+1) % len(poly)][1]-poly[k][1])**2)
        a, b = poly[best], poly[(best + 1) % len(poly)]
        mx, my = (a[0] + b[0]) / 2, (a[1] + b[1]) / 2
        ex, ey = b[0] - a[0], b[1] - a[1]
        L = math.hypot(ex, ey) or 1
        nx, ny = -ey / L, ex / L           # left normal
        eps = max(L * 1e-3, 1e-4)
        sgn = 1 if _area(poly) > 0 else -1  # left side is inside for counter-clockwise (in y-down: area>0)
        pin = (mx + nx * eps * sgn, my + ny * eps * sgn)
        pout = (mx - nx * eps * sgn, my - ny * eps * sgn)
        def filled(p):
            return sum(_winding(p, q) for q in polys) != 0
        if filled(pin) != filled(pout):
            keep.append(subs[i])
    return keep or subs


# --- document walk --------------------------------------------------------------------

def _style_map(el, css):
    st = {}
    for cls in (el.get("class") or "").split():
        st.update(css.get(cls, {}))
    for k in ("fill", "fill-opacity", "fill-rule", "opacity", "display", "visibility", "stroke", "stroke-width"):
        if el.get(k) is not None:
            st[k] = el.get(k)
    for part in (el.get("style") or "").split(";"):
        if ":" in part:
            k, v = part.split(":", 1); st[k.strip()] = v.strip()
    return st


def parse(svg_text):
    """→ {"shapes": [...], "size": (w, h), "warnings": [...]}"""
    root = ET.fromstring(svg_text)
    css = {}
    for el in root.iter():
        if _local(el.tag) == "style" and el.text:
            for sel, body in re.findall(r"([^{}]+)\{([^}]*)\}", el.text):
                props = {}
                for part in body.split(";"):
                    if ":" in part:
                        k, v = part.split(":", 1); props[k.strip()] = v.strip()
                for s in sel.split(","):
                    s = s.strip()
                    if s.startswith("."):
                        css.setdefault(s[1:], {}).update(props)
    ids = {el.get("id"): el for el in root.iter() if el.get("id")}

    def paint(value):
        """fill value → (r, g, b) or None; gradients give the average of their stops."""
        if value is None:
            return None
        m = re.match(r"url\(#([^)]+)\)", value.strip())
        if not m:
            return parse_color(value)
        g = ids.get(m.group(1)); stops = []
        seen = 0
        while g is not None and seen < 5:
            stops = [s for s in g if _local(s.tag) == "stop"]
            if stops:
                break
            href = g.get("{http://www.w3.org/1999/xlink}href") or g.get("href") or ""
            g = ids.get(href.lstrip("#")); seen += 1
        cols = []
        for s in stops:
            st = _style_map(s, css)
            c = parse_color(st.get("stop-color") or s.get("stop-color") or "#000")
            if c:
                cols.append(c)
        if not cols:
            return (0.5, 0.5, 0.5)
        return tuple(sum(c[k] for c in cols) / len(cols) for k in range(3))

    shapes, warnings = [], []
    counts = {"text": 0, "image": 0, "stroke": 0}

    def walk(el, m, inh, key):
        tag = _local(el.tag)
        if tag in ("defs", "clipPath", "mask", "symbol", "style", "title", "desc", "metadata", "linearGradient", "radialGradient", "pattern", "marker"):
            return
        st = dict(inh); own = _style_map(el, css)
        op = float(own.pop("opacity", 1) or 1)
        st.update(own); st["_opacity"] = inh.get("_opacity", 1.0) * op
        if st.get("display") == "none" or st.get("visibility") == "hidden":
            return
        m = mul(m, parse_transform(el.get("transform")))
        eid = el.get("id")
        if eid and eid.startswith("overcraft-") and key is None:
            key = eid
        if tag in ("svg", "g", "a", "switch"):
            if tag == "svg" and el is not root:
                m = mul(m, (1, 0, 0, 1, float(el.get("x", 0) or 0), float(el.get("y", 0) or 0)))
            for c in el:
                walk(c, m, st, key)
            return
        if tag == "use":
            ref = (el.get("{http://www.w3.org/1999/xlink}href") or el.get("href") or "").lstrip("#")
            tgt = ids.get(ref)
            if tgt is not None:
                m2 = mul(m, (1, 0, 0, 1, float(el.get("x", 0) or 0), float(el.get("y", 0) or 0)))
                if _local(tgt.tag) == "symbol":
                    for c in tgt:
                        walk(c, m2, st, key)
                else:
                    walk(tgt, m2, st, key)
            return
        if tag == "text":
            counts["text"] += 1; return
        if tag == "image":
            counts["image"] += 1; return
        f = lambda n, d=0.0: float(NUM.findall(el.get(n) or str(d))[0]) if NUM.findall(el.get(n) or str(d)) else d
        subs = []
        if tag == "path":
            subs = parse_path(el.get("d"))
        elif tag == "rect":
            subs = _rect(f("x"), f("y"), f("width"), f("height"), f("rx"), f("ry"))
        elif tag == "circle":
            subs = _ellipse(f("cx"), f("cy"), f("r"), f("r"))
        elif tag == "ellipse":
            subs = _ellipse(f("cx"), f("cy"), f("rx"), f("ry"))
        elif tag in ("polygon", "polyline"):
            v = [float(n) for n in NUM.findall(el.get("points") or "")]
            subs = _poly(list(zip(v[0::2], v[1::2])), True)
        elif tag == "line":
            subs = []
        else:
            return
        fill = paint(st.get("fill", "#000000"))
        if fill is None:
            if st.get("stroke") not in (None, "none"):
                counts["stroke"] += 1
            return
        if not subs:
            return
        alpha = float(st.get("fill-opacity", 1) or 1) * st["_opacity"]
        rule = st.get("fill-rule", "nonzero")
        out = []
        for s in subs:
            segs = [tuple(apply(m, p) for p in seg) for seg in s["segs"]]
            out.append({"closed": True, "segs": segs})
        out = fix_winding(out, rule)
        shapes.append({"key": key, "name": eid or tag, "fill": (fill[0], fill[1], fill[2], max(0.0, min(1.0, alpha))),
                       "subpaths": out})

    vb = [float(v) for v in NUM.findall(root.get("viewBox") or "")]
    m0 = IDENT
    if len(vb) == 4:
        m0 = (1, 0, 0, 1, -vb[0], -vb[1])   # viewBox origin only: sizes stay in user units (no double scale)
    walk(root, m0, {"fill": "#000000"}, None)
    if counts["text"]:
        warnings.append(f"{counts['text']} texte(s) non vectorisé(s) ignoré(s)")
    if counts["image"]:
        warnings.append(f"{counts['image']} image(s) ignorée(s)")
    if counts["stroke"]:
        warnings.append(f"{counts['stroke']} contour(s) sans remplissage ignoré(s)")
    size = (vb[2], vb[3]) if len(vb) == 4 else (float(NUM.findall(root.get("width") or "0")[0]), float(NUM.findall(root.get("height") or "0")[0]))
    return {"shapes": shapes, "size": size, "warnings": warnings}
