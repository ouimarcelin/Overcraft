# Overcraft 1.1.0 for Blender: brings shapes from VectorCraft into Blender as clean curves or
# meshes, and updates them in place. No Overcraft app in between:
#   - the add-on reads VectorCraft's selection itself, on its control port (vectorcraft.py);
#   - the buttons of VectorCraft's Overcraft panel ("Vers Blender", ...) write "<n>:blender.<action>:..."
#     to that panel's settings.json; a timer here watches the file and runs the action.
bl_info = {
    "name": "Overcraft",
    "author": "Overcraft",
    "version": (1, 1, 0),
    "blender": (4, 2, 0),
    "location": "View3D > Sidebar (N) > Overcraft",
    "description": "VectorCraft shapes into Blender, and Blender 3D scenes into EffectCraft, without a launcher",
    "category": "Import-Export",
}

import base64
import json
import os
import threading
import time

import bpy
from bpy.props import BoolProperty, EnumProperty, FloatProperty, IntProperty, StringProperty

from . import svgparse, build, vectorcraft, scene3d, paths

_state = {"status": "", "ok": True, "panel_mtime": None, "panel_last": None, "checked": 0.0, "connected": False}


def _settings():
    return bpy.context.scene.overcraft


def _set_status(msg, ok=True):
    _state["status"] = msg; _state["ok"] = ok
    _redraw()


def run_action(action):
    """action: push (one object per VectorCraft object), split (one per shape), combine (one object),
    update (replace what was sent before)."""
    try:
        svg, doc, names = vectorcraft.selection_svg()
        parsed = svgparse.parse(svg)
        res = build.import_shapes(bpy.context, parsed, _settings(),
                                  {"doc": doc, "name": doc, "action": action, "names": names})
        msg = res["message"]
        if parsed["warnings"]:
            msg += " (" + ", ".join(parsed["warnings"]) + ")"
        _set_status(msg, True)
        return True
    except Exception as e:
        _set_status(f"⚠ {e}", False)
        return False


# --- VectorCraft's Overcraft panel ---------------------------------------------------------------

def _panel_last():
    path = vectorcraft.panel_settings_file()
    try:
        mtime = os.path.getmtime(path)
    except OSError:
        return None, None
    if mtime == _state["panel_mtime"]:
        return mtime, _state["panel_last"]
    try:
        with open(path, encoding="utf-8") as f:
            raw = json.load(f).get("last")
        return mtime, (base64.b64decode(raw).decode("utf-8") if raw else "")
    except (OSError, ValueError):
        return None, None


def _tick():
    mtime, last = _panel_last()
    if mtime is not None and mtime != _state["panel_mtime"]:
        first = _state["panel_mtime"] is None
        changed = last != _state["panel_last"]
        _state["panel_mtime"], _state["panel_last"] = mtime, last
        if not first and changed and last:
            parts = last.split(":")
            if len(parts) > 1 and parts[1].startswith("blender."):
                run_action(parts[1][len("blender."):])
    now = time.time()
    if now - _state["checked"] > 5:   # connection light, checked off the main thread
        _state["checked"] = now
        threading.Thread(target=_check, daemon=True).start()
    if _state.get("redraw"):
        _state["redraw"] = False
        _redraw()
    return 0.3


def _check():
    up = vectorcraft.is_open()
    if up != _state["connected"]:
        _state["connected"] = up; _state["redraw"] = True


def _redraw():
    wm = getattr(bpy.context, "window_manager", None)
    if not wm:
        return
    for win in wm.windows:
        for area in win.screen.areas:
            if area.type == "VIEW_3D":
                area.tag_redraw()


# --- settings ------------------------------------------------------------------------------------

