#!/bin/sh
# Builds dist/Overcraft-1.1.0.zip: one package for macOS, Windows and Linux.
# Everything inside runs in the apps themselves (WebAssembly, EffectCraft JavaScript), so
# nothing depends on the system. Needs Rust with the wasm32-unknown-unknown target.
set -e
cd "$(dirname "$0")"
VERSION=1.1.0
STAGE="${TMPDIR:-/tmp}/overcraft-$VERSION"
PKG="$STAGE/Overcraft-$VERSION"
rm -rf "$STAGE" && mkdir -p "$PKG"

(cd vectorcraft-plugin && cargo build --release --target wasm32-unknown-unknown -q)
cp vectorcraft-plugin/target/wasm32-unknown-unknown/release/overcraft_vectorcraft.wasm "$PKG/Overcraft.wasm"
(cd vectorcraft-panel && cargo build --release --target wasm32-unknown-unknown -q)
cp vectorcraft-panel/target/wasm32-unknown-unknown/release/overcraft_vectorcraft_panel.wasm "$PKG/OvercraftPanel.wasm"
python3 make_panel.py >/dev/null
cp build/Overcraft.jsx "$PKG/Overcraft.jsx"
(cd figcraft-plugin && cargo build --release --target wasm32-unknown-unknown -q)
mkdir -p "$PKG/figcraft"
cp figcraft-plugin/figcraft-plugin.json figcraft-plugin/target/wasm32-unknown-unknown/release/overcraft_figcraft.wasm "$PKG/figcraft/"
cp designcraft-library/Overcraft.dclib "$PKG/Overcraft.dclib"
cp -R blender-addon/overcraft_blender "$PKG/overcraft_blender"
rm -rf "$PKG/overcraft_blender/__pycache__"
cp install/install.sh install/install.ps1 "$PKG/"
cp README.md "$PKG/LISEZMOI.md"
# The user guides (French, English): made on a Mac from docs/guide/guide.html and guide-en.html (see docs/guide/render.swift).
cp "docs/guide/Guide Overcraft 1.1.0.pdf" "docs/guide/Overcraft 1.1.0 Guide.pdf" "$PKG/"

mkdir -p dist
rm -f "dist/Overcraft-$VERSION.zip"
(cd "$STAGE" && zip -qr -X "Overcraft-$VERSION.zip" "Overcraft-$VERSION")
mv "$STAGE/Overcraft-$VERSION.zip" dist/
ls -l "dist/Overcraft-$VERSION.zip"
