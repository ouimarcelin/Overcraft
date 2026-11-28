"""Blender side of the Blender -> EffectCraft test bridge.

Exports the selected objects (or the whole scene) as one .glb, plus a small JSON
sidecar with what glTF loses or EffectCraft reads differently: frame rate and
range, render size, camera and light names, light strengths.

    blender -b --factory-startup --python blender_export.py -- OUT.glb [--demo] [--reference REF.png]

--demo builds a small test scene first (cube turning, metal sphere, ground,
camera, sun). --reference also renders the camera view in Blender (EEVEE) to
compare with EffectCraft's frame.
"""
import json, math, os, sys
import bpy


def build_demo(reset=True):
    if reset:   # factory settings also turn add-ons off
        bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.render.fps = 25
    scene.frame_start, scene.frame_end = 1, 50
    scene.render.resolution_x, scene.render.resolution_y = 1920, 1080

    def material(name, rgb, metallic=0.0, rough=0.5):
        m = bpy.data.materials.new(name)
        m.use_nodes = True
        p = m.node_tree.nodes["Principled BSDF"]
        p.inputs["Base Color"].default_value = (*rgb, 1)
        p.inputs["Metallic"].default_value = metallic
        p.inputs["Roughness"].default_value = rough
        return m

    bpy.ops.mesh.primitive_cube_add(size=1, location=(-1.2, 0, 0.5))
    cube = bpy.context.view_layer.objects.active
    cube.name = "Cube rouge"
    cube.data.materials.append(material("Rouge", (0.8, 0.05, 0.05)))
    cube.rotation_euler = (0, 0, 0)
    cube.keyframe_insert("rotation_euler", frame=1)
    cube.rotation_euler = (0, 0, math.radians(90))
    cube.keyframe_insert("rotation_euler", frame=50)

    bpy.ops.mesh.primitive_uv_sphere_add(radius=0.6, location=(1.2, 0, 0.6), segments=48, ring_count=24)
    sphere = bpy.context.view_layer.objects.active
    sphere.name = "Sphere bleue"
    bpy.ops.object.shade_smooth()
    sphere.data.materials.append(material("Bleu", (0.05, 0.2, 0.8), metallic=0.8, rough=0.25))

    bpy.ops.mesh.primitive_plane_add(size=6)
    ground = bpy.context.view_layer.objects.active
    ground.name = "Sol"
    ground.data.materials.append(material("Gris", (0.6, 0.6, 0.6), rough=0.9))

    bpy.ops.object.camera_add(location=(0, -6, 2.5))
    cam = bpy.context.view_layer.objects.active
    cam.name = "Camera Blender"
    cam.data.name = "Camera Blender"
    cam.data.lens = 35
    cam.data.sensor_width = 36
    target = (cube.location + sphere.location) / 2
    cam.rotation_euler = (target - cam.location).to_track_quat("-Z", "Y").to_euler()
    scene.camera = cam

    bpy.ops.object.light_add(type="SUN", location=(3, -3, 5))
    sun = bpy.context.view_layer.objects.active
    sun.name = sun.data.name = "Soleil"
    sun.data.energy = 3
    sun.rotation_euler = (math.radians(45), 0, math.radians(30))

    # More motion for the key test: the sphere hops (bezier), the camera dollies in (linear),
    # the sun turns and dims, the cube holds still for 10 frames (constant).
    for f, z in ((1, 0.6), (13, 1.6), (25, 0.6)):
        sphere.location.z = z
        sphere.keyframe_insert("location", index=2, frame=f)
    cube.location.x = -1.2
    cube.keyframe_insert("location", index=0, frame=20)
    cube.location.x = -1.8
    cube.keyframe_insert("location", index=0, frame=30)
    for fc in _fcurves(cube):
        for k in fc.keyframe_points:
            if fc.data_path == "location" and k.co.x == 20:
                k.interpolation = "CONSTANT"
    cam.keyframe_insert("location", frame=1)
    cam.location = (0.5, -4.5, 2.0)
    cam.keyframe_insert("location", frame=50)
    for fc in _fcurves(cam):
        for k in fc.keyframe_points:
            k.interpolation = "LINEAR"
    cam.data.keyframe_insert("lens", frame=1)
    cam.data.lens = 28
    cam.data.keyframe_insert("lens", frame=50)
    sun.keyframe_insert("rotation_euler", frame=1)
    sun.data.keyframe_insert("energy", frame=1)
    sun.rotation_euler.z = math.radians(-30)
    sun.data.energy = 2
    sun.keyframe_insert("rotation_euler", frame=50)
    sun.data.keyframe_insert("energy", frame=50)

    bpy.ops.object.select_all(action="SELECT")


