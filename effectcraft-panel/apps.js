// ------------------------------------------------------------------ FigCraft, DesignCraft, PhotoCraft
// Without the Overcraft app, this panel watches the other apps itself, on their control ports:
//   FigCraft     Plug-ins › Overcraft: a press writes "▶ <label> · #<n> <action>" in the panel's
//                État field; the watcher reads it (plugin.ui) and answers there (plugin.event).
//   DesignCraft  Library panel › Overcraft: Place puts an object labelled "overcraft:<action>";
//                the watcher removes it, gives the selection back and runs the action.
//   PhotoCraft   Actions panel (Button Mode) › Overcraft: each action adds a swatch named
//                "overcraft:<action>"; the watcher deletes it and runs the action.
// The first time an app is seen, the watcher installs its part (plug-in, library, action set)
// from <Overcraft>/<App>/, where the installer copied it.

var OC11_PORT_FC = 7981, OC11_PORT_DC = 7983, OC11_PORT_PC = 7985;
var OC11_apps = { FigCraft: { up: false, checked: 0, polled: 0, ready: false, last: null },
                  DesignCraft: { up: false, checked: 0, polled: 0, ready: false, count: -1, sel: [] },
                  PhotoCraft: { up: false, checked: 0, polled: 0, ready: false } };

// <root>/<App> (lower case on Linux, as the VectorCraft folder shows).
function OC11_appDir(name) {
  var lower = /\/vectorcraft$/.test(OC11_paths.vc);
  return OC11_paths.root.replace(/\/$/, "") + "/" + (lower ? name.toLowerCase() : name);
}
function OC11_ocDir(name) { return OC11_paths.overcraft + "/" + name; }

// ---------------------------------------------------------------- control channel per app
// auth: null (DesignCraft), {hmac: tokenFile} (PhotoCraft), {token: tokenFile} (FigCraft: the
// token goes with the first request).
function OC11_appRequest(s, who, method, params, token) {
  var msg = { id: 1, method: method, params: params || {} };
  if (token) msg.token = token;
  s.writeln(JSON.stringify(msg));
  var r = OC11_parse(s.readln());
  if (!r) throw new Error(who + ": unreadable answer");
  if (r.ok !== true) throw new Error(who + ": " + (r.error || "unknown error"));
  return r.result;
}

function OC11_appCall(who, port, auth, method, params, timeout) {
  var s;
  try { s = new Socket(); } catch (e) { throw new Error(OC11_isGate(e) ? OC11_GATE() : String(e.message || e)); }
  s.timeout = timeout || 30;
  if (!s.open("127.0.0.1:" + port, "UTF-8")) return { closed: true };
  try {
    var token = null;
    if (auth && auth.hmac) {
      var key = String(OC11_read(auth.hmac) || "").replace(/\s+/g, "").toLowerCase();
      if (!/^[0-9a-f]{64}$/.test(key)) throw new Error(who + ": control token missing (run install.sh or install.ps1 again).");
      var client = OC11_nonce();
      var r = OC11_appRequest(s, who, "auth.challenge", { clientNonce: client }) || {};
      var server = String(r.serverNonce || ""), proof = String(r.serverProof || "").toLowerCase();
      var label = function (x) { return "photocraft-control-v1 " + x + "\n" + client + "\n" + server; };
      if (!server || OC11_hmac(key, label("server")) !== proof) throw new Error(who + " did not prove it holds the token (nothing was sent).");
      OC11_appRequest(s, who, "auth", { proof: OC11_hmac(key, label("client")) });
    } else if (auth && auth.token) {
      token = String(OC11_read(auth.token) || "").replace(/\s+/g, "");
      if (!token) throw new Error(who + ": token not found (" + auth.token + ").");
    }
    return { result: OC11_appRequest(s, who, method, params, token) };
  } finally {
    s.close();
  }
}

function OC11_notOpen() { return " is not open with its control port ("; }
function OC11_fcAuth() { return { token: OC11_appDir("FigCraft") + "/control/" + OC11_PORT_FC + ".token" }; }
function OC11_pcAuth() { return { hmac: OC11_ocDir("PhotoCraft") + "/control.token" }; }

function OC11_fcMethod(method, params, timeout) {
  var r = OC11_appCall("FigCraft", OC11_PORT_FC, OC11_fcAuth(), method, params, timeout);
  if (r.closed) throw new Error("FigCraft" + OC11_notOpen() + OC11_PORT_FC + ").");
  return r.result;
}
function OC11_fc(cmd, p, timeout) { return OC11_fcMethod("engine.execute", { command: cmd, params: p || {} }, timeout); }
function OC11_dc(cmd, p, timeout) {
  var r = OC11_appCall("DesignCraft", OC11_PORT_DC, null, "engine.execute", { command: cmd, params: p || {} }, timeout);
  if (r.closed) throw new Error("DesignCraft" + OC11_notOpen() + OC11_PORT_DC + ").");
  return r.result;
}
function OC11_pcMethod(method, params, timeout) {
  var r = OC11_appCall("PhotoCraft", OC11_PORT_PC, OC11_pcAuth(), method, params, timeout);
  if (r.closed) throw new Error("PhotoCraft" + OC11_notOpen() + OC11_PORT_PC + ").");
  return r.result;
}
function OC11_pc(cmd, p, timeout) { return OC11_pcMethod("engine.execute", { command: cmd, params: p || {} }, timeout); }

function OC11_appOpen(name) {
  var port = { FigCraft: OC11_PORT_FC, DesignCraft: OC11_PORT_DC, PhotoCraft: OC11_PORT_PC }[name];
  var s;
  try { s = new Socket(); s.timeout = 1; var ok = s.open("127.0.0.1:" + port, "UTF-8"); if (ok) s.close(); return !!ok; }
  catch (e) { return false; }
}

// ---------------------------------------------------------------- base64, inflate, zip
// DesignCraft has no SVG export: its snippet (snippet.export, a zip in base64) holds every
// selected item's path. A small inflate (RFC 1951) reads its document.json.

function OC11_b64bytes(b64) {
  var A = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/", map = {}, out = [], buf = 0, bits = 0;
  for (var i = 0; i < 64; i++) map[A.charAt(i)] = i;
  for (var j = 0; j < b64.length; j++) {
    var v = map[b64.charAt(j)];
    if (v === undefined) continue;
    buf = (buf << 6) | v; bits += 6;
    if (bits >= 8) { bits -= 8; out.push((buf >> bits) & 255); }
  }
  return out;
}

