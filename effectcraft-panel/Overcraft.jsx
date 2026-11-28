// Overcraft.jsx: EffectCraft side of Overcraft. Dockable ScriptUI panel
// (Window > Overcraft > Overcraft.jsx): a grid of square buttons. The first one shows the
// design app Overcraft takes from (the one used last) and imports its selection; the others
// run Overcraft's actions from that app. Icons are Overcraft's own line drawings, drawn with
// ScriptUIGraphics (no image files).
//
// The panel never touches the network or files. It talks to the Overcraft app through
// EffectCraft's script settings (section "Overcraft"):
//   request  (panel -> app)  {"seq", "action", "center"}
//   options  (panel -> app)  {"center"}
//   status   (app -> panel)  {"seq", "ok", "msg", "t"}
//   source   (app -> panel)  "VectorCraft" | "FigCraft" | "DesignCraft" | "PhotoCraft"
//   alive    (app -> panel)  epoch seconds

// build.sh replaces the next line with the icon table (Overcraft_ICONS: id → polygons, 0–1 coordinates)
//@@ICONS@@
// Overcraft's installer replaces the next line with the source apps' own icons, read from
// /Applications on this Mac (Overcraft_APPICONS: app name → PNG bytes as a binary string).
//@@APPICONS@@
if (typeof Overcraft_APPICONS === "undefined") { var Overcraft_APPICONS = {}; }
if (typeof Overcraft_ICONS === "undefined") { var Overcraft_ICONS = {}; }

var Overcraft_SECTION = "Overcraft";
var Overcraft_ui = null;
var Overcraft_lastStatus = "";

// Top rows, in Overlord's order: source app, Transfer (with its menu), Update, Split, New comp,
// Import document, Swatches, Guides, Send to VectorCraft, New VectorCraft document.
var Overcraft_TOP = [
  { id: "push", tip: "Transférer vers EffectCraft (coin ◢ ou ⌥-clic : autres méthodes)", menu: true },
  { id: "update", tip: "Mettre à jour les propriétés sélectionnées" },
  { id: "split", tip: "Diviser en calques (groupes en nulls parents)" },
  { id: "newcomp", tip: "Nouvelle compo depuis le plan de travail" },
  { id: "importdoc", tip: "Importer le document" },
  { id: "swatches", tip: "Transférer les nuances" },
  { id: "guides", tip: "Transférer les repères" },
  { id: "pushvc", tip: "Envoyer les calques de forme sélectionnés vers VectorCraft" },
  { id: "newdoc", tip: "Nouveau document VectorCraft à la taille de la compo" }
];
// The Transfer button's other methods (Overlord: press and hold).
var Overcraft_TRANSFER = [
  { id: "push", label: "Transférer" },
  { id: "split", label: "Diviser en calques" },
  { id: "combine", label: "Combiner en un seul calque" },
  { id: "rasterize", label: "Rastériser la sélection" }
];
var Overcraft_VERSION = "@@VERSION@@";

// GROUPS section: EffectCraft-only actions on layer groups (a layer and its children).
var Overcraft_GROUPS = [
  { id: "precomp", label: "Précomposer", tip: "Précomposer la sélection dans une compo à sa taille" },
  { id: "decomp", label: "Décomposer", tip: "Remettre les calques de la précompo sélectionnée dans la compo" },
  { id: "toggle", label: "Afficher / masquer", tip: "Afficher ou masquer les calques sélectionnés et leurs enfants" },
  { id: "delete", label: "Supprimer", tip: "Supprimer les calques sélectionnés et leurs enfants" }
];
var Overcraft_VERSION = "@@VERSION@@";

var Overcraft_SOURCES = {
  VectorCraft: { label: "Vc", color: [0.86, 0.33, 0.20] },
  FigCraft: { label: "Fc", color: [0.25, 0.70, 0.55] },
  DesignCraft: { label: "Dc", color: [0.45, 0.65, 0.20] },
  PhotoCraft: { label: "Pc", color: [0.25, 0.45, 0.85] }
};

function Overcraft_get(key, fallback) {
  try {
    if (app.settings.haveSetting(Overcraft_SECTION, key)) return app.settings.getSetting(Overcraft_SECTION, key);
  } catch (e) {}
  return fallback;
}
function Overcraft_set(key, value) { app.settings.saveSetting(Overcraft_SECTION, key, value); }
function Overcraft_parse(text) { try { return JSON.parse(text); } catch (e) { return null; } }

function Overcraft_options() {
  if (!Overcraft_ui) return { center: true, relative: true, folder: "./Overcraft", scale: 2 };
  var sc = parseFloat(Overcraft_ui.scale.text);
  return { center: Overcraft_ui.centerBox.value, relative: Overcraft_ui.relBox.value, folder: Overcraft_ui.folder.text,
           scale: sc > 0 ? sc : 2 };
}
var Overcraft_optionsT = 0;   // when this panel last wrote or read the options
// Shows saved options (the palette in VectorCraft or DesignCraft may change them too).
function Overcraft_showOptions(o) {
  if (!o || !Overcraft_ui) return;
  Overcraft_ui.centerBox.value = o.center !== false;
  Overcraft_ui.relBox.value = o.relative !== false;
  if (o.folder) Overcraft_ui.folder.text = o.folder;
  Overcraft_ui.scale.text = (o.scale > 0 ? o.scale : 2).toFixed(2);
  Overcraft_optionsT = o.t || 0;
}
function Overcraft_saveOptions() {
  var o = Overcraft_options();
  o.t = (new Date()).getTime() / 1000;
  Overcraft_optionsT = o.t;
  Overcraft_set("options", JSON.stringify(o));
}

