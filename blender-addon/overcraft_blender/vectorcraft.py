# VectorCraft's control port (127.0.0.1:7979), straight from Blender: no Overcraft app in between.
#
# VectorCraft 0.25+ answers only after authentication. The add-on reads the token file the
# Overcraft installer made (VECTORCRAFT_CONTROL_TOKEN_FILE, else <Overcraft>/VectorCraft/control.token)
# and authenticates by challenge (HMAC-SHA256, as the EffectCraft panel does): the token never
# goes over the socket, and VectorCraft proves it holds the token first.
import hashlib
import hmac
import json
import os
import secrets
import socket
import tempfile

from . import paths

PORT = int(os.environ.get("VECTORCRAFT_CONTROL_PORT", "7979") or 7979)
LABEL_SERVER = "photocraft-control-v1 server"
LABEL_CLIENT = "photocraft-control-v1 client"


class VCError(Exception):
    pass


def token_file():
    return os.environ.get("VECTORCRAFT_CONTROL_TOKEN_FILE") or os.path.join(paths.support_dir(), "VectorCraft", "control.token")


def _token():
    try:
        with open(token_file()) as f:
            return f.read().strip().lower()
    except OSError:
        return None


def _mac(key, label, client, server):
    return hmac.new(key.encode(), f"{label}\n{client}\n{server}".encode(), hashlib.sha256).hexdigest()


class Connection:
    def __init__(self, timeout=30):
        tok = _token()
        if not tok:
            raise VCError("VectorCraft token not found: run Overcraft 1.1.0's install.sh (or install.ps1).")
        try:
            self.sock = socket.create_connection(("127.0.0.1", PORT), timeout=timeout)
        except OSError:
            raise VCError(f"VectorCraft is not connected (port {PORT}): open it with its control port.")
        self.file = self.sock.makefile("rwb")
        self.seq = 0
        client = secrets.token_hex(32)
        r = self._request("auth.challenge", {"clientNonce": client})
        server = r.get("serverNonce", "")
        if not hmac.compare_digest(r.get("serverProof", ""), _mac(tok, LABEL_SERVER, client, server)):
            self.close()
            raise VCError("VectorCraft did not prove it has the token: connection refused.")
        self._request("auth", {"proof": _mac(tok, LABEL_CLIENT, client, server)})

    def _request(self, method, params):
        self.seq += 1
        self.file.write((json.dumps({"id": self.seq, "method": method, "params": params}) + "\n").encode())
        self.file.flush()
        line = self.file.readline()
        if not line:
            raise VCError("VectorCraft closed the connection (window off screen?).")
        msg = json.loads(line)
        if not msg.get("ok"):
            raise VCError(str(msg.get("error") or "VectorCraft error"))
        return msg.get("result") or {}

    def run(self, command, params=None):
        return self._request("engine.execute", {"command": command, "params": params or {}})

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass

    def __enter__(self):
        return self

    def __exit__(self, *a):
        self.close()


def is_open():
    try:
        with Connection(timeout=2) as c:
            c.run("document.inspect", {"depth": 0})
        return True
    except Exception:
        return False


def selection_svg():
    """VectorCraft's selection as SVG, each object tagged "overcraft-<id>", strokes and text
    outlined; the document is then put back exactly as it was (undo)."""
    with Connection(timeout=60) as c:
        info = c.run("document.inspect", {"depth": 0})
        ids = info.get("selection") or []
        if not ids:
            raise VCError("Nothing is selected in VectorCraft.")
        doc = str(info.get("title") or info.get("fileInfoTitle") or "VectorCraft").replace(".vectorcraft", "")
        names, steps = {}, 0
        tmp = os.path.join(tempfile.gettempdir(), f"overcraft-blender-{secrets.token_hex(6)}.svg")
        try:
            for i in ids:
                key = f"overcraft-{i}"
                try:
                    n = c.run("document.node", {"id": i, "summary": True}).get("name") or ""
                    if n and not n.startswith("<"):
                        names[key] = n
                except VCError:
                    pass
                try:
                    c.run("object.setProps", {"ids": [i], "name": key}); steps += 1
                except VCError:
                    pass
            c.run("select.set", {"ids": ids})
            try:   # strokes and text become outlines, effects baked; gradients stay
                c.run("object.expand", {"object": True, "fill": False, "stroke": True}); steps += 1
            except VCError:
                pass
            c.run("document.exportSelection", {"path": tmp, "format": "svg"})
            with open(tmp, encoding="utf-8") as f:
                svg = f.read()
        finally:
            for _ in range(steps):
                try:
                    c.run("edit.undo")
                except VCError:
                    break
            try:
                c.run("select.set", {"ids": ids})
            except VCError:
                pass
            try:
                os.remove(tmp)
            except OSError:
                pass
    return svg, doc, names


# The VectorCraft Overcraft panel writes its clicks here ("<n>:<action>:<center>"); the actions
# for Blender start with "blender.".
def panel_settings_file():
    root = os.path.dirname(paths.support_dir())
    app = "vectorcraft" if os.path.basename(paths.support_dir()) == "overcraft" else "VectorCraft"
    return os.path.join(root, app, "Plug-ins", "storage", "id-app_0overcraft_0vectorcraft_0panel", "settings.json")