function OC11_utf8(bytes) {
  var s = "", i = 0;
  while (i < bytes.length) {
    var c = bytes[i++];
    if (c < 0x80) s += String.fromCharCode(c);
    else if (c < 0xe0) s += String.fromCharCode(((c & 31) << 6) | (bytes[i++] & 63));
    else if (c < 0xf0) s += String.fromCharCode(((c & 15) << 12) | ((bytes[i++] & 63) << 6) | (bytes[i++] & 63));
    else {
      var cp = ((c & 7) << 18) | ((bytes[i++] & 63) << 12) | ((bytes[i++] & 63) << 6) | (bytes[i++] & 63);
      cp -= 0x10000; s += String.fromCharCode(0xd800 + (cp >> 10), 0xdc00 + (cp & 1023));
    }
  }
  return s;
}

function OC11_inflate(src, start, end) {
  var out = [], pos = start, bitBuf = 0, bitCnt = 0;
  function bit(n) {
    while (bitCnt < n) { if (pos >= end) throw new Error("truncated zip"); bitBuf |= src[pos++] << bitCnt; bitCnt += 8; }
    var v = bitBuf & ((1 << n) - 1); bitBuf >>>= n; bitCnt -= n; return v;
  }
  function table(lengths) {   // canonical Huffman: counts and symbols
    var counts = [], offs = [], syms = [], i;
    for (i = 0; i <= 15; i++) counts[i] = 0;
    for (i = 0; i < lengths.length; i++) counts[lengths[i]]++;
    counts[0] = 0; offs[1] = 0;
    for (i = 1; i < 15; i++) offs[i + 1] = offs[i] + counts[i];
    for (i = 0; i < lengths.length; i++) if (lengths[i]) syms[offs[lengths[i]]++] = i;
    return { counts: counts, syms: syms };
  }
  function decode(t) {
    var code = 0, first = 0, index = 0;
    for (var len = 1; len <= 15; len++) {
      code |= bit(1);
      var count = t.counts[len];
      if (code - count < first) return t.syms[index + (code - first)];
      index += count; first += count; first <<= 1; code <<= 1;
    }
    throw new Error("unreadable zip");
  }
  var LB = [3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258];
  var LE = [0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4,5,5,5,5,0];
  var DB = [1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577];
  var DE = [0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13];
  var fixedL = null, fixedD = null, last = 0;
  while (!last) {
    last = bit(1);
    var type = bit(2), i, L, D;
    if (type === 0) {
      bitBuf = 0; bitCnt = 0;
      var n = src[pos] | (src[pos + 1] << 8); pos += 4;
      for (i = 0; i < n; i++) out.push(src[pos++]);
      continue;
    }
    if (type === 1) {
      if (!fixedL) {
        var ll = [];
        for (i = 0; i < 144; i++) ll.push(8); for (; i < 256; i++) ll.push(9); for (; i < 280; i++) ll.push(7); for (; i < 288; i++) ll.push(8);
        var dl = []; for (i = 0; i < 30; i++) dl.push(5);
        fixedL = table(ll); fixedD = table(dl);
      }
      L = fixedL; D = fixedD;
    } else if (type === 2) {
      var hlit = bit(5) + 257, hdist = bit(5) + 1, hclen = bit(4) + 4;
      var ORDER = [16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15], cl = [];
      for (i = 0; i < 19; i++) cl[i] = 0;
      for (i = 0; i < hclen; i++) cl[ORDER[i]] = bit(3);
      var ct = table(cl), lens = [];
      while (lens.length < hlit + hdist) {
        var sym = decode(ct);
        if (sym < 16) lens.push(sym);
        else if (sym === 16) { var prev = lens[lens.length - 1], r16 = 3 + bit(2); while (r16--) lens.push(prev); }
        else if (sym === 17) { var r17 = 3 + bit(3); while (r17--) lens.push(0); }
        else { var r18 = 11 + bit(7); while (r18--) lens.push(0); }
      }
      L = table(lens.slice(0, hlit)); D = table(lens.slice(hlit));
    } else throw new Error("unreadable zip");
    for (;;) {
      var s = decode(L);
      if (s < 256) { out.push(s); continue; }
      if (s === 256) break;
      s -= 257;
      var length = LB[s] + bit(LE[s]);
      var ds = decode(D), dist = DB[ds] + bit(DE[ds]), from = out.length - dist;
      for (i = 0; i < length; i++) out.push(out[from + i]);
    }
  }
  return out;
}

// One file of a zip (bytes), found through the central directory.
function OC11_unzip(bytes, name) {
  var u16 = function (o) { return bytes[o] | (bytes[o + 1] << 8); };
  var u32 = function (o) { return (bytes[o] | (bytes[o + 1] << 8) | (bytes[o + 2] << 16)) + bytes[o + 3] * 16777216; };
  var eocd = -1;
  for (var i = bytes.length - 22; i >= 0 && i >= bytes.length - 65600; i--) {
    if (bytes[i] === 0x50 && bytes[i + 1] === 0x4b && bytes[i + 2] === 5 && bytes[i + 3] === 6) { eocd = i; break; }
  }
  if (eocd < 0) throw new Error("unreadable zip");
  var n = u16(eocd + 10), p = u32(eocd + 16);
  for (var k = 0; k < n; k++) {
    var method = u16(p + 10), csize = u32(p + 20), nlen = u16(p + 28), xlen = u16(p + 30), clen = u16(p + 32), local = u32(p + 42);
    var fname = "";
    for (var c = 0; c < nlen; c++) fname += String.fromCharCode(bytes[p + 46 + c]);
    if (fname === name) {
      var data = local + 30 + u16(local + 26) + u16(local + 28);
      return method === 0 ? bytes.slice(data, data + csize) : OC11_inflate(bytes, data, data + csize);
    }
    p += 46 + nlen + xlen + clen;
  }
  throw new Error(name + " missing from the zip");
}

// ---------------------------------------------------------------- sources: what each design app answers
// src: {app, word (what a board is called), selection(), setSelection(ids), bounds(ids),
//       boards() [{r, name}], svg(ids), name(id), tree(ids) [{id, name, group, bounds, children}],
//       guides() [{vertical, pos}], swatches() [{name, hex}], raster(ids, path, scale),
//       exportPDF(path) → title, update(id) → {path, fill, stroke, width, size}}

function OC11_rgbHex(c) {
  if (typeof c === "string") return c;
  if (!c || OC11_num(c.r) === null) return null;
  return OC11_hex({ model: "rgb", r: +c.r, g: +c.g, b: +c.b });
}