// Precompose the selected layers into a comp the size of their bounds (at the current time).
function Overcraft_precompSelection() {
  var comp = app.project.activeItem;
  if (!(comp instanceof CompItem)) return { ok: false, msg: "Ouvre une composition d'abord." };
  var sel = comp.selectedLayers;
  if (!sel.length) return { ok: false, msg: "Sélectionne des calques dans la composition." };
  var t = comp.time;

  function tr(layer, name) { return layer.property("ADBE Transform Group").property(name).valueAtTime(t, false); }
  // Layer space → comp space (2D, follows parents).
  function toComp(layer, p) {
    var x = p[0], y = p[1];
    for (var L = layer; L; L = L.parent) {
      var a = tr(L, "ADBE Anchor Point"), s = tr(L, "ADBE Scale"), pos = tr(L, "ADBE Position");
      var r = 0;
      try { r = tr(L, "ADBE Rotate Z"); } catch (e) {}
      r = r * Math.PI / 180;
      var dx = (x - a[0]) * s[0] / 100, dy = (y - a[1]) * s[1] / 100;
      x = pos[0] + dx * Math.cos(r) - dy * Math.sin(r);
      y = pos[1] + dx * Math.sin(r) + dy * Math.cos(r);
    }
    return [x, y];
  }
  var x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity, idx = [];
  for (var i = 0; i < sel.length; i++) {
    var l = sel[i], rc;
    idx.push(l.index);
    try { rc = l.sourceRectAtTime(t, false); } catch (e) { rc = null; }
    if (!rc || !(rc.width > 0) || !(rc.height > 0)) continue;
    var cs = [[rc.left, rc.top], [rc.left + rc.width, rc.top], [rc.left, rc.top + rc.height], [rc.left + rc.width, rc.top + rc.height]];
    for (var k = 0; k < 4; k++) {
      var p = toComp(l, cs[k]);
      x0 = Math.min(x0, p[0]); y0 = Math.min(y0, p[1]); x1 = Math.max(x1, p[0]); y1 = Math.max(y1, p[1]);
    }
  }
  if (x0 === Infinity) return { ok: false, msg: "Impossible de mesurer la sélection." };
  x0 = Math.floor(x0); y0 = Math.floor(y0);
  var w = Math.max(1, Math.ceil(x1) - x0), h = Math.max(1, Math.ceil(y1) - y0);
  idx.sort(function (a, b) { return a - b; });
  var top = idx[0];

  app.beginUndoGroup("Overcraft : précomposer la sélection");
  var name = (sel.length === 1 ? sel[0].name : comp.name) + " précomp";
  // A parent left outside the precomp can't follow: unparent with a jump so each layer keeps its place.
  var picked = {};
  for (var q = 0; q < sel.length; q++) picked[sel[q].index] = true;
  for (var q2 = 0; q2 < sel.length; q2++) {
    var S = sel[q2];
    if (!S.parent || picked[S.parent.index]) continue;
    var anc = tr(S, "ADBE Anchor Point"), was = toComp(S, [anc[0], anc[1]]);
    S.parent = null;   // EffectCraft keeps the layer in place when the parent is cleared
    var now = toComp(S, [anc[0], anc[1]]);
    if (Math.abs(now[0] - was[0]) > 0.5 || Math.abs(now[1] - was[1]) > 0.5) {   // it didn't: place it by hand
      var SP = S.property("ADBE Transform Group").property("ADBE Position"), sv = SP.valueAtTime(t, false);
      sv[0] += was[0] - now[0]; sv[1] += was[1] - now[1];
      if (SP.numKeys > 0) {
        for (var kk = 1; kk <= SP.numKeys; kk++) { var kv = SP.keyValue(kk); kv[0] += was[0] - now[0]; kv[1] += was[1] - now[1]; SP.setValueAtKey(kk, kv); }
      } else SP.setValue(sv);
    }
  }
  var pre = comp.layers.precompose(idx, name, true);
  pre.width = w; pre.height = h;
  // Move the inner layers so the bounds start at 0,0 (only layers without a parent: children follow).
  for (var j = 1; j <= pre.numLayers; j++) {
    var L = pre.layer(j);
    if (L.parent) continue;
    var P = L.property("ADBE Transform Group").property("ADBE Position");
    if (P.numKeys > 0) {
      for (var n = 1; n <= P.numKeys; n++) { var v = P.keyValue(n); v[0] -= x0; v[1] -= y0; P.setValueAtKey(n, v); }
    } else { var v2 = P.value; v2[0] -= x0; v2[1] -= y0; P.setValue(v2); }
  }
  var pl = comp.layer(top);
  pl.property("ADBE Transform Group").property("ADBE Anchor Point").setValue([w / 2, h / 2]);
  pl.property("ADBE Transform Group").property("ADBE Position").setValue([x0 + w / 2, y0 + h / 2]);
  app.endUndoGroup();
  return { ok: true, msg: "Précomposition « " + name + " » créée (" + w + "×" + h + ")." };
}

// --- GROUPS: decompose, toggle, delete ---------------------------------------------------

function Overcraft_comp() { var c = app.project.activeItem; return c instanceof CompItem ? c : null; }

// Copies one transform-like property (value or keys) from a layer to another.
function Overcraft_copyProp(src, dst) {
  if (src.numKeys > 0) {
    for (var k = 1; k <= src.numKeys; k++) dst.setValueAtTime(src.keyTime(k), src.keyValue(k));
  } else dst.setValue(src.value);
}
var Overcraft_TRANSFORM = ["ADBE Anchor Point", "ADBE Position", "ADBE Scale", "ADBE Rotate Z"];
function Overcraft_tp(layer, name) { return layer.property("ADBE Transform Group").property(name); }