class OvercraftSettings(bpy.types.PropertyGroup):
    result: EnumProperty(name="Result", items=[
        ("CURVE", "Curves", "Editable 2D curves (depth and bevel stay adjustable)"),
        ("MESH", "Mesh", "Clean mesh: doubles merged, normals recalculated"),
    ], default="CURVE")
    grouping: EnumProperty(name="Objects", items=[
        ("OBJECT", "One per object", "One Blender object per VectorCraft object (groups: a parent empty)"),
        ("SHAPE", "One per shape", "Each painted shape becomes its own object"),
        ("SINGLE", "Just one", "The whole selection in one object (one material per color)"),
    ], default="OBJECT")
    scale: FloatProperty(name="mm per pixel", default=1.0, min=0.0001, soft_max=100,
                         description="Size in Blender of one VectorCraft pixel (point), in millimeters")
    depth: FloatProperty(name="Depth", default=0.0, min=0, soft_max=1, unit="LENGTH",
                         description="Total extrusion (0: flat)")
    bevel: FloatProperty(name="Bevel", default=0.0, min=0, soft_max=0.1, unit="LENGTH",
                         description="Rounded edges (limited so thin shapes do not overflow)")
    bevel_resolution: IntProperty(name="Segments", default=2, min=0, max=12)
    gap: FloatProperty(name="Gap between shapes", default=0.0002, min=0, soft_max=0.01, unit="LENGTH",
                       description="Depth offset between stacked shapes, so they do not flicker on screen")
    at_cursor: BoolProperty(name="At 3D cursor", default=True,
                            description="Centers the selection on the 3D cursor (otherwise at the origin)")
    resolution: IntProperty(name="Curve resolution", default=12, min=1, max=64)

    # Blender -> EffectCraft
    ec_scope: EnumProperty(name="Send", items=[
        ("SELECTION", "Selection", "The selected objects"),
        ("SCENE", "Scene", "All visible objects in the scene"),
    ], default="SELECTION")
    ec_comp: EnumProperty(name="Into", items=[
        ("NEW", "New comp", "A composition with the Blender scene's size, frame rate and length"),
        ("ACTIVE", "Active comp", "The composition open in EffectCraft"),
    ], default="NEW")
    ec_camera: BoolProperty(name="Camera", default=True,
                            description="Sends the scene's active camera (framing and focal length)")
    ec_lights: BoolProperty(name="Lights", default=True,
                            description="Sends the lights (intensity, color, shadows)")
    ec_animation: BoolProperty(name="Animation", default=True,
                               description="Sends the animation of objects, camera and lights")
    ec_keys: BoolProperty(name="Keyframes", default=True,
                          description=("Turns Blender keys into editable EffectCraft keys (position, rotation, "
                                         "scale, focal length, light). Off: the animation plays inside the 3D model"))
    ec_bake: BoolProperty(name="One key per frame", default=False,
                          description=("A key on every frame instead of Blender's keys only: exact even with "
                                         "constraints and drivers, but heavier to edit"))


# --- panel and buttons ---------------------------------------------------------------------------

class OVERCRAFT_OT_import(bpy.types.Operator):
    bl_idname = "overcraft.import_vectorcraft"
    bl_label = "Overcraft"
    bl_description = "Imports VectorCraft's selection"
    action: StringProperty(default="push")

    def execute(self, context):
        if run_action(self.action):
            return {"FINISHED"}
        self.report({"ERROR"}, _state["status"].lstrip("⚠ "))
        return {"CANCELLED"}


def send_effectcraft(context):
    """Exports the 3D objects and leaves a request for EffectCraft's Overcraft panel, which
    builds the comp at its next check (about a second)."""
    req = scene3d.export(context, context.scene.overcraft)
    req["seq"] = time.time()
    os.makedirs(paths.BLENDER_DIR, exist_ok=True)
    tmp = paths.REQUEST_FILE + ".part"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(req, f)
    os.replace(tmp, paths.REQUEST_FILE)
    return req


class OVERCRAFT_OT_send_effectcraft(bpy.types.Operator):
    bl_idname = "overcraft.send_effectcraft"
    bl_label = "Send to EffectCraft"
    bl_description = "Exports the 3D objects (with camera and lights); EffectCraft's Overcraft panel places them"

    def execute(self, context):
        try:
            req = send_effectcraft(context)
        except Exception as e:
            _set_status(f"⚠ {e}", False)
            self.report({"ERROR"}, str(e))
            return {"CANCELLED"}
        _set_status(f"{req['label']} exported: EffectCraft's Overcraft panel builds the comp.", True)
        return {"FINISHED"}