// Turns {x, y, width, height} or [x, y, w, h] (FigCraft) into a rect.
function OC11_xywh(v) {
  if (!v) return null;
  if (v instanceof Array) return v.length === 4 ? { x: +v[0], y: +v[1], w: +v[2], h: +v[3] } : null;
  return OC11_rect(v);
}

var OC11_FigCraft = {
  app: "FigCraft", word: "le cadre",
  node: function (id, fields) { var p = { id: id }; if (fields) p.fields = fields; try { return OC11_fc("node.get", p) || {}; } catch (e) { return {}; } },
  selection: function () {
    var ui = OC11_fcMethod("ui.inspect", {}) || {};
    return (ui.status && ui.status.selection) || [];
  },
  setSelection: function (ids) { try { OC11_fc("select.set", { ids: ids }); } catch (e) {} },
  bounds: function (ids) {
    var rs = [];
    for (var i = 0; i < ids.length; i++) rs.push(OC11_xywh(this.node(ids[i]).absoluteBounds));
    return OC11_union(rs);
  },
  boards: function () {
    var found = (OC11_fc("node.find", { type: "FRAME", limit: 500 }) || {}).ids || [], out = [];
    for (var i = 0; i < found.length; i++) {
      var n = this.node(found[i]), r = OC11_xywh(n.absoluteBounds);
      if (r) out.push({ r: r, name: n.name || "Frame" });
    }
    out.sort(function (a, b) { return b.r.w * b.r.h - a.r.w * a.r.h; });   // outer frames first
    return out;
  },
  svg: function (ids) {
    var tmp = OC11_paths.tmp + "/fc-" + OC11_now() + "-" + Math.floor(Math.random() * 1e6) + ".svg";
    OC11_mkdirs(OC11_paths.tmp);
    OC11_fc("file.exportSvg", { ids: ids, path: tmp });
    var svg = OC11_read(tmp);
    try { new File(tmp).remove(); } catch (e) {}
    if (!svg) throw new Error("FigCraft did not export any SVG.");
    return svg;
  },
  name: function (id) { return String(this.node(id).name || ""); },
  tree: function (ids) {
    var self = this;
    var conv = function (id) {
      var n = self.node(id), type = String(n.type || "").toUpperCase(), kids = n.children || [], ks = [];
      for (var i = 0; i < kids.length; i++) ks.push(typeof kids[i] === "object" && kids[i] !== null ? kids[i].id : kids[i]);
      var group = (type === "GROUP" || type === "FRAME" || type === "SECTION" || type === "COMPONENT" || type === "INSTANCE") && ks.length > 0;
      var children = [];
      if (group) for (var k = 0; k < ks.length; k++) children.push(conv(ks[k]));
      return { id: id, name: n.name, group: group, bounds: OC11_xywh(n.absoluteBounds), children: children };
    };
    var out = [];
    for (var i = 0; i < ids.length; i++) out.push(conv(ids[i]));
    return out;
  },
  guides: function () { throw new Error("FigCraft cannot read back its guides (its API only creates them)."); },
  swatches: function () {
    var styles = OC11_fc("style.list", { type: "fill" }), list = (styles instanceof Array) ? styles : ((styles && styles.styles) || []), out = [];
    for (var i = 0; i < list.length; i++) {
      var paints = list[i].fills || list[i].paints || [], h = paints.length ? OC11_rgbHex(paints[0].color) : null;
      if (h) out.push({ name: list[i].name || "Style", hex: h });
    }
    if (!out.length) {   // no colour styles: the selection's colours
      var colors = (OC11_fc("selection.colors", {}) || {}).colors || [];
      for (var k = 0; k < colors.length; k++) {
        var hc = OC11_rgbHex(colors[k].paint && colors[k].paint.color);
        if (hc) out.push({ name: colors[k].style || ("Color " + (k + 1)), hex: hc });
      }
    }
    return out;
  },
  raster: function (ids, path, scale) { OC11_fc("file.export", { ids: ids, format: "png", scale: scale, path: path }); },
  exportPDF: function (path) {
    OC11_fc("file.exportFramesPdf", { path: path });
    var docs = OC11_fc("doc.list", {}) || [];
    for (var i = 0; i < docs.length; i++) if (docs[i].active === true) return docs[i].name || "FigCraft";
    return "FigCraft";
  },
  update: function (id) {
    var n = this.node(id), u = { path: null, fill: null, stroke: null, width: null, size: null };
    var f = (n.fills || [])[0], s = (n.strokes || [])[0];
    if (f && OC11_rgbHex(f.color)) u.fill = OC11_rgba(OC11_rgbHex(f.color));
    if (s && OC11_rgbHex(s.color)) u.stroke = OC11_rgba(OC11_rgbHex(s.color));
    if (OC11_num(n.strokeWeight) !== null) u.width = +n.strokeWeight;
    if (OC11_num(n.width) !== null && OC11_num(n.height) !== null) u.size = [+n.width, +n.height];
    return u;
  }
};

