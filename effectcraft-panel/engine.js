// Overcraft 1.1.0: EffectCraft panel that is also the relay (no Overcraft app).
// Window > Overcraft 1.1.0 > Overcraft.jsx (dockable ScriptUI panel).
//
// Prototype scope: VectorCraft -> EffectCraft, "Transfer" and "Send as separate layers".
//
// How a transfer starts:
//   * In VectorCraft, Object > Plug-ins > Overcraft > Envoyer vers EffectCraft (or Envoyer en
//     calques séparés). The plug-in can't reach the network: it writes the selection into its
//     cache (selection.bin) and bumps a counter in its settings.json. This panel watches that
//     file every 300 ms.
//   * Or a button of this panel.
//
// Where the shapes come from:
//   * VectorCraft's control port (127.0.0.1:7979) when VectorCraft runs with it: VectorCraft's
//     own SVG exporter (text, effects, gradients exact).
//   * Otherwise the plug-in's cache (paths, fills, strokes only), converted to SVG here.
//
// Needs Preferences > Scripting & Expressions > "Allow Scripts to Write Files and Access
// Network" (EffectCraft gates sockets and files outside the project behind it).
//
// Two contexts: EffectCraft runs app.scheduleTask code in its own global, not in the panel's.
// So the watcher task reads this same file and evaluates it there with OC11_ENGINE_ONLY set (no panel is
// built), and reports through EffectCraft's script settings ("status", "link"), which the panel
// shows. The panel's buttons run the transfer in the panel's own context.

var OC11_ENGINE_ONLY;   // true in the task context (set before $.evalFile); a var never resets it

var OC11_VERSION = "1.1.0";
var OC11_SECTION = "Overcraft 1.1.0";
var OC11_PORT_VC = 7979;
var OC11_PLUGIN_STORAGE = "id-app_0overcraft_0vectorcraft";
var OC11_PANEL_STORAGE = "id-app_0overcraft_0vectorcraft_0panel";   // the VectorCraft panel plug-in
var OC11_lastPanelSettings = null;   // its settings.json as last seen
var OC11_cacheFile = null;           // the cache the action in progress reads (null: the filter's)
var OC11_ui = null;
var OC11_busy = false;
var OC11_lastSettings = null;   // plug-in settings.json as last seen
var OC11_lastCheck = 0;
var OC11_paths = null;
// The installer writes the apps' common folder here ("<folder>" or "<folder>|lower" on Linux):
// EffectCraft gives scripts no home folder and no full path of their own file.
var OC11_ROOT = "@@ROOT@@";

// ------------------------------------------------------------------ small helpers

function OC11_get(key, fallback) {
  try {
    if (app.settings.haveSetting(OC11_SECTION, key)) return app.settings.getSetting(OC11_SECTION, key);
  } catch (e) {}
  return fallback;
}
function OC11_set(key, value) { try { app.settings.saveSetting(OC11_SECTION, key, String(value)); } catch (e) {} }
function OC11_parse(t) { try { return JSON.parse(t); } catch (e) { return null; } }
function OC11_now() { return (new Date()).getTime(); }

function OC11_num(v) { var n = Number(v); return (v === null || v === undefined || v === "" || isNaN(n)) ? null : n; }
function OC11_fmt(v) {
  var s = (Math.round(v * 1000) / 1000).toString();
  return s === "-0" ? "0" : s;
}
function OC11_xml(s) {
  return String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
}

// base64 (the plug-in stores its settings as base64 strings) to a UTF-8 decoded string.
function OC11_b64(s) {
  var A = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  var bytes = [], buf = 0, bits = 0;
  s = String(s).replace(/[^A-Za-z0-9+\/]/g, "");
  for (var i = 0; i < s.length; i++) {
    buf = (buf << 6) | A.indexOf(s.charAt(i));
    bits += 6;
    if (bits >= 8) { bits -= 8; bytes.push((buf >> bits) & 255); }
  }
  var out = "";
  for (var k = 0; k < bytes.length; k++) out += "%" + ("0" + bytes[k].toString(16)).slice(-2);
  try { return decodeURIComponent(out); } catch (e) { return ""; }
}

// Rect from {x,y,width,height}, {left,top,right,bottom} or [x0,y0,x1,y1].
function OC11_rect(v) {
  if (!v) return null;
  if (v instanceof Array) {
    if (v.length !== 4) return null;
    return { x: +v[0], y: +v[1], w: v[2] - v[0], h: v[3] - v[1] };
  }
  if (OC11_num(v.width) !== null) return { x: +v.x, y: +v.y, w: +v.width, h: +v.height };
  if (OC11_num(v.right) !== null) return { x: +v.left, y: +v.top, w: v.right - v.left, h: v.bottom - v.top };
  return null;
}
function OC11_union(rs) {
  var out = null;
  for (var i = 0; i < rs.length; i++) {
    var r = rs[i];
    if (!r) continue;
    if (!out) { out = { x: r.x, y: r.y, w: r.w, h: r.h }; continue; }
    var x0 = Math.min(out.x, r.x), y0 = Math.min(out.y, r.y);
    var x1 = Math.max(out.x + out.w, r.x + r.w), y1 = Math.max(out.y + out.h, r.y + r.h);
    out = { x: x0, y: y0, w: x1 - x0, h: y1 - y0 };
  }
  return out;
}

// ------------------------------------------------------------------ paths (macOS, Windows, Linux)
// The apps keep their files side by side: ~/Library/Application Support/<App> (macOS),
// %APPDATA%\<App> (Windows), ~/.config/<app> (Linux, lower case). This panel lives in
// <EffectCraft folder>/Scripts/ScriptUI Panels/…, so its own path gives the others.

function OC11_makePaths(root, lower) {
  var self = root.replace(/\/$/, "") + "/" + (lower ? "effectcraft" : "EffectCraft") + "/Scripts/ScriptUI Panels/Overcraft 1.1.0/Overcraft.jsx";
  var app = function (name) { return root.replace(/\/$/, "") + "/" + (lower ? name.toLowerCase() : name); };
  var p = { root: root, vc: app("VectorCraft"), overcraft: app("Overcraft") };
  p.storage = p.vc + "/Plug-ins/storage/" + OC11_PLUGIN_STORAGE;
  p.settings = p.storage + "/settings.json";
  p.cache = p.storage + "/cache/selection.bin";
  p.panelSettings = p.vc + "/Plug-ins/storage/" + OC11_PANEL_STORAGE + "/settings.json";
  p.panelCache = p.vc + "/Plug-ins/storage/" + OC11_PANEL_STORAGE + "/cache/selection.bin";
  p.tmp = p.overcraft + "/tmp";
  p.vcToken = p.overcraft + "/VectorCraft/control.token";
  p.panel = self;
  return p;
}

// 1. The panel's own path, when EffectCraft gives it in full. 2. The folder the installer wrote.
// 3. The folder saved by an earlier run.
function OC11_findPaths() {
  var me = "";
  try { me = String($.fileName || ""); } catch (e) {}
  var parts = me.split(/[\/\\]+/);
  for (var i = parts.length - 1; i > 0; i--) {
    if (parts[i].toLowerCase() === "effectcraft") {
      var root = parts.slice(0, i).join("/") || "/";
      var lower = parts[i] === "effectcraft";
      OC11_set("root", root + (lower ? "|lower" : ""));
      return OC11_makePaths(root, lower);
    }
  }
  var saved = OC11_ROOT.indexOf("@@") < 0 ? OC11_ROOT : String(OC11_get("root", ""));
  if (!saved) return null;
  var bits = saved.split("|");
  return OC11_makePaths(bits[0], bits[1] === "lower");
}

// ------------------------------------------------------------------ files

// Text of a file, or null. Throws OC11_GATE when EffectCraft's scripting gate is closed.
function OC11_GATE() {
  return "Turn on EffectCraft ▸ Settings ▸ Scripting & Expressions ▸ “Allow Scripts to Write Files and Access Network”.";
}
function OC11_isGate(e) { return /Allow Scripts to Write Files/i.test(String(e && e.message || e)); }

function OC11_read(path) {
  var f = new File(path);
  f.encoding = "UTF-8";
  try {
    if (!f.exists) return null;
    if (!f.open("r")) return null;
    var t = f.read();
    f.close();
    return t;
  } catch (e) {
    if (OC11_isGate(e)) throw new Error(OC11_GATE());
    return null;
  }
}

