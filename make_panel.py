#!/usr/bin/env python3
"""Joins the EffectCraft panel: engine.js, then panel.jsx with the version.
Writes build/Overcraft.jsx (the installer fills in @@ROOT@@)."""
import os
here = os.path.dirname(os.path.abspath(__file__))
VERSION = "1.1.0"
# engine.js first; the other modules after it (they use its helpers).
parts = ["engine.js", "blender3d.js", "apps.js"]
engine = "\n\n".join(open(os.path.join(here, "effectcraft-panel", f), encoding="utf-8").read().rstrip()
                      for f in parts if os.path.exists(os.path.join(here, "effectcraft-panel", f)))
panel = open(os.path.join(here, "effectcraft-panel/panel.jsx"), encoding="utf-8").read()
panel = panel.replace("@@VERSION@@", VERSION)
os.makedirs(os.path.join(here, "build"), exist_ok=True)
out = os.path.join(here, "build/Overcraft.jsx")
open(out, "w", encoding="utf-8").write(engine.rstrip() + "\n\n" + panel)
print(out)
