#!/bin/sh
# Overcraft 1.1.0 installer for macOS and Linux. No program stays running afterwards.
#   1. Copies the EffectCraft panel to <EffectCraft>/Scripts/ScriptUI Panels/Overcraft 1.1.0/.
#   2. Opens VectorCraft with the two plug-ins (menu commands, panel) so you can confirm them.
#   3. Makes VectorCraft's control token (<Overcraft>/VectorCraft/control.token, 0600) and sets
#      VECTORCRAFT_CONTROL_PORT=7979 and VECTORCRAFT_CONTROL_TOKEN_FILE for your session
#      (skip with --sans-port). VectorCraft 0.25+ answers its port only after authentication.
#   4. Puts the FigCraft plug-in, the DesignCraft library and PhotoCraft's token and exchange
#      folder in <Overcraft>/; sets the FigCraft, DesignCraft and PhotoCraft control ports too.
#      The EffectCraft panel installs them in each app when it first sees it open.
#   5. Copies the Blender add-on (overcraft_blender) into each Blender version's add-ons folder
#      and turns it on (Blender must be closed for that to stick).
# Usage: sh install.sh [--sans-port]
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
PORT=7979
SET_PORT=1
while [ $# -gt 0 ]; do
  case "$1" in
    --sans-port|--no-port) SET_PORT=0 ;;
  esac
  shift
done

case "$(uname -s)" in
  Darwin)
    SUPPORT="$HOME/Library/Application Support"
    EC="$SUPPORT/EffectCraft"
    ROOT="$SUPPORT"
    OC="$SUPPORT/Overcraft"
    ;;
  *)
    SUPPORT="${XDG_CONFIG_HOME:-$HOME/.config}"
    EC="$SUPPORT/effectcraft"
    ROOT="$SUPPORT|lower"
    OC="$SUPPORT/overcraft"
    ;;
esac

PANEL_DIR="$EC/Scripts/ScriptUI Panels/Overcraft 1.1.0"
mkdir -p "$PANEL_DIR"
# The panel can't find the home folder by itself: write the apps' folder into it.
sed -e "s|@@ROOT@@|$ROOT|" "$HERE/Overcraft.jsx" > "$PANEL_DIR/Overcraft.jsx"
echo "✓ EffectCraft panel: Window ▸ Overcraft 1.1.0 ▸ Overcraft.jsx"

# FigCraft plug-in, DesignCraft library, PhotoCraft exchange folder: the EffectCraft panel
# installs them in each app the first time it sees the app open with its port.
mkdir -p "$OC/FigCraft" "$OC/DesignCraft" "$OC/PhotoCraft/out"
rm -f "$OC/language"   # left by an earlier 1.1.0 build that had two languages
cp "$HERE/figcraft/figcraft-plugin.json" "$OC/FigCraft/"
cp "$HERE/figcraft/overcraft_figcraft.wasm" "$OC/FigCraft/"
cp "$HERE/Overcraft.dclib" "$OC/DesignCraft/"
PCTOKEN="$OC/PhotoCraft/control.token"
[ -s "$PCTOKEN" ] || (umask 077; od -An -N32 -tx1 /dev/urandom | tr -d ' \n' > "$PCTOKEN")
chmod 600 "$PCTOKEN"

TOKEN="$OC/VectorCraft/control.token"
if [ "$SET_PORT" = 1 ]; then
  mkdir -p "$(dirname "$TOKEN")"
  if [ ! -s "$TOKEN" ]; then
    (umask 077; od -An -N32 -tx1 /dev/urandom | tr -d ' \n' > "$TOKEN")
  fi
  chmod 600 "$TOKEN"
  case "$(uname -s)" in
    Darwin)
      launchctl setenv VECTORCRAFT_CONTROL_PORT "$PORT"
      launchctl setenv VECTORCRAFT_CONTROL_TOKEN_FILE "$TOKEN"
      launchctl setenv FIGCRAFT_CONTROL_PORT 7981
      launchctl setenv DESIGNCRAFT_CONTROL_PORT 7983
      launchctl setenv PHOTOCRAFT_CONTROL_PORT 7985
      launchctl setenv PHOTOCRAFT_CONTROL_TOKEN_FILE "$PCTOKEN"
      launchctl setenv PHOTOCRAFT_AUTOMATION_WRITE_ROOT "$OC/PhotoCraft/out"
      launchctl setenv PHOTOCRAFT_AUTOMATION_READ_ROOT "$OC/PhotoCraft/out"
      # Again at each login (a launch agent that only sets the variables, then exits).
      AGENT="$HOME/Library/LaunchAgents/app.overcraft.env.plist"
      mkdir -p "$(dirname "$AGENT")"
      cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>app.overcraft.env</string>
  <key>ProgramArguments</key><array>
    <string>/bin/sh</string><string>-c</string>
    <string>/bin/launchctl setenv VECTORCRAFT_CONTROL_PORT '$PORT'; /bin/launchctl setenv VECTORCRAFT_CONTROL_TOKEN_FILE '$TOKEN'; /bin/launchctl setenv FIGCRAFT_CONTROL_PORT 7981; /bin/launchctl setenv DESIGNCRAFT_CONTROL_PORT 7983; /bin/launchctl setenv PHOTOCRAFT_CONTROL_PORT 7985; /bin/launchctl setenv PHOTOCRAFT_CONTROL_TOKEN_FILE '$PCTOKEN'; /bin/launchctl setenv PHOTOCRAFT_AUTOMATION_WRITE_ROOT '$OC/PhotoCraft/out'; /bin/launchctl setenv PHOTOCRAFT_AUTOMATION_READ_ROOT '$OC/PhotoCraft/out'</string>
  </array>
  <key>RunAtLoad</key><true/>