def _fcurves(idblock):
    ad = idblock.animation_data
    a = ad.action
    if hasattr(a, "fcurves"):
        return list(a.fcurves)
    from bpy_extras import anim_utils
    return list(anim_utils.action_get_channelbag_for_slot(a, ad.action_slot).fcurves)


def sidecar(objects):
    scene = bpy.context.scene
    r = scene.render
    info = {
        "scene": scene.name,
        "fps": r.fps / r.fps_base,
        "frameStart": scene.frame_start,
        "frameEnd": scene.frame_end,
        "width": int(r.resolution_x * r.resolution_percentage / 100),
        "height": int(r.resolution_y * r.resolution_percentage / 100),
        "pixelAspect": r.pixel_aspect_x / r.pixel_aspect_y,
        "objects": [o.name for o in objects if o.type in {"MESH", "CURVE", "SURFACE", "META", "FONT"}],
        "cameras": [],
        "lights": [],
    }
    for o in objects:
        if o.type == "CAMERA":
            d = o.data
            info["cameras"].append({
                "name": o.name, "data": d.name, "lens": d.lens,
                "sensor": d.sensor_width, "active": o == scene.camera,
                "dof": d.dof.use_dof, "fStop": d.dof.aperture_fstop,
            })
        elif o.type == "LIGHT":
            d = o.data
            info["lights"].append({
                "name": o.name, "data": d.name, "type": d.type,
                "energy": d.energy, "color": list(d.color),
                "shadow": bool(getattr(d, "use_shadow", True)),
            })
    return info


def export(out_glb, selection_only):
    scene = bpy.context.scene
    objects = list(bpy.context.selected_objects) if selection_only else list(scene.objects)
    if selection_only and scene.camera and scene.camera not in objects:
        scene.camera.select_set(True)          # the shot comes with the camera
        objects.append(scene.camera)
    # glTF names nodes after objects and cameras/lights after their data;
    # name the data like the object so EffectCraft shows the Blender names.
    for o in objects:
        if o.type in {"CAMERA", "LIGHT"} and o.data.users == 1:
            o.data.name = o.name
    bpy.ops.export_scene.gltf(
        filepath=out_glb,
        export_format="GLB",
        use_selection=selection_only,
        export_cameras=True,
        export_lights=True,
        export_animations=True,
        export_apply=True,          # modifiers baked into the mesh
        export_yup=True,            # glTF is Y-up, Blender Z-up
    )
    info = sidecar(objects)
    with open(os.path.splitext(out_glb)[0] + ".json", "w") as f:
        json.dump(info, f, indent=2)
    return info


def reference(png):
    scene = bpy.context.scene
    scene.render.engine = "BLENDER_EEVEE_NEXT" if "BLENDER_EEVEE_NEXT" in {
        e.identifier for e in bpy.types.RenderSettings.bl_rna.properties["engine"].enum_items} else "BLENDER_EEVEE"
    scene.render.resolution_percentage = 50
    scene.frame_set(int(os.environ.get("REF_FRAME", "25")))
    scene.render.filepath = png
    bpy.ops.render.render(write_still=True)
    scene.render.resolution_percentage = 100


if __name__ == "__main__":
    args = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
    out = os.path.abspath(args[0])
    if "--demo" in args:
        build_demo()
    if "--keys" in args or "--model" in args:
        # The add-on's own export (keys translated, or animation inside the model).
        sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../blender-addon"))
        from overcraft_blender import scene3d
        from types import SimpleNamespace
        s = SimpleNamespace(ec_scope="SCENE", ec_comp="NEW", ec_camera=True, ec_lights=True,
                            ec_animation=True, ec_keys="--keys" in args, ec_bake="--bake" in args)
        scene3d.EXPORT_DIR = os.path.dirname(out)
        req = scene3d.export(bpy.context, s)
        print("REQUEST", json.dumps(req))
    else:
        info = export(out, selection_only=bool(bpy.context.selected_objects))
        print("EXPORTED", out, json.dumps(info))
    if "--reference" in args:
        reference(os.path.abspath(args[args.index("--reference") + 1]))