// DesignCraft: geometry from the selection's snippet, item by item with the transforms of the
// groups above it.
var OC11_DesignCraft = {
  app: "DesignCraft", word: "la page", model: null,
  load: function () {
    if (this.model) return this.model;
    var b64 = (OC11_dc("snippet.export", {}) || {}).base64;
    if (!b64) throw new Error("DesignCraft did not export the selection.");
    this.model = OC11_parse(OC11_utf8(OC11_unzip(OC11_b64bytes(b64), "document.json")));
    if (!this.model) throw new Error("DesignCraft: unreadable selection.");
    var all = {}, self = this;
    var walk = function (list, parent) {
      for (var i = 0; i < list.length; i++) {
        var it = list[i], xf = self.compose(parent, it.xf instanceof Array && it.xf.length === 6 ? it.xf : [1, 0, 0, 1, 0, 0]);
        all[String(it.id)] = { item: it, xf: xf };
        if (it.content && it.content.type === "group") walk(it.content.items || [], xf);
      }
    };
    var spreads = this.model.spreads || [];
    for (var s = 0; s < spreads.length; s++) walk(spreads[s].items || [], [1, 0, 0, 1, 0, 0]);
    this.items = all;
    return this.model;
  },
  compose: function (a, b) {
    return [a[0] * b[0] + a[2] * b[1], a[1] * b[0] + a[3] * b[1], a[0] * b[2] + a[2] * b[3], a[1] * b[2] + a[3] * b[3],
            a[0] * b[4] + a[2] * b[5] + a[4], a[1] * b[4] + a[3] * b[5] + a[5]];
  },
  apply: function (xf, p) { return p instanceof Array ? [xf[0] * p[0] + xf[2] * p[1] + xf[4], xf[1] * p[0] + xf[3] * p[1] + xf[5]] : null; },
  colorOf: function (name, tint) {
    if (!name || name === "[None]") return null;
    var sw = this.model.swatches || [];
    for (var i = 0; i < sw.length; i++) {
      if (sw[i].name !== name || !sw[i].value || !sw[i].value.color) continue;
      var c = OC11_rgba(OC11_hex(sw[i].value.color)), t = Math.min(Math.max(OC11_num(tint) === null ? 1 : +tint, 0), 1);
      return { model: "rgb", r: 1 - t * (1 - c[0]), g: 1 - t * (1 - c[1]), b: 1 - t * (1 - c[2]) };
    }
    return null;
  },
  // The leaves under id, in the form OC11_svgFromObjects takes (paths in spread coordinates).
  objects: function (id) {
    this.load();
    var e = this.items[String(id)];
    if (!e) return [];
    var it = e.item, xf = e.xf, out = [];
    if (it.content && it.content.type === "group") {
      var kids = it.content.items || [];
      for (var k = 0; k < kids.length; k++) out = out.concat(this.objects(kids[k].id));
      return out;
    }
    var subs = (it.path && it.path.subpaths) || [], ss = [], minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
    for (var i = 0; i < subs.length; i++) {
      var an = subs[i].anchors || [], aa = [];
      for (var j = 0; j < an.length; j++) {
        var o = {}, p = this.apply(xf, an[j].p);
        if (p) { o.p = p; minX = Math.min(minX, p[0]); minY = Math.min(minY, p[1]); maxX = Math.max(maxX, p[0]); maxY = Math.max(maxY, p[1]); }
        if (an[j]["in"]) o["in"] = this.apply(xf, an[j]["in"]);
        if (an[j].out) o.out = this.apply(xf, an[j].out);
        aa.push(o);
      }
      ss.push({ closed: subs[i].closed === true, anchors: aa });
    }
    if (!ss.length || minX === Infinity) return [];
    var ob = { path: { subpaths: ss }, bounds: [minX, minY, maxX, maxY], opacity: OC11_num(it.opacity) === null ? 1 : +it.opacity, name: it.name || "" };
    var fill = this.colorOf(it.fill && it.fill.swatch, it.fill && it.fill.tint);
    if (fill) ob.fills = [{ type: "solid", color: fill }];
    var st = it.stroke || {}, sc = this.colorOf(st.swatch, st.tint);
    if (sc) ob.strokes = [{ paint: { type: "solid", color: sc }, width: OC11_num(st.weight) === null ? 1 : +st.weight,
                            join: st.join || "miter", cap: st.cap || "butt", miterLimit: OC11_num(st.miterLimit) === null ? 4 : +st.miterLimit }];
    return [ob];
  },
  selection: function () {
    this.model = null;
    var info = OC11_dc("document.inspect", {}) || {};
    return (info.selection && info.selection.items) || [];
  },
  setSelection: function (ids) { try { OC11_dc("selection.set", { ids: ids }); } catch (e) {} },
  leafBounds: function (id) {
    var objs = this.objects(id), rs = [];
    for (var i = 0; i < objs.length; i++) rs.push(OC11_rect(objs[i].bounds));
    return OC11_union(rs);
  },
  bounds: function (ids) {
    var rs = [];
    for (var i = 0; i < ids.length; i++) rs.push(this.leafBounds(ids[i]));
    return OC11_union(rs);
  },
  boards: function () {
    var spreads = (OC11_dc("document.inspect", {}) || {}).spreads || [], out = [];
    for (var s = 0; s < spreads.length; s++) {
      var pages = spreads[s].pages || [];
      for (var p = 0; p < pages.length; p++) {
        var r = OC11_rect(pages[p].bounds);
        if (r) out.push({ r: r, name: "Page " + (pages[p].name || "") });
      }
    }
    return out;
  },
  svg: function (ids) {
    var objs = [];
    for (var i = 0; i < ids.length; i++) objs = objs.concat(this.objects(ids[i]));
    if (!objs.length) throw new Error("DesignCraft: the selection has no paths (text frames and images do not go through).");
    return OC11_svgFromObjects(objs);
  },
  name: function (id) { this.load(); var e = this.items[String(id)]; return e ? String(e.item.name || "") : ""; },
  tree: function (ids) {
    this.load();
    var self = this;
    var conv = function (id) {
      var e = self.items[String(id)], it = e ? e.item : {}, group = !!(it.content && it.content.type === "group"), children = [];
      if (group) { var kids = it.content.items || []; for (var k = 0; k < kids.length; k++) children.push(conv(kids[k].id)); }
      return { id: id, name: it.name, group: group && children.length > 0, bounds: self.leafBounds(id), children: children };
    };
    var out = [];
    for (var i = 0; i < ids.length; i++) out.push(conv(ids[i]));
    return out;
  },
  guides: function () {
    var list = OC11_dc("guide.list", {}) || [], out = [];
    for (var i = 0; i < list.length; i++) out.push({ vertical: /^v/i.test(String(list[i].orientation || "")), pos: +list[i].position || 0 });
    return out;
  },
  swatches: function () {
    try { this.load(); }
    catch (e) { throw new Error("Select an object in DesignCraft: its swatches come with the selection."); }
    var sw = this.model.swatches || [], out = [];
    for (var i = 0; i < sw.length; i++) {
      var v = sw[i].value, n = String(sw[i].name || "");
      if (v && v.kind === "color" && v.color && n.charAt(0) !== "[") out.push({ name: n, hex: OC11_hex(v.color) });
    }
    return out;
  },
  // DesignCraft exports pages only: the selection's SVG, which EffectCraft imports as footage.
  raster: function (ids, path) {
    var f = new File(path.replace(/\.png$/i, ".svg"));
    f.encoding = "UTF-8";
    if (!f.open("w")) throw new Error("Cannot write: " + f.fsName);
    f.write(this.svg(ids)); f.close();
    return f.fsName;
  },
  exportPDF: function (path) {
    OC11_dc("file.exportPdf", { path: path });
    return String((OC11_dc("document.inspect", {}) || {}).title || "DesignCraft");
  },
  update: function (id) {
    var u = { path: null, fill: null, stroke: null, width: null, size: null }, o = this.objects(id)[0];
    if (!o) return u;
    u.path = OC11_pathValue({ kind: { path: o.path } });
    if (o.fills) u.fill = OC11_rgba(OC11_hex(o.fills[0].color));
    if (o.strokes) { u.stroke = OC11_rgba(OC11_hex(o.strokes[0].paint.color)); u.width = o.strokes[0].width; }
    var b = OC11_rect(o.bounds);
    if (b) u.size = [b.w, b.h];
    return u;
  }
};