// ------------------------------------------------------------------ control channel
// One JSON object per line on 127.0.0.1:<port>, the same protocol the Overcraft app used.
// VectorCraft 0.25+ answers only after authentication with its control token (64 hex digits,
// in <Overcraft>/VectorCraft/control.token, given to VectorCraft with --control-token-file).
// Challenge, as PhotoCraft does it: the token never goes over the socket, and VectorCraft
// proves it holds it before the panel sends anything.

// SHA-256 over an array of bytes; returns bytes.
function OC11_sha256(bytes) {
  var K = [0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2];
  var H = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19];
  var m = bytes.slice(0), bitLen = bytes.length * 8;
  m.push(0x80);
  while (m.length % 64 !== 56) m.push(0);
  for (var i = 7; i >= 0; i--) m.push(i >= 4 ? 0 : (bitLen >>> (i * 8)) & 255);
  var W = new Array(64);
  var rotr = function (x, n) { return (x >>> n) | (x << (32 - n)); };
  for (var off = 0; off < m.length; off += 64) {
    for (var t = 0; t < 16; t++) W[t] = (m[off + 4 * t] << 24) | (m[off + 4 * t + 1] << 16) | (m[off + 4 * t + 2] << 8) | m[off + 4 * t + 3];
    for (t = 16; t < 64; t++) {
      var s0 = rotr(W[t - 15], 7) ^ rotr(W[t - 15], 18) ^ (W[t - 15] >>> 3);
      var s1 = rotr(W[t - 2], 17) ^ rotr(W[t - 2], 19) ^ (W[t - 2] >>> 10);
      W[t] = (W[t - 16] + s0 + W[t - 7] + s1) | 0;
    }
    var a = H[0], b = H[1], c = H[2], d = H[3], e = H[4], f = H[5], g = H[6], h = H[7];
    for (t = 0; t < 64; t++) {
      var S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
      var t1 = (h + S1 + ((e & f) ^ (~e & g)) + K[t] + W[t]) | 0;
      var S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
      var t2 = (S0 + ((a & b) ^ (a & c) ^ (b & c))) | 0;
      h = g; g = f; f = e; e = (d + t1) | 0; d = c; c = b; b = a; a = (t1 + t2) | 0;
    }
    H[0] = (H[0] + a) | 0; H[1] = (H[1] + b) | 0; H[2] = (H[2] + c) | 0; H[3] = (H[3] + d) | 0;
    H[4] = (H[4] + e) | 0; H[5] = (H[5] + f) | 0; H[6] = (H[6] + g) | 0; H[7] = (H[7] + h) | 0;
  }
  var out = [];
  for (i = 0; i < 8; i++) out.push((H[i] >>> 24) & 255, (H[i] >>> 16) & 255, (H[i] >>> 8) & 255, H[i] & 255);
  return out;
}
function OC11_bytes(str) {   // ASCII only (tokens, nonces, labels)
  var b = [];
  for (var i = 0; i < str.length; i++) b.push(str.charCodeAt(i) & 255);
  return b;
}
function OC11_hexOf(bytes) {
  var s = "";
  for (var i = 0; i < bytes.length; i++) s += ("0" + bytes[i].toString(16)).slice(-2);
  return s;
}
function OC11_hmac(key, msg) {
  var k = OC11_bytes(key);
  if (k.length > 64) k = OC11_sha256(k);
  while (k.length < 64) k.push(0);
  var ipad = [], opad = [];
  for (var i = 0; i < 64; i++) { ipad.push(k[i] ^ 0x36); opad.push(k[i] ^ 0x5c); }
  return OC11_hexOf(OC11_sha256(opad.concat(OC11_sha256(ipad.concat(OC11_bytes(msg))))));
}
function OC11_nonce() {
  var s = "";
  for (var i = 0; i < 32; i++) s += ("0" + Math.floor(Math.random() * 256).toString(16)).slice(-2);
  return s;
}

function OC11_token() {
  var t = OC11_paths ? OC11_read(OC11_paths.vcToken) : null;
  return t ? String(t).replace(/\s+/g, "").toLowerCase() : "";
}

// One request on an open socket.
function OC11_request(s, method, params) {
  s.writeln(JSON.stringify({ id: 1, method: method, params: params || {} }));
  var r = OC11_parse(s.readln());
  if (!r) throw new Error("VectorCraft: unreadable answer");
  if (r.ok !== true) throw new Error("VectorCraft: " + (r.error || "unknown error"));
  return r.result;
}

function OC11_authenticate(s) {
  var token = OC11_token();
  if (!/^[0-9a-f]{64}$/.test(token)) throw new Error("VectorCraft: control token missing (run install.sh or install.ps1 again).");
  var client = OC11_nonce();
  var r = OC11_request(s, "auth.challenge", { clientNonce: client }) || {};
  var server = String(r.serverNonce || ""), proof = String(r.serverProof || "").toLowerCase();
  if (!server || !proof) throw new Error("VectorCraft: invalid authentication challenge");
  var label = function (who) { return "photocraft-control-v1 " + who + "\n" + client + "\n" + server; };
  if (OC11_hmac(token, label("server")) !== proof) throw new Error("VectorCraft did not prove it holds the token (nothing was sent).");
  OC11_request(s, "auth", { proof: OC11_hmac(token, label("client")) });
}

function OC11_call(port, method, params, timeout) {
  var s;
  try { s = new Socket(); } catch (e) {
    throw new Error(OC11_isGate(e) ? OC11_GATE() : String(e.message || e));
  }
  s.timeout = timeout || 30;
  if (!s.open("127.0.0.1:" + port, "UTF-8")) return { closed: true };
  try {
    OC11_authenticate(s);
    return { result: OC11_request(s, method, params) };
  } finally {
    s.close();
  }
}

function OC11_vcOpen() {
  try { return !OC11_call(OC11_PORT_VC, "engine.commands", {}, 2).closed; } catch (e) { return false; }
}

function OC11_vc(command, params) {
  var r = OC11_call(OC11_PORT_VC, "engine.execute", { command: command, params: params || {} }, 30);
  if (r.closed) throw new Error("VectorCraft is not open with its control port (" + OC11_PORT_VC + ").");
  return r.result;
}

// ------------------------------------------------------------------ SVG from the plug-in's cache
// (port of svgwriter.go: VectorCraft path objects → one SVG)

function OC11_hex(color) {
  var c = color || {};
  var r = 0, g = 0, b = 0;
  if (c.model === "rgb") { r = +c.r || 0; g = +c.g || 0; b = +c.b || 0; }
  else if (c.model === "gray") { r = g = b = 1 - (+c.k || 0); }
  else if (c.model === "cmyk") {
    var k = +c.k || 0;
    r = (1 - (+c.c || 0)) * (1 - k); g = (1 - (+c.m || 0)) * (1 - k); b = (1 - (+c.y || 0)) * (1 - k);
  } else if (c.model === "lab") {
    var fy = ((+c.l || 0) + 16) / 116, fx = fy + (+c.a || 0) / 500, fz = fy - (+c.b || 0) / 200;
    var f = function (t) { return t * t * t > 0.008856 ? t * t * t : (t - 16 / 116) / 7.787; };
    var X = 0.95047 * f(fx), Y = f(fy), Z = 1.08883 * f(fz);
    var gm = function (v) { return v <= 0.0031308 ? 12.92 * v : 1.055 * Math.pow(v, 1 / 2.4) - 0.055; };
    r = gm(3.2406 * X - 1.5372 * Y - 0.4986 * Z); g = gm(-0.9689 * X + 1.8758 * Y + 0.0415 * Z); b = gm(0.0557 * X - 0.2040 * Y + 1.0570 * Z);
  }
  var h = function (v) { return ("0" + Math.round(Math.min(Math.max(v, 0), 1) * 255).toString(16)).slice(-2); };
  return "#" + h(r) + h(g) + h(b);
}

