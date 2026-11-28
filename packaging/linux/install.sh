#!/bin/sh
# Installs Overcraft for this user: ~/.local/bin/overcraft, a menu entry, then starts it.
set -e
cd "$(dirname "$0")"
mkdir -p "$HOME/.local/bin"
cp overcraft "$HOME/.local/bin/overcraft"
chmod +x "$HOME/.local/bin/overcraft"
pkill -x overcraft 2>/dev/null || true
nohup "$HOME/.local/bin/overcraft" >/dev/null 2>&1 &
echo "Overcraft installé dans ~/.local/bin/overcraft et lancé (Setup dans une fenêtre)."