</dict></plist>
PLIST
      ;;
    *)
      mkdir -p "$SUPPORT/environment.d"
      printf '# Overcraft 1.1.0: control ports and tokens of the Craft apps.\nVECTORCRAFT_CONTROL_PORT=%s\nVECTORCRAFT_CONTROL_TOKEN_FILE=%s\nFIGCRAFT_CONTROL_PORT=7981\nDESIGNCRAFT_CONTROL_PORT=7983\nPHOTOCRAFT_CONTROL_PORT=7985\nPHOTOCRAFT_CONTROL_TOKEN_FILE=%s\nPHOTOCRAFT_AUTOMATION_WRITE_ROOT=%s\nPHOTOCRAFT_AUTOMATION_READ_ROOT=%s\n' "$PORT" "$TOKEN" "$PCTOKEN" "$OC/PhotoCraft/out" "$OC/PhotoCraft/out" > "$SUPPORT/environment.d/60-overcraft.conf"
      ;;
  esac
  echo "✓ Control ports: VectorCraft $PORT (token), FigCraft 7981, DesignCraft 7983, PhotoCraft 7985 (token): used from each app's next launch"
fi

# The plug-in: VectorCraft asks you to confirm it.
case "$(uname -s)" in
  Darwin)
    if [ "$SET_PORT" = 1 ]; then
      open -a VectorCraft "$HERE/Overcraft.wasm" "$HERE/OvercraftPanel.wasm" --args --control "$PORT" --control-token-file "$TOKEN" || NOVC=1
    else
      open -a VectorCraft "$HERE/Overcraft.wasm" "$HERE/OvercraftPanel.wasm" || NOVC=1
    fi
    [ -n "$NOVC" ] && echo "VectorCraft not found: install the plug-ins later (open Overcraft.wasm and OvercraftPanel.wasm with VectorCraft)."
    ;;
  *)
    if command -v vectorcraft >/dev/null 2>&1; then
      if [ "$SET_PORT" = 1 ]; then (vectorcraft --control "$PORT" --control-token-file "$TOKEN" "$HERE/Overcraft.wasm" "$HERE/OvercraftPanel.wasm" >/dev/null 2>&1 &)
      else (vectorcraft "$HERE/Overcraft.wasm" "$HERE/OvercraftPanel.wasm" >/dev/null 2>&1 &); fi
    elif command -v flatpak >/dev/null 2>&1 && flatpak info ai.storyteller.vectorcraft >/dev/null 2>&1; then
      if [ "$SET_PORT" = 1 ]; then (flatpak run ai.storyteller.vectorcraft --control "$PORT" --control-token-file "$TOKEN" "$HERE/Overcraft.wasm" "$HERE/OvercraftPanel.wasm" >/dev/null 2>&1 &)
      else (flatpak run ai.storyteller.vectorcraft "$HERE/Overcraft.wasm" "$HERE/OvercraftPanel.wasm" >/dev/null 2>&1 &); fi
    else
      echo "VectorCraft not found: install the plug-ins later (open Overcraft.wasm and OvercraftPanel.wasm with VectorCraft)."
    fi
    ;;
esac
# Blender add-on: into every version's scripts/addons folder, then enabled if Blender is found.
case "$(uname -s)" in
  Darwin) BL="$SUPPORT/Blender"; BLBIN=/Applications/Blender.app/Contents/MacOS/Blender ;;
  *) BL="$SUPPORT/blender"; BLBIN="$(command -v blender || true)" ;;
esac
BLV="$(ls "$BL" 2>/dev/null | grep '^[0-9]' || true)"
if [ -z "$BLV" ] && [ -x "$BLBIN" ]; then BLV="$("$BLBIN" --version 2>/dev/null | head -1 | sed -n 's/^Blender \([0-9]*\.[0-9]*\).*/\1/p')"; fi
if [ -n "$BLV" ]; then
  for v in $BLV; do
    mkdir -p "$BL/$v/scripts/addons"
    rm -rf "$BL/$v/scripts/addons/overcraft_blender"
    cp -R "$HERE/overcraft_blender" "$BL/$v/scripts/addons/"
  done
  if [ -x "$BLBIN" ]; then
    "$BLBIN" -b --python-expr "import bpy, addon_utils; addon_utils.enable('overcraft_blender', default_set=True, persistent=True); bpy.ops.wm.save_userpref()" >/dev/null 2>&1 \
      && echo "Blender add-on installed and enabled: 3D Viewport ▸ sidebar (N) ▸ Overcraft." \
      || echo "Blender add-on copied: enable “Overcraft” in Preferences ▸ Add-ons."
  else
    echo "Blender add-on copied: enable “Overcraft” in Preferences ▸ Add-ons."
  fi
else
  echo "Blender not found: install the overcraft_blender folder later (Preferences ▸ Add-ons ▸ Install)."
fi
echo "→ Confirm both plug-ins in VectorCraft. Restart the apps, then click Connection in the EffectCraft panel: it opens VectorCraft's Overcraft panel."
echo "→ In EffectCraft: Settings ▸ Scripting & Expressions ▸ “Allow Scripts to Write Files and Access Network”."
echo "→ Then quit and restart your apps. The full guide: “Overcraft 1.1.0 Guide.pdf” (in French: “Guide Overcraft 1.1.0.pdf”), in this folder."