// The selected precomp layers' contents go back into the comp, in place; the precomp goes
// when nothing else uses it. An animated precomp layer leaves a null with its animation.
function Overcraft_decomp() {
  var comp = Overcraft_comp();
  if (!comp) return { ok: false, msg: "Ouvre une composition d'abord." };
  var sel = comp.selectedLayers, pres = [];
  for (var i = 0; i < sel.length; i++) if (sel[i].source instanceof CompItem) pres.push(sel[i]);
  if (!pres.length) return { ok: false, msg: "Sélectionne un calque de précomposition." };
  app.beginUndoGroup("Overcraft : décomposer");
  var count = 0;
  for (var p = 0; p < pres.length; p++) {
    var P = pres[p], pre = P.source, copies = {};
    for (var j = 1; j <= pre.numLayers; j++) {   // top to bottom, each just above P: order kept
      var L = pre.layer(j);
      L.copyToComp(comp);
      var C = comp.layer(1);
      C.moveBefore(P);
      C.startTime += P.startTime;
      copies[j] = C;
      count++;
    }
    // Parent links inside the precomp (copyToComp drops them); parenting moves the layer, so
    // the local transform is written back.
    for (var j2 = 1; j2 <= pre.numLayers; j2++) {
      var L2 = pre.layer(j2);
      if (!L2.parent) continue;
      copies[j2].parent = copies[L2.parent.index];
      for (var t2 = 0; t2 < Overcraft_TRANSFORM.length; t2++) {
        try { Overcraft_copyProp(Overcraft_tp(L2, Overcraft_TRANSFORM[t2]), Overcraft_tp(copies[j2], Overcraft_TRANSFORM[t2])); } catch (e) {}
      }
    }
    // The precomp layer's transform, through a null: identity first, then P's values.
    var N = comp.layers.addNull();
    N.moveBefore(P);
    Overcraft_tp(N, "ADBE Anchor Point").setValue([0, 0]);
    Overcraft_tp(N, "ADBE Position").setValue([0, 0]);
    for (var j3 = 1; j3 <= pre.numLayers; j3++) if (!pre.layer(j3).parent) copies[j3].parent = N;
    var animated = false;
    for (var t3 = 0; t3 < Overcraft_TRANSFORM.length; t3++) {
      var sp = Overcraft_tp(P, Overcraft_TRANSFORM[t3]);
      if (sp.numKeys > 0) animated = true;
      Overcraft_copyProp(sp, Overcraft_tp(N, Overcraft_TRANSFORM[t3]));
    }
    if (animated) {
      N.name = P.name;
    } else {   // static: no null needed, the layers keep their place
      for (var j4 = 1; j4 <= pre.numLayers; j4++) if (!pre.layer(j4).parent) copies[j4].parent = null;
      N.remove();
    }
    P.remove();
    if (pre.usedIn.length === 0) pre.remove();
  }
  app.endUndoGroup();
  return { ok: true, msg: count + " calque" + (count > 1 ? "s" : "") + " sorti" + (count > 1 ? "s" : "") + " de la précomposition." };
}

// The selected layers and all their descendants (a group).
function Overcraft_group(comp) {
  var sel = comp.selectedLayers, inGroup = {}, list = [];
  for (var i = 0; i < sel.length; i++) inGroup[sel[i].index] = true;
  var grew = true;
  while (grew) {
    grew = false;
    for (var j = 1; j <= comp.numLayers; j++) {
      var L = comp.layer(j);
      if (!inGroup[j] && L.parent && inGroup[L.parent.index]) { inGroup[j] = true; grew = true; }
    }
  }
  for (var k = 1; k <= comp.numLayers; k++) if (inGroup[k]) list.push(comp.layer(k));
  return list;
}

function Overcraft_toggle() {
  var comp = Overcraft_comp();
  if (!comp) return { ok: false, msg: "Ouvre une composition d'abord." };
  if (!comp.selectedLayers.length) return { ok: false, msg: "Sélectionne des calques." };
  var list = Overcraft_group(comp), show = !comp.selectedLayers[0].enabled;
  app.beginUndoGroup("Overcraft : afficher / masquer");
  for (var i = 0; i < list.length; i++) list[i].enabled = show;
  app.endUndoGroup();
  return { ok: true, msg: list.length + " calque" + (list.length > 1 ? "s " : " ") + (show ? "affiché" : "masqué") + (list.length > 1 ? "s." : ".") };
}

function Overcraft_delete() {
  var comp = Overcraft_comp();
  if (!comp) return { ok: false, msg: "Ouvre une composition d'abord." };
  if (!comp.selectedLayers.length) return { ok: false, msg: "Sélectionne des calques." };
  var list = Overcraft_group(comp);
  app.beginUndoGroup("Overcraft : supprimer le groupe");
  for (var i = list.length - 1; i >= 0; i--) list[i].remove();
  app.endUndoGroup();
  return { ok: true, msg: list.length + " calque" + (list.length > 1 ? "s supprimés." : " supprimé.") };
}

function Overcraft_run(action) {
  var local = { precomp: Overcraft_precompSelection, decomp: Overcraft_decomp, toggle: Overcraft_toggle, "delete": Overcraft_delete };
  if (local[action]) {   // EffectCraft only: runs here, Overcraft not needed
    var r;
    try { r = local[action](); } catch (e) { r = { ok: false, msg: String(e) }; }
    Overcraft_ui.status.text = (r.ok ? "✓ " : "⚠ ") + r.msg;
    return;
  }
  if (action !== "setup" && action !== "help" && action !== "newcomp" && !(app.project.activeItem instanceof CompItem)) {
    Overcraft_ui.status.text = "Ouvre une composition d'abord.";
    return;
  }
  var req = Overcraft_options();
  req.seq = (new Date()).getTime();
  req.action = action;
  Overcraft_ui.status.text = "…";
  Overcraft_set("request", JSON.stringify(req));
}