function OC11_paint(p, id, defs) {
  if (!p) return "none";
  if (p.type === "solid") return OC11_hex(p.color);
  if (p.type === "gradient") {
    var g = p.gradient || {};
    var stops = [];
    var list = g.stops || [];
    for (var i = 0; i < list.length; i++) {
      var s = list[i];
      stops.push('      <stop offset="' + OC11_fmt(+s.offset || 0) + '" stop-color="' + OC11_hex(s.color) +
                 '" stop-opacity="' + OC11_fmt(OC11_num(s.opacity) === null ? 1 : +s.opacity) + '"/>');
    }
    if (g.kind === "Radial") {
      defs.push('    <radialGradient id="' + id + '">\n' + stops.join("\n") + "\n    </radialGradient>");
    } else {
      var a = (+p.angle || 0) * Math.PI / 180;
      defs.push('    <linearGradient id="' + id + '" x1="' + OC11_fmt(0.5 - Math.cos(a) / 2) + '" y1="' + OC11_fmt(0.5 + Math.sin(a) / 2) +
                '" x2="' + OC11_fmt(0.5 + Math.cos(a) / 2) + '" y2="' + OC11_fmt(0.5 - Math.sin(a) / 2) + '">\n' + stops.join("\n") + "\n    </linearGradient>");
    }
    return "url(#" + id + ")";
  }
  return "#808080";   // patterns: no SVG equivalent here
}

function OC11_pathData(path, dx, dy) {
  var d = "";
  var pt = function (q) { return OC11_fmt(q[0] + dx) + "," + OC11_fmt(q[1] + dy); };
  var subs = (path && path.subpaths) || [];
  for (var i = 0; i < subs.length; i++) {
    var an = subs[i].anchors || [];
    if (!an.length || !an[0].p) continue;
    d += "M" + pt(an[0].p);
    var seg = function (a, b) {
      if (!a.p || !b.p) return;
      if (!a.out && !b["in"]) { d += "L" + pt(b.p); return; }
      d += "C" + pt(a.out || a.p) + " " + pt(b["in"] || b.p) + " " + pt(b.p);
    };
    for (var k = 1; k < an.length; k++) seg(an[k - 1], an[k]);
    if (subs[i].closed === true) {
      if (an.length > 1) seg(an[an.length - 1], an[0]);
      d += "Z";
    }
  }
  return d;
}

function OC11_last(list) {
  if (!(list instanceof Array)) return null;
  for (var i = list.length - 1; i >= 0; i--) if (list[i] && typeof list[i] === "object") return list[i];
  return null;
}

function OC11_svgFromObjects(objects) {
  var minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
  for (var i = 0; i < objects.length; i++) {
    var o = objects[i], b = o.bounds;
    if (!(b instanceof Array) || b.length !== 4) continue;
    var pad = 0, st = o.strokes || [];
    for (var s = 0; s < st.length; s++) pad = Math.max(pad, (+st[s].width || 0) / 2);
    minX = Math.min(minX, b[0] - pad); minY = Math.min(minY, b[1] - pad);
    maxX = Math.max(maxX, b[2] + pad); maxY = Math.max(maxY, b[3] + pad);
  }
  if (minX === Infinity) { minX = 0; minY = 0; maxX = 100; maxY = 100; }
  var w = maxX - minX, h = maxY - minY, defs = [], body = [];
  for (var j = 0; j < objects.length; j++) {
    var ob = objects[j];
    var d = OC11_pathData(ob.path, -minX, -minY);
    if (!d) continue;
    var at = ['d="' + d + '"'];
    if (ob.name && String(ob.name).charAt(0) !== "<") at.push('id="' + OC11_xml(ob.name) + '"');
    var fl = OC11_last(ob.fills);
    at.push('fill="' + (fl ? OC11_paint(fl, "f" + j, defs) : "none") + '"');
    if (String(ob.fillRule || "").toLowerCase() === "evenodd") at.push('fill-rule="evenodd"');
    var sk = OC11_last(ob.strokes);
    if (sk && sk.paint) {
      at.push('stroke="' + OC11_paint(sk.paint, "s" + j, defs) + '"');
      at.push('stroke-width="' + OC11_fmt(OC11_num(sk.width) === null ? 1 : +sk.width) + '"');
      if (sk.join) at.push('stroke-linejoin="' + sk.join + '"');
      if (sk.cap) at.push('stroke-linecap="' + sk.cap + '"');
      if (OC11_num(sk.miterLimit) !== null) at.push('stroke-miterlimit="' + OC11_fmt(+sk.miterLimit) + '"');
    }
    if (OC11_num(ob.opacity) !== null && ob.opacity < 1) at.push('opacity="' + OC11_fmt(+ob.opacity) + '"');
    body.push("  <path " + at.join(" ") + "/>");
  }
  var out = '<?xml version="1.0" encoding="UTF-8"?>\n';
  out += '<svg xmlns="http://www.w3.org/2000/svg" width="' + OC11_fmt(w) + '" height="' + OC11_fmt(h) +
         '" viewBox="0 0 ' + OC11_fmt(w) + " " + OC11_fmt(h) + '">\n';
  if (defs.length) out += "  <defs>\n" + defs.join("\n") + "\n  </defs>\n";
  return out + body.join("\n") + "\n</svg>\n";
}

// ------------------------------------------------------------------ pieces (what becomes a layer)
// piece: { svg, name, center: {x,y} relative to the artboard, group: {x,y} }

function OC11_piecesFromCache(separate) {
  var text = OC11_read(OC11_cacheFile || OC11_paths.cache);
  var doc = text ? OC11_parse(text) : null;
  if (!doc) throw new Error("No selection received from the VectorCraft plug-in.");
  if (doc.tooLarge) throw new Error("Selection too large for the plug-in: open VectorCraft with its control port (" + OC11_PORT_VC + ").");
  var objects = doc.objects || [];
  if (!objects.length) throw new Error("Nothing is selected in VectorCraft (or no paths).");
  var ctx = doc.context || {};
  var ab = OC11_rect(ctx.artboard), ox = ab ? ab.x : 0, oy = ab ? ab.y : 0;
  var centre = function (v) { var r = OC11_rect(v); return r ? { x: r.x + r.w / 2 - ox, y: r.y + r.h / 2 - oy } : null; };
  var group = centre(ctx.bounds);
  var nameOf = function (o) { var n = String(o.name || ""); return n.charAt(0) === "<" ? "" : n; };
  if (!separate || objects.length === 1) {
    var n = objects.length === 1 ? (nameOf(objects[0]) || "VectorCraft") : "VectorCraft (" + objects.length + " shapes)";
    return [{ svg: OC11_svgFromObjects(objects), name: n, center: group, group: group }];
  }
  var out = [];
  for (var i = 0; i < objects.length; i++) {
    out.push({ svg: OC11_svgFromObjects([objects[i]]), name: nameOf(objects[i]) || ("Shape " + (i + 1)), center: centre(objects[i].bounds), group: group });
  }
  return out;
}

function OC11_vcName(id) {
  try {
    var n = String((OC11_vc("document.node", { id: id, summary: true }) || {}).name || "");
    return n.charAt(0) === "<" ? "" : n;
  } catch (e) { return ""; }
}

function OC11_vcSVG(ids) {
  OC11_vc("select.set", { ids: ids });
  new Folder(OC11_paths.tmp).create();
  var tmp = OC11_paths.tmp + "/sel-" + OC11_now() + "-" + Math.floor(Math.random() * 1e6) + ".svg";
  OC11_vc("document.exportSelection", { path: tmp, format: "svg" });
  var svg = OC11_read(tmp);
  try { new File(tmp).remove(); } catch (e) {}
  if (!svg) throw new Error("VectorCraft did not export any SVG.");
  return svg;
}

