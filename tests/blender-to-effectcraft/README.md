# Blender → EffectCraft (isolated test)

The bridge itself now lives in the add-on (`scene3d.py`, `keys3d.py`) and the app (`Blender3D.swift`). These scripts test it without the app:

- `blender_export.py` runs in Blender. It exports the selection (or the whole scene) as one `.glb`, with cameras, lights and animation, plus a `.json` sidecar: frame rate and range, render size, camera and light names, light strengths, shadows, depth of field. `--demo` builds a test scene; `--reference` renders frame 25 in EEVEE.
- `send_to_effectcraft.py` talks to EffectCraft on port 9877. It makes an Advanced 3D comp at the Blender size, rate and length, adds the `.glb` as a 3D model layer, makes camera and light layers from the file (`camera.fromModel`, `light.fromModel`), renames them, sets light intensity and colour, turns shadows on, and can render one frame.
- `run.sh` does both and leaves `out/blender_ref.png` and `out/effectcraft_00024.png` to compare.

What carries over: geometry with modifiers applied, materials (base colour, metal, roughness), object animation, the active camera (framing and focal length), lights, shadows.

Known gaps:
- Blender frame N is comp time (N − start) / fps.
- Light strength has no common unit: a sun of 3 is taken as 100 %, point power ÷ 10.
- Metal looks darker: EffectCraft has no world environment unless you add an Environment light.
- Shader nodes beyond Principled BSDF, animated geometry nodes and particles do not survive glTF unless baked.
- Camera and light animation: tested with Clés d'animation (camera dolly and zoom, sun turning and dimming).

Keys test (Clés d'animation):

    blender -b --factory-startup --python blender_export.py -- "$PWD/out/keys/x.glb" --demo --keys
    python3 keys_harness.py out/keys/<export>.json out/cmp 1 13 25 40
    REF_FRAME=13 blender -b --factory-startup --python blender_export.py -- "$PWD/out/tmp/x.glb" --demo --reference "$PWD/out/cmp/bl_f13.png"
    blender -b --factory-startup --python montage.py -- out/cmp/montage.png bl_f1.png ec_f1_00000.png …

`--keys` runs the add-on's export with keys; `keys_harness.py` runs the app's EffectCraft script (read from `Blender3D.swift`) and renders the frames; `montage.py` puts Blender and EffectCraft side by side. The demo animates a hop (bezier), a hold (constant), a dolly and zoom (linear and bezier) and a sun turning (rotation on other axes: keyed every frame).