function Overcraft_poll() {
  if (!Overcraft_ui) return;
  var alive = parseFloat(Overcraft_get("alive", "0")) || 0;
  var connected = (new Date()).getTime() / 1000 - alive < 12;
  Overcraft_ui.link.text = connected ? "● Overcraft connecté" : "○ Overcraft n'est pas lancé";
  var opts = Overcraft_parse(Overcraft_get("options", ""));
  if (opts && (opts.t || 0) > Overcraft_optionsT + 0.001) Overcraft_showOptions(opts);
  var raw = Overcraft_get("status", "");
  if (raw && raw !== Overcraft_lastStatus) {
    Overcraft_lastStatus = raw;
    var st = Overcraft_parse(raw);
    if (st && st.msg) Overcraft_ui.status.text = (st.ok ? "✓ " : "⚠ ") + st.msg;
  }
}

// --- Icons: Overcraft's own line drawings on 52×52 tiles ------------------------------

function Overcraft_draw(id) {
  return function () {
    var g = this.graphics;
    var w = this.size[0], h = this.size[1], cx = w / 2, cy = h / 2;
    var bg = g.newBrush(g.BrushType.SOLID_COLOR, this.overcraftHover ? [0.30, 0.30, 0.30, 1] : [0.22, 0.22, 0.22, 1]);
    g.newPath(); g.rectPath(0, 0, w, h); g.fillPath(bg);
    var pen = g.newPen(g.PenType.SOLID_COLOR, [0.86, 0.86, 0.86, 1], 2);
    var fill = g.newBrush(g.BrushType.SOLID_COLOR, [0.86, 0.86, 0.86, 1]);
    function line(pts) { g.newPath(); g.moveTo(pts[0][0], pts[0][1]); for (var i = 1; i < pts.length; i++) g.lineTo(pts[i][0], pts[i][1]); g.strokePath(pen); }
    function box(x, y, bw, bh) { line([[x, y], [x + bw, y], [x + bw, y + bh], [x, y + bh], [x, y]]); }

    // EffectCraft's Transfer imports the design app's selection: its own icon ("pull").
    var icon = Overcraft_ICONS[{ push: "pull", update: "ecupdate" }[id] || id];
    if (icon) {   // the icon set from icons-source/icones.pdf, filled white; nested levels alternate white / tile colour
      var side = Math.min(w, h) - 6, ox = (w - side) / 2, oy = (h - side) / 2;
      function shape(list, brush) {
        if (!list.length) return;
        g.newPath();
        for (var p = 0; p < list.length; p++) {
          var q = list[p];
          g.moveTo(ox + q[0] * side, oy + q[1] * side);
          for (var k2 = 2; k2 < q.length; k2 += 2) g.lineTo(ox + q[k2] * side, oy + q[k2 + 1] * side);
          g.closePath();
        }
        g.fillPath(brush);
      }
      for (var lv = 0; lv < icon.levels.length; lv++) shape(icon.levels[lv], lv % 2 === 0 ? fill : bg);   // nesting levels
      for (var si = 0; si < icon.strokes.length; si++) {   // outlined parts (drawn as strokes in the PDF)
        var st = icon.strokes[si], sp = st.pts;
        var spen = g.newPen(g.PenType.SOLID_COLOR, [0.86, 0.86, 0.86, 1], Math.max(1, st.w * side));
        g.newPath(); g.moveTo(ox + sp[0] * side, oy + sp[1] * side);
        for (var k3 = 2; k3 < sp.length; k3 += 2) g.lineTo(ox + sp[k3] * side, oy + sp[k3 + 1] * side);
        if (st.closed) g.closePath();
        g.strokePath(spen);
      }
      return;
    }
    if (id === "source" && Overcraft_APPICONS[Overcraft_get("source", "VectorCraft")]) {
      try {
        var img = ScriptUI.newImage(Overcraft_APPICONS[Overcraft_get("source", "VectorCraft")]);
        g.drawImage(img, 6, 6, w - 12, h - 12);
        return;
      } catch (e) {}   // falls back to the coloured letters
    }
    if (id === "source") {
      var src = Overcraft_SOURCES[Overcraft_get("source", "VectorCraft")] || Overcraft_SOURCES.VectorCraft;
      g.newPath(); g.rectPath(6, 6, w - 12, h - 12);
      g.fillPath(g.newBrush(g.BrushType.SOLID_COLOR, [src.color[0], src.color[1], src.color[2], 1]));
      var white = g.newPen(g.PenType.SOLID_COLOR, [1, 1, 1, 1], 1);
      var f = ScriptUI.newFont("Helvetica", "BOLD", 17);
      var m = g.measureString(src.label, f);
      g.drawString(src.label, white, cx - m[0] / 2, cy - m[1] / 2, f);
    } else if (id === "split") {
      box(cx - 12, cy - 12, 10, 10); box(cx + 2, cy - 12, 10, 10); box(cx - 12, cy + 2, 10, 10); box(cx + 2, cy + 2, 10, 10);
    } else if (id === "pushvc") {   // an arrow going up out of a baseline: back to the design app
      line([[cx - 13, cy + 12], [cx + 13, cy + 12]]);
      line([[cx, cy + 6], [cx, cy - 13]]); line([[cx - 7, cy - 6], [cx, cy - 13], [cx + 7, cy - 6]]);
    } else if (id === "newdoc") {   // a page with a plus
      line([[cx - 10, cy - 13], [cx + 4, cy - 13], [cx + 10, cy - 7], [cx + 10, cy + 13], [cx - 10, cy + 13], [cx - 10, cy - 13]]);
      line([[cx, cy - 4], [cx, cy + 6]]); line([[cx - 5, cy + 1], [cx + 5, cy + 1]]);
    } else if (id === "precomp") {   // dashed frame around two shapes
      var dp = g.newPen(g.PenType.SOLID_COLOR, [0.86, 0.86, 0.86, 1], 1.5);
      for (var d = 0; d < 28; d += 6) {
        g.newPath(); g.moveTo(cx - 14 + d, cy - 14); g.lineTo(cx - 14 + Math.min(d + 3, 28), cy - 14); g.strokePath(dp);
        g.newPath(); g.moveTo(cx - 14 + d, cy + 14); g.lineTo(cx - 14 + Math.min(d + 3, 28), cy + 14); g.strokePath(dp);
        g.newPath(); g.moveTo(cx - 14, cy - 14 + d); g.lineTo(cx - 14, cy - 14 + Math.min(d + 3, 28)); g.strokePath(dp);
        g.newPath(); g.moveTo(cx + 14, cy - 14 + d); g.lineTo(cx + 14, cy - 14 + Math.min(d + 3, 28)); g.strokePath(dp);
      }
      g.newPath(); g.rectPath(cx - 9, cy - 9, 9, 9); g.fillPath(fill);
      g.newPath(); g.ellipsePath(cx + 1, cy + 1, 9, 9); g.fillPath(fill);
    } else if (id === "combine") {
      g.newPath(); g.rectPath(cx - 12, cy - 12, 14, 14); g.rectPath(cx - 2, cy - 2, 14, 14); g.fillPath(fill);
    } else if (id === "rasterize") {
      for (var r = 0; r < 3; r++) for (var c = 0; c < 3; c++) if ((r + c) % 2 === 0) { g.newPath(); g.rectPath(cx - 12 + c * 8, cy - 12 + r * 8, 8, 8); g.fillPath(fill); }
    } else if (id === "newcomp") {
      box(cx - 14, cy - 10, 28, 20); line([[cx, cy - 5], [cx, cy + 5]]); line([[cx - 5, cy], [cx + 5, cy]]);
    } else if (id === "importdoc") {
      line([[cx - 9, cy - 13], [cx + 4, cy - 13], [cx + 9, cy - 8], [cx + 9, cy + 13], [cx - 9, cy + 13], [cx - 9, cy - 13]]);
      line([[cx, cy - 5], [cx, cy + 6]]); line([[cx - 4, cy + 2], [cx, cy + 6], [cx + 4, cy + 2]]);
    } else if (id === "swatches") {
      var cols = [[1, 0.35, 0.35, 1], [1, 0.82, 0.25, 1], [0.25, 0.75, 1, 1]];
      for (var k = 0; k < 3; k++) { g.newPath(); g.rectPath(cx - 13 + k * 9, cy - 9, 7, 18); g.fillPath(g.newBrush(g.BrushType.SOLID_COLOR, cols[k])); }
    } else if (id === "guides") {
      var blue = g.newPen(g.PenType.SOLID_COLOR, [0.25, 0.75, 1, 1], 2);
      g.newPath(); g.moveTo(cx - 5, cy - 14); g.lineTo(cx - 5, cy + 14); g.moveTo(cx - 14, cy - 3); g.lineTo(cx + 14, cy - 3); g.strokePath(blue);
      box(cx, cy + 2, 10, 8);
    } else if (id === "update") {
      line([[cx - 10, cy - 2], [cx - 6, cy - 9], [cx + 3, cy - 11], [cx + 10, cy - 5]]); line([[cx + 10, cy - 12], [cx + 10, cy - 5], [cx + 3, cy - 5]]);
      line([[cx + 10, cy + 2], [cx + 6, cy + 9], [cx - 3, cy + 11], [cx - 10, cy + 5]]); line([[cx - 10, cy + 12], [cx - 10, cy + 5], [cx - 3, cy + 5]]);
    } else if (id === "setup") {
      line([[cx - 7, cy + 10], [cx - 7, cy - 2], [cx - 4, cy - 7], [cx, cy - 2], [cx, cy + 3], [cx + 4, cy + 8], [cx + 7, cy + 3], [cx + 7, cy - 10]]);
      line([[cx - 11, cy + 6], [cx - 7, cy + 12], [cx - 3, cy + 6]]); line([[cx + 3, cy - 6], [cx + 7, cy - 12], [cx + 11, cy - 6]]);
    }
  };
}