function OC11_piecesFromPort(separate) {
  var info = OC11_vc("document.inspect", { depth: 0 }) || {};
  var ids = info.selection || [];
  if (!ids.length) throw new Error("Nothing is selected in VectorCraft.");
  var nodes = (OC11_vc("document.inspect", { ids: ids, depth: 0 }) || {}).nodes || [];
  var rects = {};
  var all = [];
  for (var i = 0; i < nodes.length; i++) {
    var r = OC11_rect(nodes[i].bounds);
    rects[String(nodes[i].id)] = r;
    all.push(r);
  }
  var bounds = OC11_union(all);
  // The artboard under the selection's centre, else the first one.
  var boards = info.artboards || [], board = null;
  for (var b = 0; b < boards.length && bounds; b++) {
    var br = OC11_rect(boards[b]);
    var cx = bounds.x + bounds.w / 2, cy = bounds.y + bounds.h / 2;
    if (br && cx >= br.x && cx <= br.x + br.w && cy >= br.y && cy <= br.y + br.h) { board = br; break; }
  }
  if (!board) board = (boards.length && OC11_rect(boards[0])) || { x: 0, y: 0, w: 1920, h: 1080 };
  var centreIn = function (r) { return r ? { x: r.x + r.w / 2 - board.x, y: r.y + r.h / 2 - board.y } : null; };
  var group = centreIn(bounds);
  var out = [];
  try {
    if (!separate || ids.length === 1) {
      var name = ids.length === 1 ? (OC11_vcName(ids[0]) || "VectorCraft") : "VectorCraft (" + ids.length + " shapes)";
      out.push({ svg: OC11_vcSVG(ids), name: name, center: group, group: group });
    } else {
      for (var k = 0; k < ids.length; k++) {
        out.push({ svg: OC11_vcSVG([ids[k]]), name: OC11_vcName(ids[k]) || ("Shape " + (k + 1)),
                   center: centreIn(rects[String(ids[k])]), group: group });
      }
    }
  } finally {
    try { OC11_vc("select.set", { ids: ids }); } catch (e) {}
  }
  return out;
}

// ------------------------------------------------------------------ EffectCraft side

function OC11_paste(pieces, center) {
  var comp = app.project.activeItem;
  if (!(comp instanceof CompItem)) throw new Error("No composition open in EffectCraft.");
  var cw = comp.width, ch = comp.height, skipped = [];
  app.beginUndoGroup("Overcraft: transfer from VectorCraft");
  try {
    for (var i = 0; i < pieces.length; i++) {
      var p = pieces[i];
      var r = app.run("edit.pasteSvg", { svg: p.svg, name: p.name }) || {};
      if (r.layer === undefined || r.layer === null) throw new Error("EffectCraft did not create a layer.");
      app.run("layer.transform", { layers: [r.layer], op: "center" });
      var sk = r.skipped || [];
      for (var s = 0; s < sk.length; s++) skipped.push(String(sk[s]));
      var c = p.center, pos = null;
      if (!c) continue;
      if (!center) pos = [c.x, c.y];
      else if (pieces.length > 1 && p.group) pos = [cw / 2 + c.x - p.group.x, ch / 2 + c.y - p.group.y];
      if (pos) app.run("prop.set", { layer: r.layer, path: "transform/position", value: pos });
    }
  } finally {
    app.endUndoGroup();
  }
  var msg = pieces.length === 1 ? ("“" + pieces[0].name + "” added")
                                : pieces.length + " layers added";
  msg += center ? ", centered." : ".";
  if (skipped.length) msg += " Skipped: " + skipped.join(", ");
  return msg;
}

// ------------------------------------------------------------------ options, status
// Options live in the script settings (section "Overcraft 1.1.0", key "options"), so the
// watcher task sees what the panel set: {center, relative, folder, scale}.

function OC11_options() {
  var o = OC11_parse(String(OC11_get("options", ""))) || {};
  return { center: o.center !== false, relative: o.relative !== false, folder: o.folder || "./Overcraft",
           scale: o.scale > 0 ? +o.scale : 2 };
}
function OC11_center() { return OC11_options().center; }

// status: what the last action did, shown by the panel (OC11_onStatus is set there).
var OC11_onStatus = null;
function OC11_status(msg, ok) {
  var text = (ok === true ? "✓ " : ok === false ? "⚠ " : "") + msg;
  OC11_set("status", text);
  if (OC11_onStatus) OC11_onStatus(text);
}

// Which apps answer on their control port: "● the connected ones  ○ the others". fresh: check
// every port now (a click); otherwise FigCraft, DesignCraft and PhotoCraft come from the
// watcher's last check (every 3 s).
// Opens the Overcraft panel in VectorCraft. The "Overcraft" menu entry of a panel plug-in does not
// open it in VectorCraft, so the control port does it. Returns true when VectorCraft answered.
function OC11_openVcPanel() {
  try {
    var r = OC11_call(OC11_PORT_VC, "engine.execute", { command: "window.pluginPanel", params: { id: "app.overcraft.vectorcraft.panel" } }, 5);
    return !r.closed;
  } catch (e) { return false; }
}

function OC11_link(fresh) {
  var on = [], off = [];
  try { (OC11_vcOpen() ? on : off).push("VectorCraft"); } catch (e) { off.push("VectorCraft"); }
  if (typeof OC11_apps !== "undefined") {
    var names = ["FigCraft", "DesignCraft", "PhotoCraft"];
    for (var i = 0; i < names.length; i++) {
      var st = OC11_apps[names[i]];   // never checked yet (the watcher just started): check now
      var up = (fresh || !st || !st.checked) ? OC11_appOpen(names[i]) : !!st.up;
      (up ? on : off).push(names[i]);
    }
  }
  var t = (on.length ? "● " + on.join(" · ") : "No app connected") + (off.length ? "   ○ " + off.join(" · ") : "");
  if (String(OC11_get("link", "")) !== t) OC11_set("link", t);
  return t;
}

// ------------------------------------------------------------------ helpers for the actions

function OC11_plural(n, s) { return n > 1 ? s : ""; }
function OC11_stamp() {
  var d = new Date(), p = function (n) { return ("0" + n).slice(-2); };
  return d.getFullYear() + p(d.getMonth() + 1) + p(d.getDate()) + "-" + p(d.getHours()) + p(d.getMinutes()) + p(d.getSeconds());
}

// The user's home: the apps' folder minus its system part.
function OC11_home() {
  var r = OC11_paths ? OC11_paths.root : "";
  return r.replace(/\/Library\/Application Support$/, "").replace(/\/AppData\/Roaming$/i, "").replace(/\/\.config$/, "");
}

// Folders one by one (Folder.create makes the last one only on some systems).
function OC11_mkdirs(path) {
  var parts = path.split("/"), cur = "";
  for (var i = 0; i < parts.length; i++) {
    cur = i === 0 ? parts[0] : cur + "/" + parts[i];
    if (!cur || /^[A-Za-z]:$/.test(cur)) continue;
    var f = new Folder(cur);
    if (!f.exists) f.create();
  }
}