// ---------------------------------------------------------------- actions for FigCraft and DesignCraft
// The same buttons as VectorCraft's, through the source.

function OC11_srcBoard(src, r) {
  var boards = src.boards();
  if (r) {
    var cx = r.x + r.w / 2, cy = r.y + r.h / 2;
    for (var i = boards.length - 1; i >= 0; i--) {   // innermost board under the centre
      var b = boards[i].r;
      if (cx >= b.x && cx <= b.x + b.w && cy >= b.y && cy <= b.y + b.h) return boards[i];
    }
  }
  if (boards.length) return boards[0];
  return { r: r ? { x: r.x, y: r.y, w: r.w, h: r.h } : { x: 0, y: 0, w: 1920, h: 1080 }, name: src.app };
}

function OC11_srcSelection(src) {
  var ids = src.selection();
  if (!ids.length) throw new Error("Nothing is selected in " + src.app + ".");
  return ids;
}

function OC11_srcTransfer(src, separate) {
  var ids = OC11_srcSelection(src), all = src.bounds(ids), board = OC11_srcBoard(src, all).r, group = OC11_centreIn(all, board), pieces = [];
  if (!separate || ids.length === 1) {
    var n = ids.length === 1 ? (src.name(ids[0]) || src.app) : src.app + " (" + ids.length + " shapes)";
    pieces.push({ svg: src.svg(ids), name: n, center: group, group: group });
  } else {
    for (var i = 0; i < ids.length; i++) {
      pieces.push({ svg: src.svg([ids[i]]), name: src.name(ids[i]) || ("Shape " + (i + 1)), center: OC11_centreIn(src.bounds([ids[i]]), board), group: group });
    }
  }
  src.setSelection(ids);
  return OC11_paste(pieces, OC11_center());
}

function OC11_srcSplit(src) {
  var ids = OC11_srcSelection(src), comp = OC11_comp(), cw = comp.width, ch = comp.height, center = OC11_center();
  var all = src.bounds(ids), board = OC11_srcBoard(src, all).r, group = OC11_centreIn(all, board), count = 0;
  var place = function (layer, r) {
    var c = OC11_centreIn(r, board);
    if (c) app.run("prop.set", { layer: layer, path: "transform/position", value: OC11_compPos(c, group, cw, ch, center) });
  };
  var build = function (n) {
    if (n.group) {
      var nr = app.run("layer.newNull", { name: n.name || "Group" }) || {};
      if (nr.layer === undefined || nr.layer === null) return null;
      place(nr.layer, n.bounds);
      for (var i = n.children.length - 1; i >= 0; i--) {   // children top first: bottom first here
        var child = build(n.children[i]);
        if (child !== null) app.run("layer.setParent", { layers: [child], parent: nr.layer, compensate: true });
      }
      return nr.layer;
    }
    var svg;
    try { svg = src.svg([n.id]); } catch (e) { return null; }   // text, images: nothing to draw
    var r = app.run("edit.pasteSvg", { svg: svg, name: n.name || ("Shape " + (count + 1)) }) || {};
    if (r.layer === undefined || r.layer === null) return null;
    app.run("layer.transform", { layers: [r.layer], op: "center" });
    place(r.layer, n.bounds);
    count++;
    return r.layer;
  };
  var tree = src.tree(ids);
  app.beginUndoGroup("Overcraft: split into layers (" + src.app + ")");
  try { for (var t = 0; t < tree.length; t++) build(tree[t]); }
  finally { app.endUndoGroup(); src.setSelection(ids); }
  return OC11_created(count);
}

function OC11_srcNewComp(src) {
  var ids = src.selection(), b = OC11_srcBoard(src, ids.length ? src.bounds(ids) : null);
  var w = Math.round(b.r.w), h = Math.round(b.r.h), p = { name: b.name, width: w, height: h };
  try { var c = OC11_compInfo(); if (c.frameRate) p.frameRate = c.frameRate; } catch (e) {}
  app.run("comp.new", p);
  return OC11_compMade(b.name, w, h);
}

function OC11_srcImportDoc(src) {
  OC11_comp();
  var pdf = OC11_outputFolder() + "/" + src.app + " " + OC11_stamp() + ".pdf";
  var title = src.exportPDF(pdf);
  app.run("file.import", { paths: [pdf], importAs: "composition", addToComp: true });
  return OC11_docImported(title);
}

function OC11_srcRasterize(src) {
  var ids = OC11_srcSelection(src), comp = OC11_comp(), center = OC11_center();
  var r = src.bounds(ids), c = OC11_centreIn(r, OC11_srcBoard(src, r).r), scale = OC11_options().scale;
  var png = OC11_outputFolder() + "/Rasterized " + src.app + " " + OC11_stamp() + ".png";
  var file = src.raster(ids, png, scale) || png, k = /\.svg$/i.test(file) ? 100 : 100 / scale;
  src.setSelection(ids);
  app.beginUndoGroup("Overcraft: rasterize (" + src.app + ")");
  try {
    var layer = OC11_importNewLayer({ paths: [file] });
    app.run("prop.set", { layer: layer, path: "transform/scale", value: [k, k, 100] });
    if (c) app.run("prop.set", { layer: layer, path: "transform/position", value: OC11_compPos(c, c, comp.width, comp.height, center) });
  } finally { app.endUndoGroup(); }
  return "Selection rasterized: " + String(file).split("/").pop() + ".";
}

function OC11_srcGuides(src) {
  var comp = OC11_comp(), center = OC11_center(), list = src.guides();
  if (!list.length) throw new Error("No guides in " + src.app + ".");
  var ids = src.selection(), b = OC11_srcBoard(src, ids.length ? src.bounds(ids) : null).r;
  var dx = center ? (comp.width - b.w) / 2 : 0, dy = center ? (comp.height - b.h) / 2 : 0;
  app.beginUndoGroup("Overcraft: guides (" + src.app + ")");
  try {
    for (var i = 0; i < list.length; i++) {
      app.run("view.addGuide", list[i].vertical ? { orientation: "vertical", position: list[i].pos - b.x + dx }
                                                : { orientation: "horizontal", position: list[i].pos - b.y + dy });
    }
  } finally { app.endUndoGroup(); }
  return OC11_guidesDone(list.length);
}

