# Overcraft for Blender: brings shapes from VectorCraft (through the Overcraft app) into Blender
# as clean curves or meshes, and updates them in place. Also sends 3D objects, with the camera
# and lights, to EffectCraft as a 3D model layer.
#
# Overcraft talks to this add-on over a local connection (127.0.0.1, port 7987), guarded by a
# token Overcraft writes to <Overcraft folder>/Blender/token (paths.py). Requests are
# read on a background thread and carried out on Blender's main thread (bpy isn't thread-safe).
bl_info = {
    "name": "Overcraft",
    "author": "Overcraft",
    "version": (1, 2, 0),
    "blender": (4, 2, 0),
    "location": "View3D > Sidebar (N) > Overcraft",
    "description": "VectorCraft shapes into Blender, and Blender 3D objects into EffectCraft, through the Overcraft app",
    "category": "Import-Export",
}

import json
import os
import queue
import socketserver
import threading
import time

import bpy
from bpy.props import BoolProperty, EnumProperty, FloatProperty, IntProperty, StringProperty

from . import svgparse, build, scene3d, paths

PORT = int(os.environ.get("OVERCRAFT_BLENDER_PORT", "7987"))
TOKEN_FILE = paths.TOKEN_FILE

_jobs = queue.Queue()        # (method, params, reply-queue) for the main thread
_requests = []               # panel buttons waiting for Overcraft ("pull", "update")
_state = {"status": "", "ok": True, "last_seen": 0.0, "server": None}


def _token():
    try:
        with open(TOKEN_FILE) as f:
            return f.read().strip()
    except OSError:
        return None


# --- connection (background thread) ---------------------------------------------------

class _Handler(socketserver.StreamRequestHandler):
    def handle(self):
        for raw in self.rfile:
            try:
                msg = json.loads(raw.decode("utf-8"))
            except ValueError:
                break
            tok = _token()
            given = msg.get("token") or (msg.get("params") or {}).get("token")
            if not tok or given != tok:
                self._send({"id": msg.get("id"), "ok": False, "error": "unauthorized"})
                break
            reply = queue.Queue()
            _jobs.put((msg.get("method"), msg.get("params") or {}, reply))
            try:
                ok, result = reply.get(timeout=120)
            except queue.Empty:
                ok, result = False, "Blender n'a pas répondu à temps."
            self._send({"id": msg.get("id"), "ok": ok, ("result" if ok else "error"): result})

    def _send(self, obj):
        self.wfile.write((json.dumps(obj) + "\n").encode("utf-8"))
        self.wfile.flush()


class _Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def _start_server():
    if _state["server"]:
        return
    try:
        srv = _Server(("127.0.0.1", PORT), _Handler)
    except OSError as e:
        _state["status"] = f"Port {PORT} occupé : {e}"; _state["ok"] = False
        return
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    _state["server"] = srv


def _stop_server():
    srv = _state.get("server")
    if srv:
        srv.shutdown(); srv.server_close()
        _state["server"] = None


# --- requests (main thread) -------------------------------------------------------------

def _settings():
    return bpy.context.scene.overcraft


def _do(method, params):
    _state["last_seen"] = time.time()
    if method in ("hello", "engine.commands"):
        return {"blender": bpy.app.version_string, "file": bpy.data.filepath or "", "scene": bpy.context.scene.name}
    if method == "poll":
        out = list(_requests); _requests.clear()
        return {"requests": out}
    if method == "status":
        _state["status"] = params.get("msg", ""); _state["ok"] = bool(params.get("ok", True))
        _redraw()
        return {}
    if method == "import":
        parsed = svgparse.parse(params["svg"])
        res = build.import_shapes(bpy.context, parsed, _settings(), params)
        msg = res["message"]
        if parsed["warnings"]:
            msg += " (" + ", ".join(parsed["warnings"]) + ")"
        _state["status"] = msg; _state["ok"] = True
        _redraw()
        res["message"] = msg
        return res
    raise ValueError(f"unknown method {method}")