// Where images and PDFs go: SYSTÈME › Dossier des images. Relative: beside the EffectCraft
// project (else Documents); otherwise the path as it is (~ allowed).
function OC11_outputFolder() {
  var o = OC11_options(), path = String(o.folder || "./Overcraft").replace(/\\/g, "/"), out;
  if (o.relative) {
    var dir = OC11_home() + "/Documents";
    try { if (app.project.file) dir = String(app.project.file.parent.fsName).replace(/\\/g, "/"); } catch (e) {}
    out = dir + "/" + path.replace(/^\.\//, "");
  } else {
    out = path.charAt(0) === "~" ? OC11_home() + path.slice(1) : path;
  }
  out = out.replace(/\/+$/, "");
  OC11_mkdirs(out);
  return out;
}

// UTF-8 text → base64.
function OC11_b64enc(text) {
  var A = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  var u = "", out = "";
  for (var j = 0; j < text.length; j++) {   // UTF-8 bytes (the engine has no unescape)
    var c = text.charCodeAt(j);
    if (c >= 0xd800 && c < 0xdc00 && j + 1 < text.length) { c = 0x10000 + ((c - 0xd800) << 10) + (text.charCodeAt(++j) - 0xdc00); }
    if (c < 0x80) u += String.fromCharCode(c);
    else if (c < 0x800) u += String.fromCharCode(0xc0 | c >> 6, 0x80 | c & 63);
    else if (c < 0x10000) u += String.fromCharCode(0xe0 | c >> 12, 0x80 | c >> 6 & 63, 0x80 | c & 63);
    else u += String.fromCharCode(0xf0 | c >> 18, 0x80 | c >> 12 & 63, 0x80 | c >> 6 & 63, 0x80 | c & 63);
  }
  for (var i = 0; i < u.length; i += 3) {
    var a = u.charCodeAt(i), b = u.charCodeAt(i + 1), c = u.charCodeAt(i + 2);
    var n = (a << 16) | ((b || 0) << 8) | (c || 0);
    out += A.charAt(n >> 18 & 63) + A.charAt(n >> 12 & 63) + (i + 1 < u.length ? A.charAt(n >> 6 & 63) : "=") + (i + 2 < u.length ? A.charAt(n & 63) : "=");
  }
  return out;
}

function OC11_comp() {
  var c = app.project.activeItem;
  if (!(c instanceof CompItem)) throw new Error("No composition open in EffectCraft.");
  return c;
}
function OC11_compInfo() {
  var st = app.run("editor.state", {}) || {};
  if (st.active_comp === null || st.active_comp === undefined) throw new Error("No composition open in EffectCraft.");
  return app.run("comp.info", { comp: st.active_comp }) || {};
}

// VectorCraft: the selection (ids), its bounds, the artboard under it.
function OC11_vcSelection(required) {
  var info = OC11_vc("document.inspect", { depth: 0 }) || {};
  var ids = info.selection || [];
  if (required && !ids.length) throw new Error("Nothing is selected in VectorCraft.");
  return { info: info, ids: ids };
}
function OC11_vcBounds(ids) {
  if (!ids.length) return null;
  var nodes = (OC11_vc("document.inspect", { ids: ids, depth: 0 }) || {}).nodes || [], rs = [];
  for (var i = 0; i < nodes.length; i++) rs.push(OC11_rect(nodes[i].bounds));
  return OC11_union(rs);
}
function OC11_board(info, r) {
  var boards = info.artboards || [];
  if (r) {
    var cx = r.x + r.w / 2, cy = r.y + r.h / 2;
    for (var b = 0; b < boards.length; b++) {
      var br = OC11_rect(boards[b]);
      if (br && cx >= br.x && cx <= br.x + br.w && cy >= br.y && cy <= br.y + br.h) return { r: br, name: boards[b].name || "Artboard" };
    }
  }
  if (boards.length && OC11_rect(boards[0])) return { r: OC11_rect(boards[0]), name: boards[0].name || "Artboard" };
  return { r: { x: 0, y: 0, w: 1920, h: 1080 }, name: "Artboard" };
}
function OC11_centreIn(r, board) { return r ? { x: r.x + r.w / 2 - board.x, y: r.y + r.h / 2 - board.y } : null; }
// The board maps onto the comp; with center, the selection's centre goes to the comp's.
function OC11_compPos(p, group, cw, ch, center) {
  if (!center || !group) return [p.x, p.y];
  return [cw / 2 + p.x - group.x, ch / 2 + p.y - group.y];
}

// The new layer after a file.import (it lands above the selected layer, not always on top).
function OC11_importNewLayer(params) {
  var before = {}, c = OC11_compInfo(), ls = c.layers || [];
  for (var i = 0; i < ls.length; i++) before[String(ls[i].id)] = true;
  params.addToComp = true;
  app.run("file.import", params);
  ls = OC11_compInfo().layers || [];
  for (var k = 0; k < ls.length; k++) if (!before[String(ls[k].id)]) return ls[k].id;
  throw new Error("EffectCraft did not add the layer.");
}

// ------------------------------------------------------------------ actions (VectorCraft → EffectCraft)

// Transfer: each object (or the whole selection, combine) becomes a shape layer.
function OC11_doTransfer(separate, fromPlugin) {
  var pieces, how = "";
  if (OC11_vcOpen()) pieces = OC11_piecesFromPort(separate);
  else if (fromPlugin) { pieces = OC11_piecesFromCache(separate); how = " (plug-in data)"; }
  else throw new Error("VectorCraft is not connected: open it with its port (install.sh), or use Object ▸ Plug-ins ▸ Overcraft.");
  return OC11_paste(pieces, OC11_center()) + how;
}

// Layer split: every element its own layer, groups rebuilt as parented nulls.
function OC11_doSplit() {
  var sel = OC11_vcSelection(true), ids = sel.ids;
  var comp = OC11_comp(), cw = comp.width, ch = comp.height, center = OC11_center();
  var all = OC11_vcBounds(ids), board = OC11_board(sel.info, all).r, group = OC11_centreIn(all, board);
  var count = 0;
  var place = function (layer, r) {
    var c = OC11_centreIn(r, board);
    if (c) app.run("prop.set", { layer: layer, path: "transform/position", value: OC11_compPos(c, group, cw, ch, center) });
  };
  var nameOf = function (n) { var s = String(n.name || ""); return s.charAt(0) === "<" ? "" : s; };
  var build = function (n) {
    var kids = n.children || [];
    if (String(n.kind || "").toLowerCase() === "group" && kids.length) {
      var nr = app.run("layer.newNull", { name: nameOf(n) || "Group" }) || {};
      if (nr.layer === undefined || nr.layer === null) return null;
      place(nr.layer, OC11_rect(n.bounds));
      for (var i = kids.length - 1; i >= 0; i--) {     // inspect lists the top first: bottom first here
        var child = build(kids[i]);
        if (child !== null) app.run("layer.setParent", { layers: [child], parent: nr.layer, compensate: true });
      }
      return nr.layer;
    }
    var r = app.run("edit.pasteSvg", { svg: OC11_vcSVG([n.id]), name: nameOf(n) || ("Shape " + (count + 1)) }) || {};
    if (r.layer === undefined || r.layer === null) return null;
    app.run("layer.transform", { layers: [r.layer], op: "center" });
    place(r.layer, OC11_vcBounds([n.id]) || OC11_rect(n.bounds));
    count++;
    return r.layer;
  };
  var tree = (OC11_vc("document.inspect", { ids: ids, depth: 64 }) || {}).nodes || [];
  app.beginUndoGroup("Overcraft: split into layers");
  try {
    for (var t = 0; t < tree.length; t++) build(tree[t]);
  } finally {
    app.endUndoGroup();
    try { OC11_vc("select.set", { ids: ids }); } catch (e) {}
  }
  return OC11_created(count);
}
// "3 calques créés, groupes en nulls parents."
function OC11_created(count) {
  return (count + " layer" + OC11_plural(count, "s") + " created, groups as parent nulls.");
}

// A comp the size of the artboard, named after it, at the open comp's frame rate.
function OC11_doNewComp() {
  var sel = OC11_vcSelection(false);
  var b = OC11_board(sel.info, OC11_vcBounds(sel.ids));
  var w = Math.round(b.r.w), h = Math.round(b.r.h), p = { name: b.name, width: w, height: h };
  try { var c = OC11_compInfo(); if (c.frameRate) p.frameRate = c.frameRate; } catch (e) {}
  app.run("comp.new", p);
  return OC11_compMade(b.name, w, h);
}
function OC11_compMade(name, w, h) {
  return ("Comp “" + name + "” created (") + w + "×" + h + ").";
}
function OC11_docImported(title) {
  return ("Document “" + title + "” imported into the comp.");
}

// The document as PDF, imported into the open comp as a composition layer.
function OC11_doImportDoc() {
  OC11_comp();
  var pdf = OC11_outputFolder() + "/VectorCraft " + OC11_stamp() + ".pdf";
  OC11_vc("document.export", { path: pdf, format: "pdf" });
  var title = String((OC11_vc("document.inspect", { depth: 0 }) || {}).title || "VectorCraft");
  app.run("file.import", { paths: [pdf], importAs: "composition", addToComp: true });
  return OC11_docImported(title);
}

// A PNG at the export scale, imported at 1/scale.
function OC11_doRasterize() {
  var sel = OC11_vcSelection(true), ids = sel.ids, comp = OC11_comp(), center = OC11_center();
  var r = OC11_vcBounds(ids), c = OC11_centreIn(r, OC11_board(sel.info, r).r), scale = OC11_options().scale;
  var png = OC11_outputFolder() + "/Rasterized " + OC11_stamp() + ".png";
  try {
    OC11_vc("select.set", { ids: ids });
    OC11_vc("document.exportSelection", { path: png, format: "png", scale: scale });
  } finally {
    try { OC11_vc("select.set", { ids: ids }); } catch (e) {}
  }
  app.beginUndoGroup("Overcraft: rasterize");
  try {
    var layer = OC11_importNewLayer({ paths: [png] });
    var k = 100 / scale;
    app.run("prop.set", { layer: layer, path: "transform/scale", value: [k, k, 100] });
    if (c) app.run("prop.set", { layer: layer, path: "transform/position", value: OC11_compPos(c, c, comp.width, comp.height, center) });
  } finally {
    app.endUndoGroup();
  }
  return "Selection rasterized: " + png.split("/").pop() + ".";
}

// Ruler guides become comp guides.
function OC11_doGuides() {
  var comp = OC11_comp(), center = OC11_center();
  var list = OC11_vc("guide.list", {}) || [];
  if (!list.length) throw new Error("No guides in VectorCraft.");
  var sel = OC11_vcSelection(false), b = OC11_board(sel.info, OC11_vcBounds(sel.ids)).r;
  var dx = center ? (comp.width - b.w) / 2 : 0, dy = center ? (comp.height - b.h) / 2 : 0;
  app.beginUndoGroup("Overcraft: guides");
  try {
    for (var i = 0; i < list.length; i++) {
      var g = list[i], pos = +g.pos || 0;
      app.run("view.addGuide", g.vertical ? { orientation: "vertical", position: pos - b.x + dx }
                                          : { orientation: "horizontal", position: pos - b.y + dy });
    }
  } finally {
    app.endUndoGroup();
  }
  return OC11_guidesDone(list.length);
}
function OC11_guidesDone(n) {
  return (n + " guide" + OC11_plural(n, "s") + " transferred.");
}

// The document's colour swatches as squares on a guide layer to the right of the comp.
function OC11_doSwatches() {
  var comp = OC11_comp();
  var all = (OC11_vc("swatch.list", {}) || {}).swatches || [], colors = [];
  for (var i = 0; i < all.length; i++) {
    var s = all[i];
    if (s.kind === "color" && String(s.name || "").charAt(0) !== "[") colors.push({ name: String(s.name || ""), hex: OC11_hex(s.color) });
  }
  if (!colors.length) throw new Error("No colors to transfer in VectorCraft.");
  return OC11_swatchLayer(colors, "VectorCraft");
}

// colors [{name, hex}] as squares on a guide layer to the right of the active comp.
function OC11_swatchLayer(colors, appName) {
  var comp = OC11_comp();
  var size = 60, gap = 10, perColumn = 12;
  var cols = Math.ceil(colors.length / perColumn), rows = Math.min(colors.length, perColumn);
  var w = cols * (size + gap) - gap, h = rows * (size + gap) - gap, body = "";
  for (var k = 0; k < colors.length; k++) {
    body += '<rect id="' + OC11_xml(colors[k].name) + '" x="' + Math.floor(k / perColumn) * (size + gap) + '" y="' + (k % perColumn) * (size + gap) +
            '" width="' + size + '" height="' + size + '" fill="' + colors[k].hex + '"/>\n';
  }
  var svg = '<svg xmlns="http://www.w3.org/2000/svg" width="' + w + '" height="' + h + '" viewBox="0 0 ' + w + " " + h + '">\n' + body + "</svg>";
  app.beginUndoGroup("Overcraft: swatches");
  try {
    var r = app.run("edit.pasteSvg", { svg: svg, name: "Swatches " + appName }) || {};
    if (r.layer === undefined || r.layer === null) throw new Error("EffectCraft did not create the swatch layer.");
    app.run("layer.transform", { layers: [r.layer], op: "center" });
    app.run("prop.set", { layer: r.layer, path: "transform/position", value: [comp.width + 40 + w / 2, 40 + h / 2] });
    app.run("layer.setSwitch", { layers: [r.layer], "switch": "guide", value: true });
  } finally {
    app.endUndoGroup();
  }
  return (colors.length + " color" + OC11_plural(colors.length, "s") + " on a guide layer, right of the comp.");
}

// Update properties: the selected EffectCraft properties take the first selected VectorCraft
// object's path, size, fill or stroke colour, or stroke width.
function OC11_rgba(hex) {
  var h = String(hex).replace("#", "");
  if (h.length < 6) return null;
  return [parseInt(h.substr(0, 2), 16) / 255, parseInt(h.substr(2, 2), 16) / 255, parseInt(h.substr(4, 2), 16) / 255,
          h.length >= 8 ? parseInt(h.substr(6, 2), 16) / 255 : 1];
}
function OC11_appearance(node, kind) {
  var items = (node.appearance && node.appearance.items) || [];
  for (var i = items.length - 1; i >= 0; i--) if (items[i].kind === kind) return items[i];
  return null;
}
function OC11_pathValue(node) {
  var subs = (node.kind && node.kind.path && node.kind.path.subpaths) || [];
  if (!subs.length) return null;
  var an = subs[0].anchors || [], pts = [];
  for (var i = 0; i < an.length; i++) if (an[i].p) pts.push(an[i].p);
  if (!pts.length) return null;
  var minX = pts[0][0], maxX = minX, minY = pts[0][1], maxY = minY;
  for (var k = 0; k < pts.length; k++) {
    minX = Math.min(minX, pts[k][0]); maxX = Math.max(maxX, pts[k][0]); minY = Math.min(minY, pts[k][1]); maxY = Math.max(maxY, pts[k][1]);
  }
  var cx = (minX + maxX) / 2, cy = (minY + maxY) / 2, v = [], ins = [], outs = [];
  for (var j = 0; j < an.length; j++) {
    var p = an[j].p;
    if (!p) continue;
    var a = an[j]["in"] || p, o = an[j].out || p;
    v.push([p[0] - cx, p[1] - cy]); ins.push([a[0] - p[0], a[1] - p[1]]); outs.push([o[0] - p[0], o[1] - p[1]]);
  }
  return { closed: subs[0].closed === true, vertices: v, in_tangents: ins, out_tangents: outs };
}
function OC11_findProp(layer, uid) {
  var tree = (app.run("layer.tree", { layer: layer }) || {}).properties;
  var want = String(uid);
  var walk = function (n) {
    if (!n || typeof n !== "object") return null;
    if (n instanceof Array) { for (var i = 0; i < n.length; i++) { var f = walk(n[i]); if (f) return f; } return null; }
    if (n.uid !== undefined && n.uid !== null && String(n.uid) === want && n.type) return n;
    return walk(n.children || []);
  };
  return walk(tree);
}
function OC11_doUpdate() {
  var st = app.run("editor.state", {}) || {};
  var selected = st.selected_props || [];
  if (!selected.length) throw new Error("Select a property in EffectCraft (path, size, color or stroke width).");
  var sel = OC11_vcSelection(false);
  if (!sel.ids.length) throw new Error("Select a shape in VectorCraft.");
  var id = sel.ids[0], node = OC11_vc("document.node", { id: id }) || {};
  var color = function (kind) {
    var it = OC11_appearance(node, kind);
    return it && it.paint && it.paint.type === "solid" ? OC11_rgba(OC11_hex(it.paint.color)) : null;
  };
  var strokeItem = OC11_appearance(node, "stroke");
  var b = OC11_vcBounds([id]);
  return OC11_applyUpdate(selected, { path: OC11_pathValue(node), fill: color("fill"), stroke: color("stroke"),
            width: strokeItem && OC11_num(strokeItem.width) !== null ? +strokeItem.width : null, size: b ? [b.w, b.h] : null });
}

// u: {path, fill, stroke, width, size} from the design app; selected: EffectCraft's selected
// properties ([layer, uid] pairs).
function OC11_applyUpdate(selected, u) {
  var updated = 0;
  app.beginUndoGroup("Overcraft: update properties");
  try {
    for (var i = 0; i < selected.length; i++) {
      var pair = selected[i];
      if (!(pair instanceof Array) || pair.length !== 2) continue;
      var prop = OC11_findProp(pair[0], pair[1]);
      if (!prop) continue;
      var path = String(prop.path || ""), value = null;
      if (prop.type === "path") value = u.path;
      else if (prop.type === "color") value = path.indexOf("stroke") >= 0 ? u.stroke : u.fill;
      else if (prop.type === "vec2") value = /\/size$/.test(path) ? u.size : null;
      else if (/\/width$/.test(path)) value = u.width;
      if (value === null || value === undefined) continue;
      app.run("prop.set", { layer: pair[0], prop: pair[1], value: value });
      updated++;
    }
  } finally {
    app.endUndoGroup();
  }
  if (!updated) throw new Error("No matching property (path, size, color, stroke width).");
  return (updated + " propert" + (updated > 1 ? "ies" : "y") + " updated.");
}

// ------------------------------------------------------------------ EffectCraft → VectorCraft

// The selected shape layers as painted shapes in comp coordinates (paths, rectangles, ellipses,
// fills, strokes, group and layer transforms, at the current time).
function OC11_walkSelection() {
  var comp = OC11_comp();
  var sel = comp.selectedLayers, t = comp.time, shapes = [], skipped = 0;
  if (!sel.length) throw new Error("Select shape layers in EffectCraft.");
  function v(p) { return p.valueAtTime(t, false); }
  function mat(a, s, r, p) {   // translate(p) rotate(r) scale(s) translate(-a), as [a b c d e f]
    var rad = r * Math.PI / 180, cs = Math.cos(rad), sn = Math.sin(rad), sx = s[0] / 100, sy = s[1] / 100;
    var A = cs * sx, B = sn * sx, C = -sn * sy, D = cs * sy;
    return [A, B, C, D, p[0] - (A * a[0] + C * a[1]), p[1] - (B * a[0] + D * a[1])];
  }
  function mul(m, n) {
    return [m[0] * n[0] + m[2] * n[1], m[1] * n[0] + m[3] * n[1], m[0] * n[2] + m[2] * n[3], m[1] * n[2] + m[3] * n[3],
            m[0] * n[4] + m[2] * n[5] + m[4], m[1] * n[4] + m[3] * n[5] + m[5]];
  }
  function ap(m, x, y) { return [m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]]; }
  function layerMat(L) {
    var T = L.property("ADBE Transform Group"), m = mat(v(T.property("ADBE Anchor Point")), v(T.property("ADBE Scale")), v(T.property("ADBE Rotate Z")), v(T.property("ADBE Position")));
    return L.parent ? mul(layerMat(L.parent), m) : m;
  }
  function hex(c) { var s = "#"; for (var i = 0; i < 3; i++) { var h = Math.round(Math.max(0, Math.min(1, c[i])) * 255).toString(16); s += h.length < 2 ? "0" + h : h; } return s; }
  function f(n) { return Math.round(n * 1000) / 1000; }
  function contour(shape, m) {
    var V = shape.vertices, I = shape.inTangents, O = shape.outTangents, n = V.length, d = "";
    if (!n) return "";
    var p0 = ap(m, V[0][0], V[0][1]); d += "M" + f(p0[0]) + " " + f(p0[1]);
    var last = shape.closed ? n : n - 1;
    for (var i = 0; i < last; i++) {
      var j = (i + 1) % n;
      var c1 = ap(m, V[i][0] + O[i][0], V[i][1] + O[i][1]), c2 = ap(m, V[j][0] + I[j][0], V[j][1] + I[j][1]), e = ap(m, V[j][0], V[j][1]);
      d += "C" + f(c1[0]) + " " + f(c1[1]) + " " + f(c2[0]) + " " + f(c2[1]) + " " + f(e[0]) + " " + f(e[1]);
    }
    return shape.closed ? d + "Z" : d;
  }
  function rectPath(size, pos, round, m) {
    var w = size[0] / 2, h = size[1] / 2, x = pos[0], y = pos[1], k = 0.5523;
    if (round > 0) {
      var r = Math.min(round, w, h), c = r * (1 - k);
      return contour({ closed: true,
        vertices: [[x - w + r, y - h], [x + w - r, y - h], [x + w, y - h + r], [x + w, y + h - r], [x + w - r, y + h], [x - w + r, y + h], [x - w, y + h - r], [x - w, y - h + r]],
        inTangents: [[0, 0], [0, 0], [0, -r + c], [0, 0], [r - c, 0], [0, 0], [0, r - c], [0, 0]],
        outTangents: [[0, 0], [r - c, 0], [0, 0], [0, r - c], [0, 0], [-r + c, 0], [0, 0], [0, -r + c]] }, m);
    }
    return contour({ closed: true, vertices: [[x - w, y - h], [x + w, y - h], [x + w, y + h], [x - w, y + h]],
      inTangents: [[0, 0], [0, 0], [0, 0], [0, 0]], outTangents: [[0, 0], [0, 0], [0, 0], [0, 0]] }, m);
  }
  function ellipsePath(size, pos, m) {
    var w = size[0] / 2, h = size[1] / 2, x = pos[0], y = pos[1], k = 0.5523;
    return contour({ closed: true, vertices: [[x, y - h], [x + w, y], [x, y + h], [x - w, y]],
      inTangents: [[-w * k, 0], [0, -h * k], [w * k, 0], [0, h * k]],
      outTangents: [[w * k, 0], [0, h * k], [-w * k, 0], [0, -h * k]] }, m);
  }
  function walk(group, m, opacity) {
    var d = "", fill = null, stroke = null;
    for (var i = 1; i <= group.numProperties; i++) {
      var p = group.property(i);
      if (!p.enabled) continue;
      var mn = p.matchName;
      if (mn === "ADBE Vector Group") {
        var T = p.property("ADBE Vector Transform Group");
        var gm = mul(m, mat(v(T.property("ADBE Vector Anchor")), v(T.property("ADBE Vector Scale")), v(T.property("ADBE Vector Rotation")), v(T.property("ADBE Vector Position"))));
        walk(p.property("ADBE Vectors Group"), gm, opacity * v(T.property("ADBE Vector Group Opacity")) / 100);
      } else if (mn === "ADBE Vector Shape - Group") {
        d += contour(v(p.property("ADBE Vector Shape")), m);
      } else if (mn === "ADBE Vector Shape - Rect") {
        d += rectPath(v(p.property("ADBE Vector Rect Size")), v(p.property("ADBE Vector Rect Position")), v(p.property("ADBE Vector Rect Roundness")), m);
      } else if (mn === "ADBE Vector Shape - Ellipse") {
        d += ellipsePath(v(p.property("ADBE Vector Ellipse Size")), v(p.property("ADBE Vector Ellipse Position")), m);
      } else if (mn === "ADBE Vector Graphic - Fill" && !fill) {
        fill = { color: hex(v(p.property("ADBE Vector Fill Color"))), opacity: v(p.property("ADBE Vector Fill Opacity")) / 100 };
      } else if (mn === "ADBE Vector Graphic - Stroke" && !stroke) {
        var sc = Math.sqrt(Math.abs(m[0] * m[3] - m[1] * m[2]));
        stroke = { color: hex(v(p.property("ADBE Vector Stroke Color"))), opacity: v(p.property("ADBE Vector Stroke Opacity")) / 100,
                   width: v(p.property("ADBE Vector Stroke Width")) * sc };
      }
    }
    if (d && (fill || stroke)) shapes.push({ d: d, fill: fill, stroke: stroke, opacity: opacity });
  }
  for (var i = 0; i < sel.length; i++) {
    var L = sel[i], contents = L.property("ADBE Root Vectors Group");
    if (!contents) { skipped++; continue; }
    var before = shapes.length;
    walk(contents, layerMat(L), v(L.property("ADBE Transform Group").property("ADBE Opacity")) / 100);
    var mine = shapes.splice(before, shapes.length - before).reverse();   // earlier contents draw on top
    for (var k = 0; k < mine.length; k++) mine[k].layer = L.name;
    shapes = shapes.concat(mine);
    if (shapes.length === before) skipped++;
  }
  return { comp: [comp.width, comp.height], name: comp.name, shapes: shapes, skipped: skipped };
}