function OC11_srcSwatches(src) {
  OC11_comp();
  var colors = src.swatches();
  if (!colors.length) throw new Error("No colors to transfer in " + src.app + ".");
  return OC11_swatchLayer(colors, src.app);
}

function OC11_srcUpdate(src) {
  var st = app.run("editor.state", {}) || {}, selected = st.selected_props || [];
  if (!selected.length) throw new Error("Select a property in EffectCraft (path, size, color or stroke width).");
  var ids = OC11_srcSelection(src);
  return OC11_applyUpdate(selected, src.update(ids[0]));
}

// The selection, as SVG, into VectorCraft's document (a new one the frame's size when none is
// open): it keeps its place in its frame (frame → artboard), or goes to the artboard's centre
// with « Centrer » or when it isn't in a frame.
function OC11_srcToVC(src) {
  if (!OC11_vcOpen()) throw new Error("VectorCraft" + OC11_notOpen() + OC11_PORT_VC + ").");
  var ids = OC11_srcSelection(src), all = src.bounds(ids);
  if (!all) throw new Error("Selection without size in " + src.app + ".");
  var b = OC11_srcBoard(src, all), board = b.r, cx = all.x + all.w / 2, cy = all.y + all.h / 2;
  var inBoard = board && board !== all && cx >= board.x && cx <= board.x + board.w && cy >= board.y && cy <= board.y + board.h;
  var name = ids.length === 1 ? (src.name(ids[0]) || src.app) : src.app + " (" + ids.length + " shapes)";
  var svg = src.svg(ids);
  src.setSelection(ids);
  if (!OC11_hasDocument()) {
    var size = inBoard ? board : all;
    OC11_vc("file.new", { name: inBoard ? b.name : name, width: Math.max(1, Math.round(size.w)), height: Math.max(1, Math.round(size.h)), units: "Pixels" });
  }
  var placed = OC11_vc("file.place", { name: name + ".svg", dataBase64: OC11_b64enc(svg), link: false }) || {};
  var pid = (placed.ids || [])[0];
  if (pid === undefined) throw new Error("VectorCraft did not place the selection.");
  var ins = OC11_vc("document.inspect", {}) || {}, boards = ins.artboards || [], ab = null;
  if (boards.length) { var bi = +ins.activeArtboard || 0; ab = OC11_rect(boards[bi >= 0 && bi < boards.length ? bi : 0]); }
  var node = OC11_findNode(pid, ins.layers), gb = node && OC11_rect(node.bounds);
  if (ab && gb) {
    var tx, ty;
    if (inBoard && !OC11_center()) { tx = ab.x + (all.x - board.x); ty = ab.y + (all.y - board.y); }   // same place in the frame
    else { tx = ab.x + (ab.w - gb.w) / 2; ty = ab.y + (ab.h - gb.h) / 2; }
    OC11_vc("object.move", { ids: [pid], dx: tx - gb.x, dy: ty - gb.y });
  }
  try { OC11_vc("object.setProps", { ids: [pid], name: name }); } catch (e) {}
  OC11_vc("select.set", { ids: [pid] });
  var kept = inBoard && !OC11_center();
  return ("“" + name + "” sent to VectorCraft" + (kept ? ", in its place on the artboard." : ", centered."));
}

var OC11_SRC_ACTIONS = {
  push: function (s) { return OC11_srcTransfer(s, true); },
  combine: function (s) { return OC11_srcTransfer(s, false); },
  split: OC11_srcSplit, newcomp: OC11_srcNewComp, importdoc: OC11_srcImportDoc, rasterize: OC11_srcRasterize,
  guides: OC11_srcGuides, swatches: OC11_srcSwatches, update: OC11_srcUpdate, tovc: OC11_srcToVC,
  setup: function () { return "Overcraft " + OC11_VERSION + ": actions go through this Overcraft panel in EffectCraft."; }
};

// Runs an action for an app and returns [ok, message].
function OC11_appPerform(appName, action, fn) {
  OC11_busy = true;
  OC11_status("… " + appName, null);
  var ok = true, msg;
  try { msg = fn(); }
  catch (e) { ok = false; msg = String(e.message || e); }
  finally { OC11_busy = false; }
  OC11_status(appName + ": " + msg, ok);
  return [ok, msg];
}

function OC11_srcRun(src, action) {
  var fn = OC11_SRC_ACTIONS[action];
  if (!fn) return OC11_appPerform(src.app, action, function () { throw new Error("Unknown action: " + action); });
  return OC11_appPerform(src.app, action, function () { return fn(src); });
}

// ---------------------------------------------------------------- PhotoCraft (pixels)
// Its control channel writes files only beneath its automation write root (<Overcraft>/PhotoCraft/out),
// and app.save re-targets the document it saves: Overcraft saves a duplicate, then closes it.

// The « Overcraft » set, most used first; Button Mode colours: violet the main transfer, orange
// its variants, gray the swatches.
var OC11_PC_ACTIONS = [["push", "Transfer layers", "violet"], ["combine", "One layer", "orange"],
  ["sequence", "Image sequence", "orange"], ["swatches", "Swatches", "gray"]];
function OC11_pcName(a) { return a[1]; }

// Builds the « Overcraft » action set, or rebuilds it when its buttons aren't this version's
// (they are found by the swatch each one adds, "overcraft:<action>").
function OC11_pcSetup() {
  var list = OC11_pc("actions.list", {}) || {}, sets = list.sets || [], acts = list.actions || [], mine = [];
  for (var j = 0; j < acts.length; j++) if (acts[j].set === "Overcraft") mine.push(acts[j].name);
  var has = false;
  for (var i = 0; i < sets.length; i++) if (sets[i] === "Overcraft") has = true;
  if (has && mine.length === OC11_PC_ACTIONS.length) {
    var same = true;
    for (var q = 0; q < mine.length; q++) {
      var want = OC11_pcName(OC11_PC_ACTIONS[q]);
      if (mine[q] !== want && mine[q] !== "Overcraft · " + want) same = false;
    }
    if (same) return false;
  }
  for (var d = 0; d < mine.length; d++) { try { OC11_pc("actions.delete", { action: mine[d] }); } catch (e) {} }
  if (!has) OC11_pc("actions.newSet", { name: "Overcraft" });
  for (var k = 0; k < OC11_PC_ACTIONS.length; k++) {
    var a = OC11_PC_ACTIONS[k], name = OC11_pcName(a);
    try { OC11_pc("actions.record", { name: name, set: "Overcraft" }); }
    catch (e) { name = "Overcraft · " + OC11_pcName(a); OC11_pc("actions.record", { name: name, set: "Overcraft" }); }   // name taken by another action
    OC11_pc("actions.stop", {});
    OC11_pc("actions.insert", { action: name, id: "swatches.add", params: { color: "#000000", name: "overcraft:" + a[0] } });
    OC11_pc("actions.setColor", { action: name, color: a[2] });
  }
  return true;
}