def _tick():
    try:
        while True:
            method, params, reply = _jobs.get_nowait()
            try:
                reply.put((True, _do(method, params)))
            except Exception as e:   # report, keep serving
                _state["status"] = f"⚠ {e}"; _state["ok"] = False
                reply.put((False, str(e)))
    except queue.Empty:
        pass
    return 0.1


def _redraw():
    for win in bpy.context.window_manager.windows:
        for area in win.screen.areas:
            if area.type == "VIEW_3D":
                area.tag_redraw()


# --- settings ------------------------------------------------------------------------------

class OvercraftSettings(bpy.types.PropertyGroup):
    result: EnumProperty(name="Résultat", items=[
        ("CURVE", "Courbes", "Courbes 2D modifiables (épaisseur et biseau restent réglables)"),
        ("MESH", "Maillage", "Maillage nettoyé : doublons fusionnés, normales recalculées"),
    ], default="CURVE")
    grouping: EnumProperty(name="Objets", items=[
        ("OBJECT", "Un par objet", "Un objet Blender par objet VectorCraft (groupes : un vide parent)"),
        ("SHAPE", "Un par forme", "Chaque forme peinte devient son propre objet"),
        ("SINGLE", "Un seul", "Toute la sélection dans un seul objet (une matière par couleur)"),
    ], default="OBJECT")
    scale: FloatProperty(name="mm par pixel", default=1.0, min=0.0001, soft_max=100,
                         description="Taille dans Blender d'un pixel (point) de VectorCraft, en millimètres")
    depth: FloatProperty(name="Épaisseur", default=0.0, min=0, soft_max=1, unit="LENGTH",
                         description="Extrusion totale (0 : à plat)")
    bevel: FloatProperty(name="Biseau", default=0.0, min=0, soft_max=0.1, unit="LENGTH",
                         description="Arrondi des arêtes (limité pour ne pas déborder des formes fines)")
    bevel_resolution: IntProperty(name="Segments", default=2, min=0, max=12)
    gap: FloatProperty(name="Décalage entre formes", default=0.0002, min=0, soft_max=0.01, unit="LENGTH",
                       description="Écart en profondeur entre formes empilées, pour éviter qu'elles se chevauchent à l'écran")
    at_cursor: BoolProperty(name="Au curseur 3D", default=True,
                            description="Centre la sélection sur le curseur 3D (sinon à l'origine)")
    resolution: IntProperty(name="Précision des courbes", default=12, min=1, max=64)

    # Blender -> EffectCraft
    ec_scope: EnumProperty(name="Envoyer", items=[
        ("SELECTION", "Sélection", "Les objets sélectionnés"),
        ("SCENE", "Scène", "Tous les objets visibles de la scène"),
    ], default="SELECTION")
    ec_comp: EnumProperty(name="Dans", items=[
        ("NEW", "Nouvelle comp", "Une composition à la taille, cadence et durée de la scène Blender"),
        ("ACTIVE", "Comp active", "La composition ouverte dans EffectCraft"),
    ], default="NEW")
    ec_camera: BoolProperty(name="Caméra", default=True,
                            description="Envoie la caméra active de la scène (cadrage et focale)")
    ec_lights: BoolProperty(name="Lumières", default=True,
                            description="Envoie les lumières (intensité, couleur, ombres)")
    ec_animation: BoolProperty(name="Animation", default=True,
                               description="Envoie l'animation des objets, de la caméra et des lumières")
    ec_keys: BoolProperty(name="Clés d'animation", default=True,
                          description="Traduit les clés Blender en clés EffectCraft modifiables (position, rotation, "
                                      "échelle, focale, lumière). Désactivé : l'animation joue dans le modèle 3D")
    ec_bake: BoolProperty(name="Une clé par image", default=False,
                          description="Une clé à chaque image au lieu des seules clés Blender : exact même avec "
                                      "contraintes et drivers, mais plus lourd à retoucher")


# --- panel and buttons ---------------------------------------------------------------------

class OVERCRAFT_OT_request(bpy.types.Operator):
    bl_idname = "overcraft.request"
    bl_label = "Overcraft"
    bl_description = "Demande à Overcraft d'envoyer la sélection de VectorCraft"
    action: StringProperty(default="push")

    def execute(self, context):
        if not _state["server"]:
            _start_server()
        _requests.append({"action": self.action, "seq": time.time()})
        _state["status"] = "… demande envoyée à Overcraft"; _state["ok"] = True
        return {"FINISHED"}