// An invisible frame the comp's size (to keep the shapes' place), then one path per painted
// shape, bottom first.
function OC11_compSVG(o) {
  var w = OC11_fmt(o.comp[0]), h = OC11_fmt(o.comp[1]), s = "";
  s += '<svg xmlns="http://www.w3.org/2000/svg" width="' + w + '" height="' + h + '" viewBox="0 0 ' + w + " " + h + '">';
  s += '<rect x="0" y="0" width="' + w + '" height="' + h + '" fill="#000000" fill-opacity="0"/>';
  for (var i = o.shapes.length - 1; i >= 0; i--) {   // the walker lists the top layer first
    var sh = o.shapes[i], a = 'd="' + sh.d + '"';
    if (sh.fill) a += ' fill="' + (sh.fill.color || "#000000") + '" fill-opacity="' + OC11_fmt(OC11_num(sh.fill.opacity) === null ? 1 : sh.fill.opacity) + '"';
    else a += ' fill="none"';
    if (sh.stroke) a += ' stroke="' + (sh.stroke.color || "#000000") + '" stroke-opacity="' + OC11_fmt(OC11_num(sh.stroke.opacity) === null ? 1 : sh.stroke.opacity) +
                        '" stroke-width="' + OC11_fmt(OC11_num(sh.stroke.width) === null ? 1 : sh.stroke.width) + '"';
    if (OC11_num(sh.opacity) !== null && sh.opacity < 1) a += ' opacity="' + OC11_fmt(sh.opacity) + '"';
    s += "<path " + a + "><title>" + OC11_xml(sh.layer || "") + "</title></path>";
  }
  return s + "</svg>";
}

