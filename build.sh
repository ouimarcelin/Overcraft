#!/bin/zsh
# Builds Overcraft.app: the menu bar app with the VectorCraft plug-in and the
# EffectCraft panel inside its Resources.
set -e
cd "$(dirname "$0")"
# Built outside Documents: iCloud Drive tags the folder with Finder info, which codesign refuses.
STAGE="${TMPDIR:-/tmp}/overcraft-build"
export APP="$STAGE/Overcraft.app"
rm -rf "$STAGE" && mkdir -p "$STAGE"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

(cd vectorcraft-plugin && cargo build --release --target wasm32-unknown-unknown -q)
cp vectorcraft-plugin/target/wasm32-unknown-unknown/release/overcraft_vectorcraft.wasm "$APP/Contents/Resources/Overcraft.wasm"
(cd icons-source && python3 build_icons.py >/dev/null)
python3 - <<'PY'
import os
src = open("effectcraft-panel/Overcraft.jsx").read()
icons = open("icons-source/glyphs/icons.js").read().strip()
open(os.environ["APP"] + "/Contents/Resources/Overcraft.jsx", "w").write(src.replace("//@@ICONS@@", icons, 1).replace("@@VERSION@@", "1.0.0"))
PY
mkdir -p "$APP/Contents/Resources/Glyphs" && cp icons-source/glyphs/*.svg "$APP/Contents/Resources/Glyphs/"
cp README.md "$APP/Contents/Resources/README.md"
cp vectorcraft-library/Overcraft.vectorcraft "$APP/Contents/Resources/Overcraft.vectorcraft"
cp designcraft-library/Overcraft.dclib "$APP/Contents/Resources/Overcraft.dclib"
(cd figcraft-plugin && cargo build --release --target wasm32-unknown-unknown -q && cp target/wasm32-unknown-unknown/release/overcraft_figcraft.wasm .)
mkdir -p "$APP/Contents/Resources/FigCraft"
cp figcraft-plugin/figcraft-plugin.json figcraft-plugin/overcraft_figcraft.wasm "$APP/Contents/Resources/FigCraft/"
mkdir -p "$APP/Contents/Resources/Blender" && rsync -a --delete --exclude __pycache__ blender-addon/overcraft_blender "$APP/Contents/Resources/Blender/"
[ -f app/icon/Overcraft.icns ] || (cd app/icon && swift make_icon.swift Overcraft.iconset && iconutil -c icns Overcraft.iconset -o Overcraft.icns)
cp app/icon/Overcraft.icns "$APP/Contents/Resources/Overcraft.icns"

swiftc -O -parse-as-library -target arm64-apple-macos13 \
  -o "$APP/Contents/MacOS/Overcraft" app/Sources/*.swift

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Overcraft</string>
  <key>CFBundleDisplayName</key><string>Overcraft</string>
  <key>CFBundleIdentifier</key><string>app.overcraft.Overcraft</string>
  <key>CFBundleIconFile</key><string>Overcraft</string>
  <key>CFBundleExecutable</key><string>Overcraft</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>app.overcraft.Overcraft</string>
    <key>CFBundleURLSchemes</key><array><string>overcraft</string></array>
  </dict></array>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
xattr -cr "$APP"
codesign --force --deep --sign - "$APP"
mkdir -p build && rm -rf build/Overcraft.app && ditto "$APP" build/Overcraft.app
echo "Built build/Overcraft.app"
