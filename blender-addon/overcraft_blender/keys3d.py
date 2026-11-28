# Blender keyframes translated into EffectCraft keyframes.
#
# EffectCraft (like After Effects) uses x right, y down, z away from the viewer, in pixels;
# Blender uses x right, y away, z up, in metres. A Blender point (x, y, z) is the EffectCraft
# point centre + s * (x, -z, y), s = pixels per metre (the model layers' Model Scale).
# A layer's matrix is Position * RotX * RotY * RotZ * Scale (checked in EffectCraft), and
# cameras and lights look along their local +z with y down (Blender: -z, with y up).
#
# For each object that moves, every Blender key time becomes an EffectCraft key, with the
# interpolation of the Blender key (constant: hold, linear, bezier) and, for bezier keys,
# the speed and influence that give the same curve. Positions here are in metres on the
# EffectCraft axes; the Overcraft app multiplies them by s and adds the comp centre.
import math

import bpy
from mathutils import Matrix

P = Matrix(((1, 0, 0), (0, 0, -1), (0, 1, 0)))     # Blender axes -> EffectCraft axes
D = Matrix(((1, 0, 0), (0, -1, 0), (0, 0, -1)))     # camera/light: Blender look (-z, y up) -> +z, y down
H = 0.05                                             # frames, for speeds


# --- keys in the file ---------------------------------------------------------------------

def _fcurves(idblock):
    ad = getattr(idblock, "animation_data", None)
    if not ad or not ad.action:
        return []
    action = ad.action
    if hasattr(action, "fcurves"):                    # Blender before 5.0
        return list(action.fcurves)
    try:
        from bpy_extras import anim_utils
        bag = anim_utils.action_get_channelbag_for_slot(action, ad.action_slot)
        return list(bag.fcurves) if bag else []
    except Exception:
        return []


def _chain(o):
    """The object, its parents, and their data: everything whose keys move it."""
    out = []
    while o:
        out.append(o)
        if o.data is not None and o.type in {"CAMERA", "LIGHT"}:
            out.append(o.data)
        o = o.parent
    return out


def _curves(o):
    return [fc for block in _chain(o) for fc in _fcurves(block)]