function OC11_pcSaveDuplicate(name, keep) {
  var out = OC11_ocDir("PhotoCraft") + "/out";
  OC11_mkdirs(out + "/tmp");
  OC11_pc("image.duplicate", { name: "overcraft-tmp" });
  try {
    if (keep) {
      var layers = (OC11_pc("layer.list", { flat: true }) || {}).layers || [];
      for (var i = 0; i < layers.length; i++) {
        if (!keep[String(layers[i].name)] && layers[i].kind !== "Group") { try { OC11_pc("layer.hideLayers", { layer: layers[i].id }); } catch (e) {} }
      }
    }
    OC11_pcMethod("app.save", { path: "tmp/" + name, maximizeCompatibility: true }, 55);
  } finally {
    try { OC11_pc("file.close", { save: "discard" }); } catch (e) {}
  }
  return out + "/tmp/" + name;
}

function OC11_pcSelectedLayers() {
  var info = OC11_pc("document.inspect", {}) || {}, sel = {}, ids = info.selectedLayers || [], out = [];
  for (var i = 0; i < ids.length; i++) sel[String(ids[i])] = true;
  var layers = (OC11_pc("layer.list", { flat: true }) || {}).layers || [];
  for (var k = 0; k < layers.length; k++) if (sel[String(layers[k].id)] && layers[k].kind !== "Group") out.push(layers[k]);
  if (!out.length) throw new Error("No layer selected in PhotoCraft.");
  return out;
}

// Where a canvas-sized layer goes: the canvas maps onto the comp, or, with center, the
// selection's centre goes to the comp's centre.
function OC11_pcPosition(canvas, cw, ch, group, center) {
  var cc = [canvas[0] / 2, canvas[1] / 2];
  if (!center || !group) return [cc[0] + (cw - canvas[0]) / 2, cc[1] + (ch - canvas[1]) / 2];
  return [cw / 2 - (group.x + group.w / 2) + cc[0], ch / 2 - (group.y + group.h / 2) + cc[1]];
}

function OC11_pcGroup(layers) {
  var rs = [];
  for (var i = 0; i < layers.length; i++) rs.push(OC11_xywh(layers[i].bounds));
  return OC11_union(rs);
}