function OC11_findNode(id, nodes) {
  for (var i = 0; i < (nodes || []).length; i++) {
    if (String(nodes[i].id) === String(id)) return nodes[i];
    var hit = OC11_findNode(id, nodes[i].children);
    if (hit) return hit;
  }
  return null;
}

function OC11_hasDocument() {
  try { OC11_vc("document.inspect", { depth: 0 }); return true; } catch (e) { return false; }
}

// A VectorCraft document the comp's size, in pixels, named after it.
function OC11_doNewDoc() {
  var comp = OC11_comp();
  OC11_vc("file.new", { name: comp.name, width: comp.width, height: comp.height, units: "Pixels" });
  return ("VectorCraft document “" + comp.name + "” created (") + comp.width + "×" + comp.height + " px).";
}

// The selected shape layers become editable paths in VectorCraft, grouped under the comp's name.
function OC11_doPushVC() {
  if (!OC11_vcOpen()) throw new Error("VectorCraft is not connected (port " + OC11_PORT_VC + ").");
  var o = OC11_walkSelection(), center = OC11_center();
  if (!o.shapes.length) throw new Error("No shapes to send: select shape layers.");
  var size = o.comp, name = o.name || "EffectCraft";
  if (!OC11_hasDocument()) OC11_vc("file.new", { name: name, width: size[0], height: size[1], units: "Pixels" });
  var placed = OC11_vc("file.place", { name: name + ".svg", dataBase64: OC11_b64enc(OC11_compSVG(o)), link: false }) || {};
  var ids = placed.ids || [];
  if (!ids.length) throw new Error("VectorCraft did not place the shapes.");
  var gid = ids[0], ins = OC11_vc("document.inspect", {}) || {};
  var boards = ins.artboards || [], ab = { x: 0, y: 0, w: size[0], h: size[1] };
  if (boards.length) {
    var bi = +ins.activeArtboard || 0;
    if (bi < 0 || bi >= boards.length) bi = 0;
    ab = OC11_rect(boards[bi]) || ab;
  }
  var group = OC11_findNode(gid, ins.layers), gb = group && OC11_rect(group.bounds);
  if (!gb) throw new Error("Shapes placed, but not found in the document.");
  // The frame (the comp) centred on the artboard: the shapes keep their place in the comp.
  OC11_vc("object.move", { ids: [gid], dx: ab.x + (ab.w - size[0]) / 2 - gb.x, dy: ab.y + (ab.h - size[1]) / 2 - gb.y });
  var kids = group.children || [];
  if (kids.length) OC11_vc("edit.clear", { ids: [kids[kids.length - 1].id] });
  if (center) {   // the shapes' centre on the artboard's centre
    var g2 = OC11_findNode(gid, (OC11_vc("document.inspect", {}) || {}).layers), b2 = g2 && OC11_rect(g2.bounds);
    if (b2) OC11_vc("object.move", { ids: [gid], dx: ab.x + ab.w / 2 - (b2.x + b2.w / 2), dy: ab.y + ab.h / 2 - (b2.y + b2.h / 2) });
  }
  OC11_vc("object.setProps", { ids: [gid], name: name });
  OC11_vc("select.set", { ids: [gid] });
  var n = o.shapes.length, k = o.skipped;
  var msg = (n + " shape" + OC11_plural(n, "s") + " sent to VectorCraft");
  if (k > 0) return msg + (" (" + k + " layer" + OC11_plural(k, "s") + " without shapes skipped).");
  return msg + ".";
}

