#!/bin/sh
# Isolated Blender -> EffectCraft test. EffectCraft must be open (port 9877).
# Builds a demo scene in Blender (headless), exports it, renders a Blender
# reference, then builds the comp in EffectCraft and renders the same frame.
set -e
cd "$(dirname "$0")"
BLENDER=${BLENDER:-/Applications/Blender.app/Contents/MacOS/Blender}
mkdir -p out
"$BLENDER" -b --factory-startup --python blender_export.py -- "$PWD/out/test_scene.glb" --demo --reference "$PWD/out/blender_ref.png" | grep EXPORTED
python3 send_to_effectcraft.py out/test_scene.glb --render out/effectcraft.png --frame 25
echo "Compare out/blender_ref.png and out/effectcraft_00024.png"
