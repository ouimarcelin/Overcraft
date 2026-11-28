# Blender -> EffectCraft: exports objects as .glb (meshes, materials, cameras, lights) plus a
# .json sidecar with what glTF loses or EffectCraft reads differently. The Overcraft app then
# builds the EffectCraft side (3D model layers, camera and light layers).
#
# Two ways for animation:
# - Clés d'animation on: each moving object gets its own .glb (at rest) and its Blender keys,
#   translated (keys3d.py), become EffectCraft keyframes you can edit. Cameras and lights are
#   rebuilt as EffectCraft layers with their keys. Bent meshes (armature, shape keys) keep their
#   animation inside the model.
# - off: the animation plays inside the 3D model layer, as glTF carries it.
import json
import os
import time

import bpy
from mathutils import Matrix

from . import keys3d, paths

EXPORT_DIR = paths.EXPORT_DIR
GEOMETRY = {"MESH", "CURVE", "SURFACE", "META", "FONT"}


def _objects(context, s):
    scene = context.scene
    if s.ec_scope == "SCENE":
        objs = [o for o in scene.objects if o.visible_get()]
    else:
        objs = list(context.selected_objects)
    objs = [o for o in objs if o.type in GEOMETRY or o.type == "EMPTY"
            or (o.type == "CAMERA" and s.ec_camera) or (o.type == "LIGHT" and s.ec_lights)]
    if s.ec_camera and scene.camera and scene.camera not in objs:
        objs.append(scene.camera)     # the shot comes with its camera
    return objs


def _gltf(context, path, objs, cameras, lights, animations):
    """Exports exactly these objects, then gives the user's selection back."""
    view_layer = context.view_layer
    before = list(context.selected_objects)
    active = view_layer.objects.active
    try:
        for o in context.selected_objects:
            o.select_set(False)
        for o in objs:
            if o.name in view_layer.objects:
                o.select_set(True)
        bpy.ops.export_scene.gltf(
            filepath=path, export_format="GLB", use_selection=True,
            export_cameras=cameras, export_lights=lights, export_animations=animations,
            export_apply=True,        # modifiers baked into the mesh
            export_yup=True,          # glTF is Y-up, Blender Z-up
        )
    finally:
        for o in context.selected_objects:
            o.select_set(False)
        for o in before:
            if o.name in view_layer.objects:
                o.select_set(True)
        view_layer.objects.active = active


def _at_rest(context, o, path):
    """Exports one object on its own, at the origin, without animation (keys move it)."""
    tmp = o.copy()
    tmp.animation_data_clear()
    tmp.parent = None
    for c in list(tmp.constraints):
        tmp.constraints.remove(c)
    tmp.matrix_world = Matrix.Identity(4)
    context.scene.collection.objects.link(tmp)
    try:
        _gltf(context, path, [tmp], False, False, False)
    finally:
        bpy.data.objects.remove(tmp, do_unlink=True)


def _camera_info(o, scene):
    d = o.data
    fit = d.sensor_fit
    if fit == "AUTO":
        fit = "VERTICAL" if scene.render.resolution_y > scene.render.resolution_x else "HORIZONTAL"
    return {"name": o.name, "data": d.name, "lens": d.lens,
            "sensor": d.sensor_height if fit == "VERTICAL" else d.sensor_width, "fit": fit,
            "active": o == scene.camera, "dof": d.dof.use_dof, "fStop": d.dof.aperture_fstop}


def _light_info(o):
    d = o.data
    info = {"name": o.name, "data": d.name, "type": d.type, "energy": d.energy,
            "color": list(d.color), "shadow": bool(getattr(d, "use_shadow", True))}
    if d.type == "SPOT":
        info["cone"] = d.spot_size * 57.29577951308232
        info["feather"] = d.spot_blend * 100
    return info


def _sidecar(context, objs):
    scene = context.scene
    r = scene.render
    return {
        "file": os.path.basename(bpy.data.filepath) or "Sans titre",
        "scene": scene.name,
        "fps": r.fps / r.fps_base,
        "frameStart": scene.frame_start,
        "frameEnd": scene.frame_end,
        "width": int(r.resolution_x * r.resolution_percentage / 100),
        "height": int(r.resolution_y * r.resolution_percentage / 100),
        "pixelAspect": r.pixel_aspect_x / r.pixel_aspect_y,
        "objects": [o.name for o in objs if o.type in GEOMETRY],
        "cameras": [_camera_info(o, scene) for o in objs if o.type == "CAMERA"],
        "lights": [_light_info(o) for o in objs if o.type == "LIGHT"],
    }


def export(context, s):
    """Writes the .glb file(s) and .json in EXPORT_DIR; returns the request for Overcraft."""
    objs = _objects(context, s)
    if not any(o.type in GEOMETRY for o in objs):
        raise ValueError("Rien à envoyer : sélectionne au moins un objet 3D.")
    os.makedirs(EXPORT_DIR, exist_ok=True)
    base = os.path.splitext(os.path.basename(bpy.data.filepath))[0] or "Blender"
    stem = os.path.join(EXPORT_DIR, f"{base}-{time.strftime('%Y%m%d-%H%M%S')}")
    info = _sidecar(context, objs)
    info["newComp"] = s.ec_comp == "NEW"
    use_keys = s.ec_animation and s.ec_keys

    if not use_keys:
        _gltf(context, stem + ".glb", objs, s.ec_camera, s.ec_lights, s.ec_animation)
        info["mode"] = "model"
    else:
        found = keys3d.tracks(context, objs, s.ec_bake)
        moving = {t["object"].name for t in found["moving"]}
        rest = [o for o in objs if o.name not in moving and o.type not in {"CAMERA", "LIGHT"}]
        info["mode"] = "keys"
        info["deforming"] = found["deforming"]
        info["tracks"] = []
        if any(o.type in GEOMETRY for o in rest):
            # Bent meshes keep their own animation inside the model.
            _gltf(context, stem + ".glb", rest, False, False, bool(found["deforming"]))
        for i, t in enumerate(found["moving"]):
            o, entry = t["object"], {"kind": t["kind"], "name": t["object"].name, "props": t["props"]}
            if t["kind"] == "mesh":
                entry["glb"] = f"{stem}-{i + 1}.glb"
                _at_rest(context, o, entry["glb"])
            elif t["kind"] == "camera":
                entry.update(_camera_info(o, context.scene))
            else:
                entry.update(_light_info(o))
            info["tracks"].append(entry)

    with open(stem + ".json", "w") as f:
        json.dump(info, f, indent=2)
    n = len(info["objects"])
    return {"action": "toEffectCraft", "glb": stem + ".glb", "json": stem + ".json",
            "label": f"{n} objet{'s' if n > 1 else ''}"}