class OVERCRAFT_PT_panel(bpy.types.Panel):
    """The two main actions first; their settings in the closed sub-panels below."""
    bl_space_type = "VIEW_3D"
    bl_region_type = "UI"
    bl_category = "Overcraft"
    bl_label = "Overcraft"

    def draw(self, context):
        layout = self.layout
        layout.label(text="From VectorCraft", icon="IMPORT")
        col = layout.column(align=True)
        col.scale_y = 1.4
        col.operator("overcraft.import_vectorcraft", text="Import selection", icon="IMPORT").action = "push"
        col.operator("overcraft.import_vectorcraft", text="Update shape", icon="FILE_REFRESH").action = "update"

        layout.separator()
        layout.label(text="To EffectCraft", icon="EXPORT")
        big = layout.column(align=True)
        big.scale_y = 1.4
        big.operator("overcraft.send_effectcraft", text="Send to EffectCraft", icon="SCENE_DATA")

        info = layout.column()
        info.separator()
        info.label(text=("● VectorCraft connected" if _state["connected"] else "○ VectorCraft not connected"))
        if _state["status"]:
            for line in _wrap(_state["status"], 38):
                info.label(text=line, icon=("NONE" if _state["ok"] else "ERROR"))


class OVERCRAFT_PT_import(bpy.types.Panel):
    bl_space_type = "VIEW_3D"
    bl_region_type = "UI"
    bl_category = "Overcraft"
    bl_label = "Import settings"
    bl_parent_id = "OVERCRAFT_PT_panel"
    bl_options = {"DEFAULT_CLOSED"}

    def draw(self, context):
        s = context.scene.overcraft
        layout = self.layout
        layout.prop(s, "result", expand=True)
        layout.prop(s, "grouping")
        layout.prop(s, "scale")
        layout.prop(s, "at_cursor")
        sub = layout.box()
        sub.label(text="Volume")
        sub.prop(s, "depth")
        row = sub.row(align=True)
        row.prop(s, "bevel"); row.prop(s, "bevel_resolution", text="")
        sub.prop(s, "gap")
        sub.prop(s, "resolution")


class OVERCRAFT_PT_send(bpy.types.Panel):
    bl_space_type = "VIEW_3D"
    bl_region_type = "UI"
    bl_category = "Overcraft"
    bl_label = "Send settings"
    bl_parent_id = "OVERCRAFT_PT_panel"
    bl_options = {"DEFAULT_CLOSED"}

    def draw(self, context):
        s = context.scene.overcraft
        layout = self.layout
        layout.prop(s, "ec_scope", expand=True)
        layout.prop(s, "ec_comp", expand=True)
        row = layout.row(align=True)
        row.prop(s, "ec_camera", toggle=True); row.prop(s, "ec_lights", toggle=True); row.prop(s, "ec_animation", toggle=True)
        keys = layout.column(align=True)
        keys.enabled = s.ec_animation
        keys.prop(s, "ec_keys", icon="KEYFRAME_HLT")
        sub = keys.row(); sub.enabled = s.ec_keys
        sub.prop(s, "ec_bake")


def _wrap(text, n):
    words, lines, cur = text.split(), [], ""
    for w in words:
        if len(cur) + len(w) + 1 > n and cur:
            lines.append(cur); cur = w
        else:
            cur = (cur + " " + w).strip()
    if cur:
        lines.append(cur)
    return lines[:4]


classes = (OvercraftSettings, OVERCRAFT_OT_import, OVERCRAFT_OT_send_effectcraft, OVERCRAFT_PT_panel,
           OVERCRAFT_PT_import, OVERCRAFT_PT_send)


def register():
    for c in classes:
        bpy.utils.register_class(c)
    bpy.types.Scene.overcraft = bpy.props.PointerProperty(type=OvercraftSettings)
    if not bpy.app.timers.is_registered(_tick):
        bpy.app.timers.register(_tick, first_interval=1.0, persistent=True)


def unregister():
    if bpy.app.timers.is_registered(_tick):
        bpy.app.timers.unregister(_tick)
    del bpy.types.Scene.overcraft
    for c in reversed(classes):
        bpy.utils.unregister_class(c)
