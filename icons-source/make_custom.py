#!/usr/bin/env python3
"""Turns the user's SVG icon files into custom/<id>.svg (absolute M/L/C/Z paths, centred and
scaled in the 37.835 box build_icons.py reads). Each entry: source file, path indices, id."""
import re

SETS = [
    ("user-icons-2.svg", {"vcpush": [0, 2], "vcrasterize": [3, 8], "vcupdate": [4, 5], "pull": [6, 7], "guides": [1]}),
    ("user-icon-ecupdate.svg", {"ecupdate": [0, 1]}),
]
SIZE, FIT = 37.835, 31.0

def tokens(d): return re.findall(r'[A-Za-z]|-?(?:\d+\.?\d*|\.\d+)', d)

def to_abs(d):
    t = tokens(d); i = 0; cmd = None; x = y = sx = sy = 0; lc = None; out = []
    def num():
        nonlocal i; v = float(t[i]); i += 1; return v
    while i < len(t):
        if re.match(r'[A-Za-z]', t[i]): cmd = t[i]; i += 1
        rel = cmd.islower(); C = cmd.upper()
        if C == 'Z': out.append(('Z', [])); x, y = sx, sy; lc = None; continue
        if C in 'ML':
            nx, ny = num(), num()
            if rel: nx += x; ny += y
            x, y = nx, ny
            if C == 'M': sx, sy = x, y; cmd = 'l' if rel else 'L'
            out.append((C, [x, y])); lc = None; continue
        if C == 'H': v = num(); x = x + v if rel else v; out.append(('L', [x, y])); lc = None; continue
        if C == 'V': v = num(); y = y + v if rel else v; out.append(('L', [x, y])); lc = None; continue
        if C == 'C':
            a = [num() for _ in range(6)]
            if rel: a = [a[0]+x, a[1]+y, a[2]+x, a[3]+y, a[4]+x, a[5]+y]
            out.append(('C', a)); lc = (a[2], a[3]); x, y = a[4], a[5]; continue
        if C == 'S':
            a = [num() for _ in range(4)]
            if rel: a = [a[0]+x, a[1]+y, a[2]+x, a[3]+y]
            c1 = (2*x - lc[0], 2*y - lc[1]) if lc else (x, y)
            out.append(('C', [c1[0], c1[1]] + a)); lc = (a[0], a[1]); x, y = a[2], a[3]; continue
        raise SystemExit("unsupported path command " + cmd)
    return out

tile = '<path d="M0 0L37.835 0L37.835 37.835L0 37.835Z" fill="#222"/>'
for src, groups in SETS:
    paths = [to_abs(d) for d in re.findall(r'<path d="([^"]+)"', open(src).read())]
    for name, idx in groups.items():
        pts = [v for k in idx for c, a in paths[k] for v in zip(a[0::2], a[1::2])]
        x0, y0 = min(p[0] for p in pts), min(p[1] for p in pts)
        x1, y1 = max(p[0] for p in pts), max(p[1] for p in pts)
        sc = FIT / max(x1 - x0, y1 - y0)
        ox, oy = (SIZE - (x1 - x0) * sc) / 2 - x0 * sc, (SIZE - (y1 - y0) * sc) / 2 - y0 * sc
        def seg(c, a):
            return c + ' '.join(f'{a[j]*sc+ox:.3f} {a[j+1]*sc+oy:.3f}' for j in range(0, len(a), 2))
        body = [f'<path d="{"".join(seg(c, a) for c, a in paths[k])}" fill="#000"/>' for k in idx]
        open(f'custom/{name}.svg', 'w').write(f'<svg xmlns="http://www.w3.org/2000/svg" width="{SIZE}" height="{SIZE}" viewBox="0 0 {SIZE} {SIZE}">\n{tile}\n' + "\n".join(body) + '\n</svg>\n')
        print(name)