function Overcraft_tile(parent, id, tip, action, menu) {
  var b = parent.add("button", undefined, "", { name: id });
  b.preferredSize = [52, 52];
  b.helpTip = tip;
  b.overcraftHover = false;
  var draw = Overcraft_draw(id);
  b.onDraw = menu ? function () {   // the icon, then a small corner triangle: this button has a menu
    draw.call(this);
    var g = this.graphics, w = this.size[0], h = this.size[1];
    g.newPath(); g.moveTo(w - 3, h - 10); g.lineTo(w - 3, h - 3); g.lineTo(w - 10, h - 3); g.closePath();
    g.fillPath(g.newBrush(g.BrushType.SOLID_COLOR, [0.86, 0.86, 0.86, 1]));
  } : draw;
  b.addEventListener("mouseover", function () { b.overcraftHover = true; });
  b.addEventListener("mouseout", function () { b.overcraftHover = false; });
  b.overcraftCorner = false;
  if (menu) b.addEventListener("mousedown", function (e) {
    b.overcraftCorner = e.clientX > b.size[0] - 16 && e.clientY > b.size[1] - 16;
  });
  b.onClick = function () {
    var alt = false;
    try { alt = ScriptUI.environment.keyboardState.altKey; } catch (e) {}
    if (menu && (b.overcraftCorner || alt)) Overcraft_menu(); else Overcraft_run(action);
    b.overcraftCorner = false;
  };
  return b;
}

