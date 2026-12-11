# Overcraft's own folder, the same one the Overcraft app uses on each system:
#   macOS    ~/Library/Application Support/Overcraft
#   Windows  %APPDATA%\Overcraft
#   Linux    $XDG_CONFIG_HOME/overcraft, else ~/.config/overcraft
import os
import sys


def support_dir():
    if sys.platform == "darwin":
        return os.path.expanduser("~/Library/Application Support/Overcraft")
    if sys.platform.startswith("win"):
        base = os.environ.get("APPDATA") or os.path.expanduser("~\\AppData\\Roaming")
        return os.path.join(base, "Overcraft")
    base = os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config")
    return os.path.join(base, "overcraft")


BLENDER_DIR = os.path.join(support_dir(), "Blender")
TOKEN_FILE = os.path.join(BLENDER_DIR, "token")
EXPORT_DIR = os.path.join(BLENDER_DIR, "exports")
# Blender → EffectCraft: the add-on writes the newest export's request here; the EffectCraft
# Overcraft panel watches the file and builds the 3D comp.
REQUEST_FILE = os.path.join(BLENDER_DIR, "request.json")
