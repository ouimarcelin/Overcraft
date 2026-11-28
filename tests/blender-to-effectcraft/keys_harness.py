"""Runs the app's key script (from Blender3D.swift) on an add-on export, renders frames.

    python3 keys_harness.py EXPORT.json OUTDIR frame [frame…]
"""
import json, os, re, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from send_to_effectcraft import ec

SWIFT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../app/Sources/Blender3D.swift")
script = re.search(r'static let keysScript = #"""\n(.*?)\n    """#', open(SWIFT).read(), re.S).group(1)
script = "\n".join(l[4:] for l in script.splitlines())

info = json.load(open(sys.argv[1]))
outdir = os.path.abspath(sys.argv[2]); frames = [int(f) for f in sys.argv[3:]]
main = os.path.abspath(os.path.splitext(sys.argv[1])[0] + ".glb")
tracks = info["tracks"]
paths = ([main] if os.path.exists(main) else []) + [t["glb"] for t in tracks if t.get("glb")]
def item_for(p):
    got = ec("file.import", {"paths": [p]})["items"]
    if got:
        return got[0]
    code = 'var r=0;for(var i=1;i<=app.project.numItems;i++){var it=app.project.item(i);if(it.file&&it.file.fsName==%s)r=it.id;}r' % json.dumps(p)
    return ec("script.run", {"code": code})["result"]
items = [item_for(p) for p in paths]
fps = info["fps"]; n = info["frameEnd"] - info["frameStart"] + 1
comp = ec("comp.new", {"name": "keys test", "width": info["width"], "height": info["height"], "frameRate": fps,
                       "duration": n / fps, "renderer": "advanced3D", "open": True})["comp"]
data = {"comp": comp, "s": 100, "origin": [info["width"] / 2, info["height"] / 2, 0],
        "size": [info["width"], info["height"]], "name": "static", "tracks": tracks}
k = 0
if os.path.exists(main):
    data["main"] = items[0]; k = 1
data["items"] = items[k:]
res = ec("script.run", {"code": script.replace("__DATA__", json.dumps(data))})
print("SCRIPT", res.get("result"), res.get("error"))
made = json.loads(res["result"])
ec("material.set", {"layers": made["models"], "castsShadows": "on", "acceptsShadows": "on"})
for l in made["lights"]:
    ec("layer.lightSettings", {"layer": l["id"], "castsShadows": True})
os.makedirs(outdir, exist_ok=True)
for f in frames:
    t = (f - info["frameStart"]) / fps
    ec("renderQueue.add", {"comp": comp, "format": "png", "output": f"{outdir}/ec_f{f}_[#####].png",
                           "timeSpan": "custom", "start": t, "end": t + 1 / fps})
ec("renderQueue.render", {"wait": True})
print("COMP", comp)