// The Transfer menu: a small window listing the transfer methods.
function Overcraft_menu() {
  var w = new Window("dialog", "Transférer");
  w.orientation = "column"; w.alignChildren = ["fill", "top"]; w.margins = 8; w.spacing = 4;
  var choice = null;
  for (var i = 0; i < Overcraft_TRANSFER.length; i++) (function (item) {
    var b = w.add("button", undefined, item.label);
    b.preferredSize = [220, 28];
    b.onClick = function () { choice = item.id; w.close(); };
  })(Overcraft_TRANSFER[i]);
  w.add("button", undefined, "Annuler", { name: "cancel" });
  w.show();
  if (choice) Overcraft_run(choice);
}

// Small line icons (22 px box at x, y) for the GROUPS rows.
function Overcraft_groupIcon(g, id, x, y, pen) {
  function seg(pts) { g.newPath(); g.moveTo(x + pts[0][0], y + pts[0][1]); for (var i = 1; i < pts.length; i++) g.lineTo(x + pts[i][0], y + pts[i][1]); g.strokePath(pen); }
  function rect(rx, ry, rw, rh) { seg([[rx, ry], [rx + rw, ry], [rx + rw, ry + rh], [rx, ry + rh], [rx, ry]]); }
  if (id === "precomp") {        // two shapes going into a frame
    rect(2, 2, 18, 18); rect(6, 6, 6, 6); g.newPath(); g.ellipsePath(x + 10, y + 10, 6, 6); g.strokePath(pen);
  } else if (id === "decomp") {  // a frame opened, shapes coming out
    seg([[8, 2], [2, 2], [2, 20], [8, 20]]); seg([[14, 2], [20, 2], [20, 20], [14, 20]]);
    seg([[7, 11], [15, 11]]); seg([[12, 8], [15, 11], [12, 14]]);
  } else if (id === "toggle") {  // a half-filled circle: visible / hidden
    g.newPath(); g.ellipsePath(x + 3, y + 3, 16, 16); g.strokePath(pen);
    g.newPath(); g.moveTo(x + 11, y + 3); g.lineTo(x + 11, y + 19); g.lineTo(x + 5, y + 16); g.lineTo(x + 3, y + 11); g.lineTo(x + 5, y + 6); g.closePath();
    g.fillPath(g.newBrush(g.BrushType.SOLID_COLOR, [0.86, 0.86, 0.86, 1]));
  } else if (id === "delete") {  // a cross in a frame
    rect(2, 2, 18, 18); seg([[7, 7], [15, 15]]); seg([[15, 7], [7, 15]]);
  }
}

// A full-width row button: icon, then label (GROUPS section).
function Overcraft_row(parent, item) {
  var b = parent.add("button", undefined, "", { name: item.id });
  b.preferredSize = [-1, 38];
  b.minimumSize = [80, 38];
  b.alignment = ["fill", "top"];
  b.helpTip = item.tip;
  b.overcraftHover = false;
  b.onDraw = function () {
    var g = this.graphics, w = this.size[0], h = this.size[1];
    g.newPath(); g.rectPath(0, 0, w, h);
    g.fillPath(g.newBrush(g.BrushType.SOLID_COLOR, this.overcraftHover ? [0.27, 0.27, 0.27, 1] : [0.19, 0.19, 0.19, 1]));
    var pen = g.newPen(g.PenType.SOLID_COLOR, [0.86, 0.86, 0.86, 1], 1.5);
    Overcraft_groupIcon(g, item.id, 12, (h - 22) / 2, pen);
    var f = ScriptUI.newFont("Helvetica", "REGULAR", 14);
    g.drawString(item.label, g.newPen(g.PenType.SOLID_COLOR, [0.88, 0.88, 0.88, 1], 1), 46, (h - 16) / 2, f);
  };
  b.addEventListener("mouseover", function () { b.overcraftHover = true; });
  b.addEventListener("mouseout", function () { b.overcraftHover = false; });
  b.onClick = function () { Overcraft_run(item.id); };
  return b;
}

// Scrolling: the panel is exactly as wide as the tab (it never moves sideways) and exactly as
// tall as its content. When the content is taller than the tab, EffectCraft scrolls it
// vertically, with its own scroll bar and the mouse wheel; when it is shorter, nothing moves.
// The panel has no margin of its own: EffectCraft already pads the tab, and a margin here
// would let the content slide by that much.
function Overcraft_fit(ui) {
  var view = Overcraft_view(), kids = ui.children, i;
  for (i = 0; i < kids.length; i++) {   // older versions hid what didn't fit: show it again
    var k = kids[i];
    if (k.overcraftClip) {
      k.overcraftClip = false;
      k.visible = !k.overcraftCollapsed;
      k.maximumSize = k.overcraftCollapsed ? [10000, 0] : [10000, 10000];
    }
  }
  ui.layout.layout(true);
  var bottom = 0;
  for (i = 0; i < kids.length; i++) {
    var c = kids[i];
    if (c.visible && c.size[1] > 0) bottom = Math.max(bottom, c.location[1] + c.size[1]);
  }
  var h = Math.ceil(bottom) + 2;
  // Room is always kept for the vertical scroll bar (EffectCraft doesn't say when it shows),
  // so the content is never wider than the tab, with or without it.
  var w = view ? view[0] - Overcraft_SLACK - Overcraft_SCROLLBAR : ui.size[0];
  var size = [w, h];
  Overcraft_lastSet = size;
  try { ui.size = size; ui.preferredSize = size; } catch (e) {}
}
var Overcraft_lastSet = null;   // the size Overcraft gave the panel (its own resize, not the tab's)