function OC11_pcRun(action) {
  var info = OC11_pc("document.inspect", {}) || {};
  var canvas = [+info.width || 1920, +info.height || 1080], center = OC11_center();
  var title = String(info.name || "PhotoCraft").replace(/\//g, "-"), stamp = OC11_stamp(), comp, i, id;
  switch (action) {
  case "setup":
    return OC11_pcSetup() ? "“Overcraft” action set created." : OC11_SRC_ACTIONS.setup();
  case "push":
    comp = OC11_comp();
    var layers = OC11_pcSelectedLayers(), group = OC11_pcGroup(layers), psd = OC11_pcSaveDuplicate(title + " " + stamp + ".psd");
    app.beginUndoGroup("Overcraft: PhotoCraft layers");
    try {
      for (i = layers.length - 1; i >= 0; i--) {   // bottom first, each import lands above
        id = OC11_importNewLayer({ paths: [psd], layer: layers[i].name || "" });
        app.run("prop.set", { layer: id, path: "transform/position", value: OC11_pcPosition(canvas, comp.width, comp.height, group, center) });
      }
    } finally { app.endUndoGroup(); }
    return (layers.length + " PhotoCraft layer" + OC11_plural(layers.length, "s") + " transferred.");
  case "combine":
    comp = OC11_comp();
    var ls = OC11_pcSelectedLayers(), keep = {};
    for (i = 0; i < ls.length; i++) keep[String(ls[i].name)] = true;
    var png = OC11_pcSaveDuplicate(title + " " + stamp + ".png", keep);
    id = OC11_importNewLayer({ paths: [png] });
    app.run("prop.set", { layer: id, path: "transform/position", value: OC11_pcPosition(canvas, comp.width, comp.height, OC11_pcGroup(ls), center) });
    return ("Selection rasterized into one layer (" + ls.length + " PhotoCraft layer" + OC11_plural(ls.length, "s") + ").");
  case "sequence":
    comp = OC11_comp();
    var tl = (OC11_pc("timeline.info", {}) || {}).timeline;
    if (!tl) throw new Error("This PhotoCraft document has no timeline (Window › Timeline).");
    // PhotoCraft counts the timeline in frames (duration, workStart, workEnd).
    var fps = +tl.fps || 30, frames = Math.max(1, Math.round(+tl.duration || 1));
    if (frames > 600) throw new Error(("Sequence too long (" + frames + " frames, 600 at most)."));
    var startFrame = +tl.current || 0, first = null;
    try {
      for (var f = 0; f < Math.max(frames, 1); f++) {
        OC11_pc("timeline.setFrame", { frame: f });
        var url = OC11_pcSaveDuplicate(title + " " + stamp + " " + ("000" + f).slice(-4) + ".png");
        if (first === null) first = url;
      }
    } finally { try { OC11_pc("timeline.setFrame", { frame: startFrame }); } catch (e) {} }
    id = OC11_importNewLayer({ paths: [first], sequence: true, frameRate: fps });
    app.run("prop.set", { layer: id, path: "transform/position", value: OC11_pcPosition(canvas, comp.width, comp.height, null, false) });
    return ("Sequence of " + frames + " frames imported at " + Math.round(fps) + " fps.");
  case "newcomp":
    var p = { name: title, width: Math.round(canvas[0]), height: Math.round(canvas[1]) };
    try { var ci = OC11_compInfo(); if (ci.frameRate) p.frameRate = ci.frameRate; } catch (e) {}
    app.run("comp.new", p);
    return OC11_compMade(title, p.width, p.height);
  case "importdoc":
    OC11_comp();
    var doc = OC11_pcSaveDuplicate(title + " " + stamp + ".psd");
    app.run("file.import", { paths: [doc], importAs: "composition", addToComp: true });
    return ("Document “" + title + "” imported into the comp (layers kept).");
  case "guides":
    throw new Error("PhotoCraft cannot read back its guides (its API only creates them).");
  case "swatches":
    var groups = (OC11_pc("swatches.list", {}) || {}).groups || [], colors = [];
    for (i = 0; i < groups.length; i++) {
      var sw = groups[i].swatches || [];
      for (var k = 0; k < sw.length; k++) {
        if (sw[k].hex && String(sw[k].name || "").indexOf("overcraft:") !== 0) colors.push({ name: String(sw[k].name || ""), hex: sw[k].hex });
      }
    }
    if (!colors.length) throw new Error("No swatches in PhotoCraft.");
    return OC11_swatchLayer(colors, "PhotoCraft");
  }
  throw new Error("Unknown action: " + action);
}

// ---------------------------------------------------------------- the watchers

function OC11_fcTell(text) {
  try { OC11_fc("plugin.event", { id: "app.overcraft.figcraft", control: "status", value: text }, 5); } catch (e) {}
}

function OC11_fcPoll(st) {
  if (!st.ready) {   // first sight: the plug-in, from <Overcraft>/FigCraft, when missing
    st.ready = true;
    // Missing, or another version than the one in <Overcraft>/FigCraft (an update): imported.
    var list = (OC11_fc("plugin.list", {}) || {}).plugins || [], have = null;
    for (var i = 0; i < list.length; i++) if (list[i].id === "app.overcraft.figcraft") have = String(list[i].version || "");
    var manifest = OC11_ocDir("FigCraft") + "/figcraft-plugin.json", want = (OC11_parse(OC11_read(manifest) || "") || {}).version;
    if ((have === null || (want && have !== String(want))) && new File(manifest).exists) {
      OC11_fc("plugin.import", { path: manifest });
      OC11_fc("plugin.run", { id: "app.overcraft.figcraft", command: "panel" });
      OC11_status(("FigCraft: Overcraft plug-in " + (have === null ? "installed" : "updated") + " (Plugins › Overcraft)."), true);
    }
  }
  var ui = OC11_fc("plugin.ui", { id: "app.overcraft.figcraft" }, 3) || {};
  var status = String((ui.values && ui.values.status) || ""), mark = status.indexOf(" · #");
  if (mark < 0) return;
  var tail = status.slice(mark + 4), first = st.last === null;
  if (tail === st.last) return;
  st.last = tail;
  if (first && status.charAt(0) !== "▶") return;
  var bits = tail.split(" "), action = bits[bits.length - 1];
  var r = OC11_srcRun(OC11_FigCraft, action);
  OC11_fcTell((r[0] ? "✓ " : "⚠ ") + r[1]);
}

function OC11_dcPoll(st) {
  if (!st.ready) {   // first sight: the Overcraft library, opened in the Library panel
    st.ready = true;
    var lib = OC11_ocDir("DesignCraft") + "/Overcraft.dclib", open = false;
    try {
      var libs = OC11_dc("library.list", {}), arr = (libs instanceof Array) ? libs : ((libs && libs.libraries) || []);
      // This version's library is open: its first button, and six of them (older ones had more).
      open = arr.length === 6 && String(arr[0].name || "") === "Transfer to EffectCraft";
    } catch (e) {}
    if (!open && new File(lib).exists) {
      OC11_dc("library.open", { path: lib });
      try { OC11_dc("window.panel.dock", { panel: "library", anchor: "properties", zone: "tab" }); } catch (e) {}
      try { OC11_dc("window.panel.activate", { panel: "library" }); } catch (e) {}
    }
  }
  var info = OC11_dc("document.inspect", {}, 3) || {}, spreads = info.spreads || [], count = 0;
  for (var s = 0; s < spreads.length; s++) count += (spreads[s].items || []).length;
  var selection = (info.selection && info.selection.items) || [];
  if (st.count < 0 || count <= st.count) { st.count = count; st.sel = selection; return; }
  // Something was added: an Overcraft button?
  var clicked = null, removed = 0;
  for (var a in OC11_SRC_ACTIONS) {
    var found = OC11_dc("object.findByLabel", { label: "overcraft:" + a }), ids = (found instanceof Array) ? found : ((found && found.ids) || []);
    if (!ids.length) continue;
    try { OC11_dc("edit.clear", { ids: ids }); } catch (e) {}
    removed += ids.length;
    if (clicked === null) clicked = a;
  }
  st.count = count - removed;
  if (clicked === null) { st.sel = selection; return; }
  OC11_DesignCraft.setSelection(st.sel);
  OC11_srcRun(OC11_DesignCraft, clicked);
}

function OC11_pcPoll(st) {
  if (!st.ready) { st.ready = true; if (OC11_pcSetup()) OC11_status("PhotoCraft: “Overcraft” action set ready (Window › Actions, Button Mode).", true); }
  var groups = (OC11_pc("swatches.list", {}, 3) || {}).groups || [], names = [];
  for (var i = 0; i < groups.length; i++) {
    var sw = groups[i].swatches || [];
    for (var k = 0; k < sw.length; k++) if (String(sw[k].name || "").indexOf("overcraft:") === 0) names.push(sw[k].name);
  }
  if (!names.length) return;
  try { OC11_pc("swatches.delete", { swatch: names }); } catch (e) {}
  var action = names[0].slice("overcraft:".length);
  OC11_appPerform("PhotoCraft", action, function () { return OC11_pcRun(action); });
}

// Called by OC11_tick (every 300 ms): each app's port every 3 s, its buttons every second.
function OC11_appsTick() {
  var now = OC11_now(), polls = { FigCraft: OC11_fcPoll, DesignCraft: OC11_dcPoll, PhotoCraft: OC11_pcPoll };
  for (var name in polls) {
    if (OC11_busy) return;
    var st = OC11_apps[name];
    if (now - st.checked > 3000) {
      st.checked = now;
      var up = OC11_appOpen(name);
      if (!up && st.up) { st.ready = false; st.last = null; st.count = -1; }   // closed: set up again next time
      st.up = up;
    }
    if (!st.up || now - st.polled < 1000) continue;
    st.polled = now;
    try { polls[name](st); }
    catch (e) { if (!OC11_isGate(e)) st.up = false; else throw e; }
  }
}
