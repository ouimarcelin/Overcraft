#!/usr/bin/env python3
"""Builds Overcraft.vectorcraft, the symbol library behind the VectorCraft panel: one button,
Overlord-style, that opens or closes Overcraft's floating palette.

Needs VectorCraft running with its control port (7979). Opens icons.svg, makes a symbol
of each layer named "Overcraft · <action name>" (names must match Actions.all in
app/Sources/Actions.swift), saves them as the User Defined library "Overcraft", copies
the file here and closes the work document without saving."""
import json, os, shutil, socket

HERE = os.path.dirname(os.path.abspath(__file__))
ORDER = [("palette", "Panneau flottant")]   # Engine.paletteSymbol

def call(method, params=None):
    s = socket.create_connection(("127.0.0.1", 7979), timeout=60)
    s.sendall((json.dumps({"id": 1, "method": method, "params": params or {}}) + "\n").encode())
    buf = b""
    while not buf.endswith(b"\n"):
        chunk = s.recv(1 << 20)
        if not chunk: break
        buf += chunk
    s.close()
    r = json.loads(buf)
    if not r.get("ok"): raise SystemExit(f"{method}: {r.get('error')}")
    return r.get("result")

vc = lambda cmd, p=None: call("engine.execute", {"command": cmd, "params": p or {}})

vc("document.open", {"path": os.path.join(HERE, "icons.svg")})
layers = {l["name"]: sorted(c["id"] for c in l.get("children", []))   # ids in SVG order = paint order
          for l in vc("document.inspect", {"depth": 1})["layers"]}
names = []
for key, label in ORDER:
    name = f"Overcraft · {label}"
    vc("symbol.new", {"ids": layers[key], "name": name, "registration": 4, "exportType": "graphic"})
    names.append(name)
saved = vc("symbol.saveLibrary", {"names": names, "name": "Overcraft", "user": True})
shutil.copy(saved["path"], os.path.join(HERE, "Overcraft.vectorcraft"))
r = vc("file.close", {})
if isinstance(r, dict) and r.get("pending"):
    call("ui.dialog.set", {"field": "discard", "value": True, "action": "confirm"})
print(f"{len(names)} symbols → {saved['path']}")
