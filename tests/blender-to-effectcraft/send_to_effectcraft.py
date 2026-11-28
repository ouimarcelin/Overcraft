"""EffectCraft side of the Blender -> EffectCraft test bridge.

    python3 send_to_effectcraft.py SCENE.glb [--render OUT.png] [--frame N]

Reads SCENE.json (written by blender_export.py next to the .glb) and, in the
open EffectCraft project:
  1. makes a composition with the Blender render size, frame rate and length,
     in Advanced 3D;
  2. adds the .glb as a 3D model layer;
  3. makes the cameras and lights of the file into camera and light layers,
     with their Blender names, and the Blender light strength;
  4. optionally renders one frame to a PNG to check the result.
"""
import json, os, socket, sys

PORT = 9877


def ec(command, params=None):
    s = socket.create_connection(("127.0.0.1", PORT), timeout=120)
    s.sendall((json.dumps({"id": 1, "method": "engine.execute",
                           "params": {"command": command, "params": params or {}}}) + "\n").encode())
    buf = b""
    while not buf.endswith(b"\n"):
        chunk = s.recv(1 << 20)
        if not chunk:
            break
        buf += chunk
    s.close()
    reply = json.loads(buf)
    if not reply.get("ok"):
        raise RuntimeError(f"{command}: {reply.get('error')}")
    return reply.get("result")


# Blender light strength to EffectCraft Intensity (%). A sun of strength 1 is
# taken as a 100 % parallel light; point/spot/area power (W) is divided down.
def intensity(light):
    e = light["energy"]
    if light["type"] == "SUN":
        return e * 100 / 3          # Blender's default sun (3) looks like AE 100 %
    return e / 10                   # 1000 W point ~ 100 %


def send(glb, render=None, frame=None):
    glb = os.path.abspath(glb)
    info = json.load(open(os.path.splitext(glb)[0] + ".json"))
    fps = info["fps"]
    frames = info["frameEnd"] - info["frameStart"] + 1
    name = os.path.splitext(os.path.basename(glb))[0]

    comp = ec("comp.new", {
        "name": f"{name} (Blender)", "width": info["width"], "height": info["height"],
        "pixelAspect": info["pixelAspect"], "frameRate": fps, "duration": frames / fps,
        "renderer": "advanced3D", "open": True,
    })["comp"]
    model = ec("layer.newModel", {"path": glb, "name": name})["layer"]

    made, shadows = {}, False
    if info["cameras"]:
        for lid in ec("camera.fromModel", {"comp": comp, "layers": [model]})["layers"]:
            made[lid] = "camera"
    if info["lights"]:
        for lid in ec("light.fromModel", {"comp": comp, "layers": [model]})["layers"]:
            made[lid] = "light"

    # Match the new layers back to the Blender objects by name and fix what glTF loses.
    layers = {l["id"]: l for l in ec("comp.info", {"comp": comp})["layers"]}
    by_name = {c["data"]: c for c in info["cameras"]}
    by_name.update({l["data"]: l for l in info["lights"]})
    for lid, kind in made.items():
        src = by_name.get(layers[lid]["name"])
        if not src:
            continue
        ec("layer.rename", {"layer": lid, "name": src["name"]})
        if kind == "light":
            ec("prop.set", {"layer": lid, "path": "lightOptions/intensity", "value": intensity(src)})
            ec("prop.set", {"layer": lid, "path": "lightOptions/color", "value": src["color"] + [1]})
            if src.get("shadow"):
                ec("layer.lightSettings", {"layer": lid, "castsShadows": True})
                shadows = True
        elif src.get("dof"):
            ec("layer.cameraSettings", {"layer": lid, "dof": True, "fStop": src["fStop"]})

    # Blender objects cast and receive shadows by default; EffectCraft model layers don't.
    if shadows:
        ec("material.set", {"layers": [model], "castsShadows": "on", "acceptsShadows": "on"})

    result = {"comp": comp, "model": model, "made": made}
    if render:
        f = frame if frame is not None else info["frameStart"]
        t = (f - info["frameStart"]) / fps
        out = os.path.abspath(render)
        os.makedirs(os.path.dirname(out), exist_ok=True)
        base, ext = os.path.splitext(out)
        ec("renderQueue.add", {"comp": comp, "format": "png", "output": base + "_[#####]" + ext,
                               "timeSpan": "custom", "start": t, "end": t + 1 / fps})
        q = ec("renderQueue.render", {"wait": True})
        result["render"] = q["items"][-1]["last_output"]
    return result


if __name__ == "__main__":
    a = sys.argv[1:]
    render = a[a.index("--render") + 1] if "--render" in a else None
    frame = int(a[a.index("--frame") + 1]) if "--frame" in a else None
    print(json.dumps(send(a[0], render, frame), indent=2))