// ------------------------------------------------------------------ dispatch

var OC11_ACTIONS = {
  push: function (p) { return OC11_doTransfer(true, p); },        // each object its own layer
  combine: function (p) { return OC11_doTransfer(false, p); },    // the whole selection, one layer
  split: OC11_doSplit,
  newcomp: OC11_doNewComp,
  importdoc: OC11_doImportDoc,
  rasterize: OC11_doRasterize,
  guides: OC11_doGuides,
  swatches: OC11_doSwatches,
  update: OC11_doUpdate,
  pushvc: OC11_doPushVC,
  newdoc: OC11_doNewDoc
};
// Actions that need VectorCraft's port (all but push and combine from the plug-in).
var OC11_NEEDS_PORT = { split: 1, newcomp: 1, importdoc: 1, rasterize: 1, guides: 1, swatches: 1, update: 1, pushvc: 1, newdoc: 1 };

function OC11_noPaths() {
  return "App folders not found: run install.sh (or install.ps1) again.";
}

// fromPlugin: the VectorCraft plug-in started it (its cache holds the selection).
function OC11_perform(action, fromPlugin) {
  if (OC11_busy) return;
  var fn = OC11_ACTIONS[action];
  if (!fn) { OC11_status("Unknown action: " + action, false); return; }
  OC11_busy = true;
  OC11_status("…", null);
  try {
    if (!OC11_paths) throw new Error(OC11_noPaths());
    if (OC11_NEEDS_PORT[action] && !OC11_vcOpen()) throw new Error("VectorCraft is not connected: open it with its control port (install.sh / install.ps1).");
    OC11_status(fn(!!fromPlugin), true);
  } catch (e) {
    OC11_status(String(e.message || e), false);
  } finally {
    OC11_busy = false;
  }
}

// A plug-in's settings.json: the action it asks for when it changed (null otherwise). The
// first read only records it, unless the file doesn't exist yet (then its first run counts).
function OC11_watch(path, last, keep) {
  var text = OC11_read(path);
  if (text === null) { if (last === null) keep(""); return null; }
  if (text === last) return null;
  keep(text);
  if (last === null) return null;
  var s = OC11_parse(text) || {};
  return OC11_b64(s.last || "").split(":");   // "<n>:<action>[:<center 0|1>]"
}

// Every 300 ms (task context): did a VectorCraft plug-in run? Every 3 s: connection state.
function OC11_tick() {
  if (OC11_busy) return;
  if (OC11_now() - OC11_lastCheck > 3000) {
    OC11_lastCheck = OC11_now();
    OC11_link();
  }
  if (!OC11_paths) return;
  try { OC11_blenderTick(); } catch (e) { OC11_status(String(e.message || e), false); }
  if (typeof OC11_appsTick === "function") { try { OC11_appsTick(); } catch (e) { OC11_status(String(e.message || e), false); } }
  if (OC11_busy) return;
  var filter, panel;
  try {
    filter = OC11_watch(OC11_paths.settings, OC11_lastSettings, function (t) { OC11_lastSettings = t; });
    panel = OC11_watch(OC11_paths.panelSettings, OC11_lastPanelSettings, function (t) { OC11_lastPanelSettings = t; });
  } catch (e) { OC11_status(String(e.message || e), false); return; }
  if (filter) {   // Object › Plug-ins › Overcraft
    var cmd = filter[1] || "push";
    OC11_cacheFile = OC11_paths.cache;
    if (cmd === "push") OC11_perform("push", true);
    else if (cmd === "separate") OC11_perform(OC11_vcOpen() ? "split" : "push", true);
    else if (cmd === "panel") OC11_status(OC11_openVcPanel() ? "VectorCraft's Overcraft panel is open." : "VectorCraft is not connected.", null);
  }
  if (panel && panel[1]) {   // a button of VectorCraft's Overcraft panel
    if (panel[2] === "0" || panel[2] === "1") {
      var o = OC11_parse(String(OC11_get("options", ""))) || {};
      if (o.center !== (panel[2] === "1")) {
        o.center = panel[2] === "1";
        o.t = OC11_now() / 1000;   // the EffectCraft panel shows newer options
        OC11_set("options", JSON.stringify(o));
      }
    }
    if (panel[1].indexOf("blender.") === 0) return;   // the Blender add-on runs these
    OC11_cacheFile = OC11_paths.panelCache;
    OC11_perform(panel[1], true);
  }
  OC11_cacheFile = null;
}

OC11_paths = OC11_findPaths();