// The tab's size. EffectCraft only gives it when the tab is resized (onResize), so it is kept
// in the settings for the next time the panel opens.
var Overcraft_viewSize = null;
var Overcraft_SCROLLBAR = 16;   // px: EffectCraft's vertical scroll bar
var Overcraft_SLACK = 6;   // px kept free so a rounding never makes the tab scroll
function Overcraft_view() {
  if (Overcraft_viewSize) return Overcraft_viewSize;
  var v = Overcraft_parse(Overcraft_get("view", ""));
  if (v && v[0] > 0 && v[1] > 0) Overcraft_viewSize = v;
  return Overcraft_viewSize;
}
function Overcraft_setView(size) {
  if (!(size[0] > 0 && size[1] > 0)) return;
  Overcraft_viewSize = [Math.round(size[0]), Math.round(size[1])];
  Overcraft_set("view", JSON.stringify(Overcraft_viewSize));
}

// A section header like "GROUPS  >": spaced capitals, chevron on the right; a click folds the body.
function Overcraft_section(ui, key, title, openByDefault) {
  var head = ui.add("button", undefined, "", { name: "head_" + key });
  head.preferredSize = [-1, 30];
  head.minimumSize = [80, 30];
  head.alignment = ["fill", "top"];
  var body = ui.add("group");
  body.orientation = "column"; body.alignChildren = ["fill", "top"]; body.spacing = 6;
  var open = Overcraft_get("open_" + key, openByDefault ? "1" : "0") === "1";
  head.onDraw = function () {
    var g = this.graphics, w = this.size[0], h = this.size[1];
    g.newPath(); g.rectPath(0, 0, w, h);
    g.fillPath(g.newBrush(g.BrushType.SOLID_COLOR, [0.16, 0.16, 0.16, 1]));
    var pen = g.newPen(g.PenType.SOLID_COLOR, [0.80, 0.80, 0.80, 1], 1);
    var f = ScriptUI.newFont("Helvetica", "BOLD", 12);
    var x = 4;
    for (var i = 0; i < title.length; i++) {   // letter-spaced title
      g.drawString(title.charAt(i), pen, x, (h - 14) / 2, f);
      x += g.measureString(title.charAt(i), f)[0] + 3;
    }
    var cp = g.newPen(g.PenType.SOLID_COLOR, [0.80, 0.80, 0.80, 1], 2);
    var cx = w - 14, cy = h / 2;
    g.newPath();
    if (open) { g.moveTo(cx - 5, cy - 3); g.lineTo(cx, cy + 2); g.lineTo(cx + 5, cy - 3); }
    else { g.moveTo(cx - 2, cy - 6); g.lineTo(cx + 3, cy); g.lineTo(cx - 2, cy + 6); }
    g.strokePath(cp);
  };
  function apply() {
    body.overcraftCollapsed = !open;
    body.overcraftClip = false;
    body.visible = open;
    body.maximumSize = open ? [10000, 10000] : [10000, 0];
  }
  head.onClick = function () {
    open = !open;
    Overcraft_set("open_" + key, open ? "1" : "0");
    apply();
    Overcraft_fit(ui);
    head.notify("onDraw");
  };
  apply();
  return body;
}