class OVERCRAFT_OT_send_effectcraft(bpy.types.Operator):
    bl_idname = "overcraft.send_effectcraft"
    bl_label = "Envoyer vers EffectCraft"
    bl_description = "Exporte les objets 3D (avec caméra et lumières) et les place dans EffectCraft"

    def execute(self, context):
        if not _state["server"]:
            _start_server()
        try:
            req = scene3d.export(context, context.scene.overcraft)
        except Exception as e:
            _state["status"] = f"⚠ {e}"; _state["ok"] = False
            self.report({"ERROR"}, str(e))
            return {"CANCELLED"}
        req["seq"] = time.time()
        _requests.append(req)
        _state["status"] = f"… {req['label']} : export fait, envoi vers EffectCraft"; _state["ok"] = True
        return {"FINISHED"}


class OVERCRAFT_PT_panel(bpy.types.Panel):
    bl_space_type = "VIEW_3D"
    bl_region_type = "UI"
    bl_category = "Overcraft"
    bl_label = "Overcraft"

    def draw(self, context):
        s = context.scene.overcraft
        col = self.layout.column(align=True)
        col.scale_y = 1.4
        col.operator("overcraft.request", text="Importer depuis VectorCraft", icon="IMPORT").action = "push"
        col.operator("overcraft.request", text="Mettre à jour la forme", icon="FILE_REFRESH").action = "update"

        box = self.layout.box()
        box.prop(s, "result", expand=True)
        box.prop(s, "grouping")
        box.prop(s, "scale")
        box.prop(s, "at_cursor")
        sub = self.layout.box()
        sub.label(text="Volume")
        sub.prop(s, "depth")
        row = sub.row(align=True)
        row.prop(s, "bevel"); row.prop(s, "bevel_resolution", text="")
        sub.prop(s, "gap")
        sub.prop(s, "resolution")

        ec = self.layout.box()
        ec.label(text="Vers EffectCraft", icon="EXPORT")
        big = ec.column(align=True); big.scale_y = 1.4
        big.operator("overcraft.send_effectcraft", text="Envoyer vers EffectCraft", icon="SCENE_DATA")
        ec.prop(s, "ec_scope", expand=True)
        ec.prop(s, "ec_comp", expand=True)
        row = ec.row(align=True)
        row.prop(s, "ec_camera", toggle=True); row.prop(s, "ec_lights", toggle=True); row.prop(s, "ec_animation", toggle=True)
        keys = ec.column(align=True)
        keys.enabled = s.ec_animation
        keys.prop(s, "ec_keys", icon="KEYFRAME_HLT")
        sub = keys.row(); sub.enabled = s.ec_keys
        sub.prop(s, "ec_bake")

        alive = time.time() - _state["last_seen"] < 10
        info = self.layout.column()
        info.label(text=("● Overcraft connecté" if alive else "○ Overcraft pas encore vu"))
        if not _token():
            info.label(text="Installe le plug-in depuis Overcraft (Setup)", icon="ERROR")
        if _state["status"]:
            for line in _wrap(_state["status"], 38):
                info.label(text=line, icon=("NONE" if _state["ok"] else "ERROR"))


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


classes = (OvercraftSettings, OVERCRAFT_OT_request, OVERCRAFT_OT_send_effectcraft, OVERCRAFT_PT_panel)


def register():
    for c in classes:
        bpy.utils.register_class(c)
    bpy.types.Scene.overcraft = bpy.props.PointerProperty(type=OvercraftSettings)
    _start_server()
    if not bpy.app.timers.is_registered(_tick):
        bpy.app.timers.register(_tick, persistent=True)


def unregister():
    if bpy.app.timers.is_registered(_tick):
        bpy.app.timers.unregister(_tick)
    _stop_server()
    del bpy.types.Scene.overcraft
    for c in reversed(classes):
        bpy.utils.unregister_class(c)