def _moves(o, scene):
    """True when the object's place, or its lens/light, changes over the shot."""
    first = None
    for f in range(scene.frame_start, scene.frame_end + 1, max(1, (scene.frame_end - scene.frame_start) // 24 or 1)):
        scene.frame_set(f)
        m = o.matrix_world.copy()
        if first is None:
            first = m
        elif any(abs(a - b) > 1e-5 for ra, rb in zip(m, first) for a, b in zip(ra, rb)):
            return True
    return any(fc.data_path in ("lens", "energy", "color") for fc in _curves(o))


def _deforms(o):
    """Armatures and shape keys bend the mesh itself: EffectCraft keys can't do that."""
    if any(m.type in {"ARMATURE", "LATTICE", "CLOTH", "SOFT_BODY", "MESH_CACHE"} for m in getattr(o, "modifiers", [])):
        return True
    sk = getattr(getattr(o, "data", None), "shape_keys", None)
    return bool(sk and _fcurves(sk))


# --- values at one time -----------------------------------------------------------------------

def _euler_xyz(r):
    """Angles (deg) with r = RotX(a) * RotY(b) * RotZ(c)."""
    b = math.asin(max(-1.0, min(1.0, r[0][2])))
    if abs(r[0][2]) < 0.999999:
        a = math.atan2(-r[1][2], r[2][2])
        c = math.atan2(-r[0][1], r[0][0])
    else:                                              # gimbal: put it all on X
        a = math.atan2(r[2][1], r[1][1])
        c = 0.0
    return [math.degrees(a), math.degrees(b), math.degrees(c)]


def _unwrap(vals, ref):
    return [v + 360 * round((r - v) / 360) for v, r in zip(vals, ref)]


def _sample(o, kind, scene, frame, sub=0.0, ref=None):
    f = int(math.floor(frame + sub))
    scene.frame_set(f, subframe=(frame + sub) - f)
    m = o.matrix_world
    v = {"pos": list(P @ m.translation)}
    a = m.to_3x3()
    if kind == "mesh":
        n = P @ a @ P.transposed()
        sx, sy, sz = (n.col[0].length, n.col[1].length, n.col[2].length)
        if n.determinant() < 0:
            sz = -sz
        s = Matrix(((1 / sx if sx else 0, 0, 0), (0, 1 / sy if sy else 0, 0), (0, 0, 1 / sz if sz else 0)))
        rot = n @ s
        v["scale"] = [sx * 100, sy * 100, sz * 100]
    else:
        a.normalize()
        rot = P @ a @ D
    v["rot"] = _euler_xyz(rot)
    if ref is not None:
        v["rot"] = _unwrap(v["rot"], ref)
    if kind == "camera":
        v["lens"] = o.data.lens
    if kind == "light":
        v["energy"] = o.data.energy
        v["color"] = list(o.data.color)
    return v


# --- one track ---------------------------------------------------------------------------------

# Which EffectCraft property each Blender channel drives. A parent's keys move everything.
GROUP = {
    "location": "pos", "delta_location": "pos",
    "rotation_euler": "rot", "rotation_quaternion": "rot", "rotation_axis_angle": "rot",
    "delta_rotation_euler": "rot", "delta_rotation_quaternion": "rot",
    "scale": "scale", "delta_scale": "scale",
    "lens": "lens", "energy": "energy", "color": "color",
}
PROPS = {"mesh": ("pos", "rot", "scale"), "camera": ("pos", "rot", "lens"),
         "light": ("pos", "rot", "energy", "color")}


def _vec(v, prop):
    x = v[prop]
    return x if isinstance(x, list) else [x]


def _keyed(o, kind):
    """{prop: {frame: {interp, infIn, infOut}}} from the Blender keys."""
    out = {p: {} for p in PROPS[kind]}
    own = {id(b) for b in (o, o.data)}
    for block in _chain(o):
        for fc in _fcurves(block):
            pts = fc.keyframe_points
            if not len(pts):
                continue
            if id(block) in own:
                prop = GROUP.get(fc.data_path)
                targets = [prop] if prop in out else []
            else:                                   # a parent: moves position and rotation
                targets = [p for p in ("pos", "rot", "scale") if p in out]
            for i, k in enumerate(pts):
                for prop in targets:
                    e = out[prop].setdefault(round(k.co.x, 3), {"interp": set(), "infIn": [], "infOut": []})
                    e["interp"].add(k.interpolation)
                    if i > 0 and k.co.x > pts[i - 1].co.x:
                        e["infIn"].append((k.co.x - k.handle_left.x) / (k.co.x - pts[i - 1].co.x) * 100)
                    if i + 1 < len(pts) and pts[i + 1].co.x > k.co.x:
                        e["infOut"].append((k.handle_right.x - k.co.x) / (pts[i + 1].co.x - k.co.x) * 100)
    return out


def _still(o, kind, prop, scene):
    """True when this property keeps one value over the shot."""
    first = None
    step = max(1, (scene.frame_end - scene.frame_start) // 24)
    for f in range(scene.frame_start, scene.frame_end + 1, step):
        v = _vec(_sample(o, kind, scene, f), prop)
        if first is None:
            first = v
        elif any(abs(a - b) > 1e-4 for a, b in zip(v, first)):
            return False
    return True


def track(o, kind, scene, bake):
    """{prop: [{t, v, in, out, speedIn/speedOut/infIn/infOut for bezier}]} for one object."""
    fps = scene.render.fps / scene.render.fps_base
    keyed = _keyed(o, kind)
    props = {}
    for prop in PROPS[kind]:
        info = keyed[prop]
        frames = sorted(info)
        if bake or len(frames) < 2:
            if not frames and _still(o, kind, prop, scene) or (len(frames) == 1 and not bake):
                frames, info = [frames[0] if frames else scene.frame_start], {}
                v = _vec(_sample(o, kind, scene, frames[0]), prop)
                props[prop] = [{"t": 0, "v": v, "in": "linear", "out": "linear", "still": True}]
                continue
            frames, info = list(range(scene.frame_start, scene.frame_end + 1)), {}

        keys, ref = [], None
        for f in frames:
            v = _sample(o, kind, scene, f, ref=ref)
            ref = v["rot"]
            e = info.get(round(f, 3))
            if e is None:
                interp = "linear"
            elif "BEZIER" in e["interp"]:
                interp = "bezier"
            elif e["interp"] == {"CONSTANT"}:
                interp = "hold"
            else:
                interp = "linear"
            key = {"t": (f - scene.frame_start) / fps, "v": _vec(v, prop), "out": interp}
            if interp == "bezier" or (keys and keys[-1]["out"] == "bezier"):
                now = key["v"]
                before = _vec(_sample(o, kind, scene, f, -H, ref=v["rot"]), prop)
                after = _vec(_sample(o, kind, scene, f, H, ref=v["rot"]), prop)
                key["speedIn"] = [(n - b) / H * fps for n, b in zip(now, before)]
                key["speedOut"] = [(a - n) / H * fps for a, n in zip(after, now)]
                key["infIn"] = _clamp(max(e["infIn"], default=33.33) if e else 33.33)
                key["infOut"] = _clamp(max(e["infOut"], default=33.33) if e else 33.33)
            keys.append(key)
        # A key's way in follows the previous key's way out (Blender sets it per segment).
        for i, k in enumerate(keys):
            k["in"] = keys[i - 1]["out"] if i else k["out"]
            if k["in"] == "hold":
                k["in"] = "linear"
        props[prop] = _refine(o, kind, prop, scene, keys, fps)
    return props


# --- check against Blender ----------------------------------------------------------------------

TOL = {"pos": 0.002, "rot": 0.5, "scale": 0.5, "lens": 0.05, "energy": 0.01, "color": 0.005}


def _ae_value(k0, k1, t, d):
    """EffectCraft's value between two keys (temporal bezier, as in After Effects)."""
    v0, v1 = k0["v"][d], k1["v"][d]
    dt = k1["t"] - k0["t"]
    if k0["out"] == "hold":
        return v0
    lin_out, lin_in = k0["out"] != "bezier", k1["in"] != "bezier"
    if lin_out and lin_in:
        return v0 + (v1 - v0) * (t - k0["t"]) / dt
    if lin_out:
        p1 = (k0["t"] + dt / 3, v0 + (v1 - v0) / 3)
    else:
        i = k0["infOut"] / 100 * dt
        p1 = (k0["t"] + i, v0 + k0["speedOut"][d] * i)
    if lin_in:
        p2 = (k1["t"] - dt / 3, v1 - (v1 - v0) / 3)
    else:
        i = k1["infIn"] / 100 * dt
        p2 = (k1["t"] - i, v1 - k1["speedIn"][d] * i)
    p0, p3 = (k0["t"], v0), (k1["t"], v1)
    lo, hi = 0.0, 1.0                                  # find u with x(u) = t
    for _ in range(40):
        u = (lo + hi) / 2
        x = (1 - u) ** 3 * p0[0] + 3 * (1 - u) ** 2 * u * p1[0] + 3 * (1 - u) * u ** 2 * p2[0] + u ** 3 * p3[0]
        lo, hi = (u, hi) if x < t else (lo, u)
    u = (lo + hi) / 2
    return (1 - u) ** 3 * p0[1] + 3 * (1 - u) ** 2 * u * p1[1] + 3 * (1 - u) * u ** 2 * p2[1] + u ** 3 * p3[1]


def _refine(o, kind, prop, scene, keys, fps):
    """Where EffectCraft's curve would leave Blender's (rotations on other axes, parents),
    puts a key on every frame of that stretch."""
    if len(keys) < 2:
        return keys
    out = [keys[0]]
    for k0, k1 in zip(keys, keys[1:]):
        f0 = scene.frame_start + k0["t"] * fps
        f1 = scene.frame_start + k1["t"] * fps
        bad = False
        if k0["out"] != "hold":
            for j in range(1, 8):
                f = f0 + (f1 - f0) * j / 8
                true = _vec(_sample(o, kind, scene, f, ref=k0["v"] if prop == "rot" else None), prop)
                t = (f - scene.frame_start) / fps
                if any(abs(_ae_value(k0, k1, t, d) - true[d]) > TOL[prop] for d in range(len(true))):
                    bad = True
                    break
        if bad:
            out[-1] = dict(out[-1], out="linear")
            prev = out[-1]["v"]
            for f in range(int(math.floor(f0)) + 1, int(math.ceil(f1))):
                v = _vec(_sample(o, kind, scene, f, ref=prev if prop == "rot" else None), prop)
                prev = v
                out.append({"t": (f - scene.frame_start) / fps, "v": v, "in": "linear", "out": "linear"})
            if prop == "rot":
                k1 = dict(k1, v=_unwrap(k1["v"], prev))
            out.append(dict(k1, **{"in": "linear"}))
        else:
            out.append(k1)
    return out


def _clamp(x):
    return max(0.1, min(100.0, x))


def tracks(context, objs, bake):
    """Separates the objects that move (own EffectCraft layer and keys) from the rest."""
    scene = context.scene
    now = scene.frame_current
    out = {"moving": [], "deforming": []}
    try:
        for o in objs:
            kind = {"CAMERA": "camera", "LIGHT": "light"}.get(o.type, "mesh")
            if kind == "mesh" and o.type == "EMPTY":
                continue
            if kind == "mesh" and _deforms(o):
                out["deforming"].append(o.name)
                continue
            if kind != "mesh" or _moves(o, scene):
                out["moving"].append({"object": o, "kind": kind, "props": track(o, kind, scene, bake)})
    finally:
        scene.frame_set(now)
    return out