(function (thisObj) {
  var ui = thisObj instanceof Panel ? thisObj : new Window("palette", "Overcraft", undefined, { resizeable: true });
  ui.orientation = "column";
  ui.alignChildren = ["fill", "top"];
  ui.margins = 0;   // EffectCraft adds its own padding: a margin here makes the tab scroll by that much
  ui.spacing = 8;

  // Top rows: the source app (import), then Overlord's buttons in its order. As many per row
  // as the panel's width holds (rebuilt when the panel is resized).
  var tops = [{ id: "source", tip: "Importer la sélection de l'app de dessin utilisée en dernier", action: "push" }];
  for (var i = 0; i < Overcraft_TOP.length; i++) tops.push({ id: Overcraft_TOP[i].id, tip: Overcraft_TOP[i].tip, action: Overcraft_TOP[i].id, menu: Overcraft_TOP[i].menu });
  var grid = ui.add("group");
  grid.orientation = "column"; grid.spacing = 4; grid.alignChildren = ["left", "top"]; grid.alignment = ["fill", "top"];
  var columns = 0;
  function buildGrid(cols) {
    if (cols === columns) return false;
    columns = cols;
    while (grid.children.length) grid.remove(grid.children[0]);
    var row = null;
    for (var ti = 0; ti < tops.length; ti++) {
      if (ti % cols === 0) { row = grid.add("group"); row.orientation = "row"; row.spacing = 4; row.alignment = ["left", "top"]; }
      Overcraft_tile(row, tops[ti].id, tops[ti].tip, tops[ti].action, tops[ti].menu);
    }
    return true;
  }
  function colsFor(width) { return Math.max(1, Math.min(tops.length, Math.floor((width + 4) / 56))); }
  buildGrid(colsFor(ui.size && ui.size[0] > 0 ? ui.size[0] : 300));

  // GROUPS: layer groups in EffectCraft (precompose, decompose, show / hide, delete).
  var groups = Overcraft_section(ui, "groups", "GROUPS", false);
  for (var gi = 0; gi < Overcraft_GROUPS.length; gi++) Overcraft_row(groups, Overcraft_GROUPS[gi]);

  // SYSTÈME: placement, image folder, Setup and Help.
  var sys = Overcraft_section(ui, "system", "SYSTÈME", true);
  ui.centerBox = sys.add("checkbox", undefined, "Centrer dans la composition", { name: "center" });
  sys.add("statictext", undefined, "Dossier des images");
  var frow = sys.add("group");
  frow.orientation = "row"; frow.alignChildren = ["left", "center"]; frow.spacing = 8; frow.alignment = ["fill", "top"];
  ui.relBox = frow.add("checkbox", undefined, "Relatif", { name: "relative" });
  ui.relBox.helpTip = "Coché : chemin à côté du projet EffectCraft. Décoché : chemin absolu.";
  ui.folder = frow.add("edittext", undefined, "./Overcraft", { name: "folder" });
  ui.folder.alignment = ["fill", "center"];
  ui.folder.preferredSize = [-1, 24];
  ui.folder.minimumSize = [50, 24];
  var srow = sys.add("group");
  srow.orientation = "row"; srow.alignChildren = ["left", "center"]; srow.spacing = 8; srow.alignment = ["fill", "top"];
  srow.add("statictext", undefined, "Échelle d'export");
  ui.scale = srow.add("edittext", undefined, "2.00", { name: "scale" });
  ui.scale.preferredSize = [60, 24];
  ui.scale.minimumSize = [40, 24];
  ui.scale.helpTip = "Rastériser : l'image est faite à cette échelle, puis affichée à sa taille.";
  var brow = sys.add("group");
  brow.orientation = "row"; brow.spacing = 8; brow.alignChildren = ["fill", "center"]; brow.alignment = ["fill", "top"];
  var bSetup = brow.add("button", undefined, "Setup");
  var bHelp = brow.add("button", undefined, "Aide");
  bSetup.preferredSize = bHelp.preferredSize = [-1, 30];
  bSetup.minimumSize = bHelp.minimumSize = [40, 30];
  bSetup.onClick = function () { Overcraft_run("setup"); };
  bHelp.onClick = function () { Overcraft_run("help"); };

  Overcraft_ui = ui;
  Overcraft_showOptions(Overcraft_parse(Overcraft_get("options", "")) || {});
  ui.centerBox.onClick = ui.relBox.onClick = Overcraft_saveOptions;
  ui.folder.onChange = Overcraft_saveOptions;
  ui.scale.onChange = function () { var v = parseFloat(ui.scale.text); ui.scale.text = (v > 0 ? v : 2).toFixed(2); Overcraft_saveOptions(); };

  // Footer: status, connection, version.
  // The status line is drawn (two lines at most, cut with "…"): a long message never makes the
  // panel wider than the tab. Its text lives in a hidden field Overcraft can set ("status").
  ui.status = ui.add("statictext", undefined, "Sélectionne dans ton app de dessin, puis clique.", { name: "status" });
  ui.status.visible = false;
  ui.status.maximumSize = [0, 0];
  var statusView = ui.add("button", undefined, "", { name: "statusView" });
  statusView.preferredSize = [-1, 34];
  statusView.minimumSize = [40, 34];
  statusView.onDraw = function () {
    var g = this.graphics, w = this.size[0], h = this.size[1];
    g.newPath(); g.rectPath(0, 0, w, h);
    g.fillPath(g.newBrush(g.BrushType.SOLID_COLOR, [0.16, 0.16, 0.16, 1]));
    var f = ScriptUI.newFont("Helvetica", "REGULAR", 12), pen = g.newPen(g.PenType.SOLID_COLOR, [0.80, 0.80, 0.80, 1], 1);
    var words = String(ui.status.text || "").split(" "), lines = [""], k = 0;
    for (var i = 0; i < words.length; i++) {
      var t = lines[k] ? lines[k] + " " + words[i] : words[i];
      if (g.measureString(t, f)[0] <= w || !lines[k]) { lines[k] = t; continue; }
      if (k === 1) { lines[1] = t; break; }
      lines[++k] = words[i];
    }
    for (var n = 0; n < lines.length; n++) {
      var line = lines[n];
      if (g.measureString(line, f)[0] > w || (n === 1 && i < words.length)) {
        while (line.length > 1 && g.measureString(line + "…", f)[0] > w) line = line.substring(0, line.length - 1);
        line += "…";
      }
      g.drawString(line, pen, 0, n * 16, f);
    }
  };
  ui.link = ui.add("statictext", undefined, "○ Overcraft n'est pas lancé", { name: "link" });
  ui.add("statictext", undefined, "Overcraft - " + Overcraft_VERSION);

  Overcraft_ui = ui;
  Overcraft_poll();
  var task = app.scheduleTask("if (typeof Overcraft_poll === \"function\") Overcraft_poll();", 300, true);
  ui.onClose = function () { app.cancelTask(task); Overcraft_ui = null; };

  ui.minimumSize = [240, 200];   // below this the option rows can't fit
  // Responsive and fixed: the content always fits the panel's width (no scrolling or drift).
  var busy = false;
  ui.onResizing = ui.onResize = function () {
    if (busy) return;
    busy = true;
    try {
      var ls = Overcraft_lastSet, own = ls && Math.abs(this.size[0] - ls[0]) < 1 && Math.abs(this.size[1] - ls[1]) < 1;
      if (own) { busy = false; return; }   // the echo of Overcraft's own sizing, not the tab
      Overcraft_setView(this.size);   // EffectCraft's size for the tab, before any layout
      buildGrid(colsFor(this.size[0] - Overcraft_SLACK - Overcraft_SCROLLBAR));
      Overcraft_fit(this);
    } catch (e) {}
    busy = false;
  };

  if (ui instanceof Window) { ui.center(); ui.show(); } else {
    var v0 = Overcraft_view();
    buildGrid(colsFor(v0 ? v0[0] - Overcraft_SLACK - Overcraft_SCROLLBAR : 300));
    Overcraft_fit(ui);
  }
})(this);
