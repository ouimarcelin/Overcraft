#!/bin/sh
# Builds Overcraft for Windows and Linux (portable/, Go), and packs the three versions in dist/:
#   dist/Overcraft-macOS.zip          the native Mac app (run ./build.sh first, or this does it)
#   dist/Overcraft-Windows-x64.zip    Overcraft.exe (+ arm64 build)
#   dist/Overcraft-Linux-x64.tar.gz   overcraft + install.sh (+ arm64 build)
# Needs: Go, Rust (wasm32 target), Python 3. Everything the apps need is inside the program.
set -e
cd "$(dirname "$0")"
ROOT=$PWD
RES=portable/res
rm -rf "$RES" && mkdir -p "$RES/web" "$RES/Glyphs" "$RES/FigCraft" "$RES/Blender"

# Shared pieces, built as for the Mac app.
(cd vectorcraft-plugin && cargo build --release --target wasm32-unknown-unknown -q)
cp vectorcraft-plugin/target/wasm32-unknown-unknown/release/overcraft_vectorcraft.wasm "$RES/Overcraft.wasm"
(cd figcraft-plugin && cargo build --release --target wasm32-unknown-unknown -q && cp target/wasm32-unknown-unknown/release/overcraft_figcraft.wasm .)
cp figcraft-plugin/figcraft-plugin.json figcraft-plugin/overcraft_figcraft.wasm "$RES/FigCraft/"
(cd icons-source && python3 build_icons.py >/dev/null)
RES="$RES" python3 - <<'PY'
import os
src = open("effectcraft-panel/Overcraft.jsx").read()
icons = open("icons-source/glyphs/icons.js").read().strip()
open(os.environ["RES"] + "/Overcraft.jsx", "w").write(src.replace("//@@ICONS@@", icons, 1).replace("@@VERSION@@", "1.0.0"))
PY
cp icons-source/glyphs/*.svg "$RES/Glyphs/"
cp vectorcraft-library/Overcraft.vectorcraft designcraft-library/Overcraft.dclib README.md "$RES/"
rsync -a --delete --exclude __pycache__ blender-addon/overcraft_blender "$RES/Blender/"
cp portable/web/* "$RES/web/"

# The programs.
mkdir -p dist/stage
cd portable
GOOS=windows GOARCH=amd64 go build -trimpath -ldflags "-H windowsgui -s -w" -o ../dist/stage/windows-x64/Overcraft.exe .
GOOS=windows GOARCH=arm64 go build -trimpath -ldflags "-H windowsgui -s -w" -o ../dist/stage/windows-arm64/Overcraft.exe .
GOOS=linux GOARCH=amd64 go build -trimpath -ldflags "-s -w" -o ../dist/stage/linux-x64/overcraft .
GOOS=linux GOARCH=arm64 go build -trimpath -ldflags "-s -w" -o ../dist/stage/linux-arm64/overcraft .
cd "$ROOT"
# res/ holds copies for the build only: back to its placeholder.
rm -rf "$RES" && mkdir -p "$RES" && touch "$RES/.keep"

# Packages.
for d in windows-x64 windows-arm64; do
  cp packaging/windows/LISEZMOI.txt "dist/stage/$d/"
  (cd "dist/stage/$d" && rm -f "$ROOT/dist/Overcraft-${d#windows-}-Windows.zip" && zip -qr "$ROOT/dist/Overcraft-Windows-${d#windows-}.zip" .)
done
for d in linux-x64 linux-arm64; do
  cp packaging/linux/install.sh packaging/linux/LISEZMOI.txt "dist/stage/$d/"
  chmod +x "dist/stage/$d/install.sh" "dist/stage/$d/overcraft"
  tar -C "dist/stage" -czf "dist/Overcraft-Linux-${d#linux-}.tar.gz" --transform "s,^$d,Overcraft," "$d" 2>/dev/null \
    || (cd dist/stage && rm -rf Overcraft && cp -R "$d" Overcraft && tar -czf "$ROOT/dist/Overcraft-Linux-${d#linux-}.tar.gz" Overcraft && rm -rf Overcraft)
done
./build.sh >/dev/null
rm -f dist/Overcraft-macOS.zip
ditto -c -k --keepParent build/Overcraft.app dist/Overcraft-macOS.zip
rm -rf dist/stage
ls -la dist
