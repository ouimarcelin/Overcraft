// Overcraft 1.1.0 panel (EffectCraft side): Overcraft 1.0's panel, now driving the engine
// (engine.js, joined before this file by build.sh) directly: no Overcraft app in between.
// Window > Overcraft 1.1.0 > Overcraft.jsx (dockable ScriptUI panel): a grid of square buttons.
// The first one imports VectorCraft's selection; the others run Overcraft's actions. Icons are
// Overcraft's own line drawings, drawn with ScriptUIGraphics (no image files).


var Overcraft_SECTION = OC11_SECTION;   // shared with the engine (options, status, link)
var Overcraft_ui = null;
var Overcraft_lastStatus = "";

// Top sections, text buttons as in VectorCraft's panel: only what needs EffectCraft's selection.
// The transfers from VectorCraft (Transfer and its variants, Swatches) are in VectorCraft's own
// panel, where the selection is made; FigCraft, DesignCraft and PhotoCraft have their own plug-ins.
var Overcraft_TOP = [
  { key: "tovc", title: "TO VECTORCRAFT", items: [
    { id: "pushvc", label: "Send shapes", tip: "The selected shape layers, to VectorCraft" },
    { id: "newdoc", label: "New doc", tip: "New VectorCraft document the size of the comp" }
  ] },
  { key: "fromvc", title: "FROM VECTORCRAFT", items: [
    { id: "update", label: "Update", tip: "The shape selected in VectorCraft, onto the properties selected here (path, color, size, stroke)" }
  ] }
];

// GROUPS section: EffectCraft-only actions on layer groups (a layer and its children).
var Overcraft_GROUPS = [
  { id: "precomp", label: "Precompose", tip: "Precompose the selection into a comp its size" },
  { id: "decomp", label: "Decompose", tip: "Put the selected precomp's layers back into the comp" },
  { id: "toggle", label: "Show / hide", tip: "Show or hide the selected layers and their children" },
  { id: "delete", label: "Delete", tip: "Delete the selected layers and their children" }
];
var Overcraft_VERSION = "@@VERSION@@";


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
  if (!(comp instanceof CompItem)) return { ok: false, msg: Overcraft_openComp() };
  var sel = comp.selectedLayers;
  if (!sel.length) return { ok: false, msg: "Select layers in the composition." };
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
  if (x0 === Infinity) return { ok: false, msg: "Cannot measure the selection." };
  x0 = Math.floor(x0); y0 = Math.floor(y0);
  var w = Math.max(1, Math.ceil(x1) - x0), h = Math.max(1, Math.ceil(y1) - y0);
  idx.sort(function (a, b) { return a - b; });
  var top = idx[0];

  app.beginUndoGroup("Overcraft: precompose the selection");
  var name = (sel.length === 1 ? sel[0].name : comp.name) + " precomp";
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
  return { ok: true, msg: ("Precomp “" + name + "” created (") + w + "×" + h + ")." };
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
  if (!comp) return { ok: false, msg: Overcraft_openComp() };
  var sel = comp.selectedLayers, pres = [];
  for (var i = 0; i < sel.length; i++) if (sel[i].source instanceof CompItem) pres.push(sel[i]);
  if (!pres.length) return { ok: false, msg: "Select a precomp layer." };
  app.beginUndoGroup("Overcraft: decompose");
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
  return { ok: true, msg: (count + " layer" + (count > 1 ? "s" : "") + " taken out of the precomp.") };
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
  if (!comp) return { ok: false, msg: Overcraft_openComp() };
  if (!comp.selectedLayers.length) return { ok: false, msg: "Select layers." };
  var list = Overcraft_group(comp), show = !comp.selectedLayers[0].enabled;
  app.beginUndoGroup("Overcraft: show / hide");
  for (var i = 0; i < list.length; i++) list[i].enabled = show;
  app.endUndoGroup();
  var n = list.length;
  return { ok: true, msg: (n + " layer" + (n > 1 ? "s " : " ") + (show ? "shown." : "hidden.")) };
}

function Overcraft_delete() {
  var comp = Overcraft_comp();
  if (!comp) return { ok: false, msg: Overcraft_openComp() };
  if (!comp.selectedLayers.length) return { ok: false, msg: "Select layers." };
  var list = Overcraft_group(comp);
  app.beginUndoGroup("Overcraft: delete the group");
  for (var i = list.length - 1; i >= 0; i--) list[i].remove();
  app.endUndoGroup();
  return { ok: true, msg: (list.length + " layer" + (list.length > 1 ? "s deleted." : " deleted.")) };
}

function Overcraft_run(action) {
  var local = { precomp: Overcraft_precompSelection, decomp: Overcraft_decomp, toggle: Overcraft_toggle, "delete": Overcraft_delete };
  if (local[action]) {   // EffectCraft only: runs here, Overcraft not needed
    var r;
    try { r = local[action](); } catch (e) { r = { ok: false, msg: String(e) }; }
    Overcraft_ui.status.text = (r.ok ? "✓ " : "⚠ ") + r.msg;
    return;
  }
  if (action === "help") { Overcraft_help(); return; }
  if (action === "link") { OC11_openVcPanel(); Overcraft_ui.link.text = OC11_link(true); return; }
  if (action !== "newcomp" && action !== "newdoc" && !(app.project.activeItem instanceof CompItem)) {
    Overcraft_ui.status.text = Overcraft_openComp();
    return;
  }
  Overcraft_saveOptions();
  OC11_perform(action, false);
  Overcraft_poll();
}

function Overcraft_openComp() { return "Open a composition first."; }

function Overcraft_help() {
  alert("Overcraft " + Overcraft_VERSION + "\n\n" + ("This panel does the work for every app: leave it open.\n" +
        "• VectorCraft: click Connection here to open its Overcraft panel\n" +
        "• FigCraft: main menu ▸ Plugins ▸ Overcraft\n" +
        "• DesignCraft: Overcraft library (Window ▸ Utilities ▸ Library)\n" +
        "• PhotoCraft: Window ▸ Actions, Overcraft set\n" +
        "• Blender: 3D Viewport ▸ N ▸ Overcraft\n\n" +
        "You need:\n" +
        "• EffectCraft ▸ Settings ▸ Scripting & Expressions ▸ “Allow Scripts to Write Files and Access Network”;\n" +
        "• apps restarted after install.sh or install.ps1 (control port).\n\n" +
        "Full guide: “Overcraft 1.1.0 Guide.pdf”, in the package."));
}

// What the engine reported (the watcher task writes it to the script settings). The panel has no
// timer of its own in EffectCraft: this runs on its events (mouse over it, clicks).
function Overcraft_poll() {
  if (!Overcraft_ui) return;
  var opts = Overcraft_parse(String(Overcraft_get("options", "")));
  if (opts && (opts.t || 0) > Overcraft_optionsT + 0.001) Overcraft_showOptions(opts);
  var link = String(Overcraft_get("link", ""));
  if (link && Overcraft_ui.link.text !== link) Overcraft_ui.link.text = link;
  var raw = String(Overcraft_get("status", ""));
  if (raw && raw !== Overcraft_lastStatus) {
    Overcraft_lastStatus = raw;
    Overcraft_ui.status.text = raw;
  }
}

// Text on two lines at most, cut with "…": a long message never widens the panel.
function Overcraft_textDraw(text, color) {
  return function () {
    var g = this.graphics, w = this.size[0], h = this.size[1];
    g.newPath(); g.rectPath(0, 0, w, h);
    g.fillPath(g.newBrush(g.BrushType.SOLID_COLOR, color));
    var f = ScriptUI.newFont("Helvetica", "REGULAR", 12), pen = g.newPen(g.PenType.SOLID_COLOR, [0.80, 0.80, 0.80, 1], 1);
    var words = String(text() || "").split(" "), lines = [""], k = 0;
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
}

// Text buttons packed into rows, as many per row as the panel's width holds (each row fills
// the width). Rebuilt when the panel is resized.
function Overcraft_buttons(parent, items) {
  var box = parent.add("group");
  box.orientation = "column"; box.spacing = 4; box.alignChildren = ["fill", "top"]; box.alignment = ["fill", "top"];
  var built = -1;
  box.overcraftBuild = function (width) {
    var rows = [], row = [], used = 0;
    for (var i = 0; i < items.length; i++) {
      var w = 22 + 6.5 * items[i].label.length;   // the label's width, roughly, plus the button's padding
      if (row.length && used + 4 + w > width) { rows.push(row); row = []; used = 0; }
      used += (row.length ? 4 : 0) + w; row.push(items[i]);
    }
    if (row.length) rows.push(row);
    var key = Math.round(width) + ":" + rows.length;
    if (key === built) return false;
    built = key;
    while (box.children.length) box.remove(box.children[0]);
    for (var r = 0; r < rows.length; r++) {
      var g = box.add("group");
      g.orientation = "row"; g.spacing = 4; g.alignChildren = ["fill", "center"]; g.alignment = ["fill", "top"];
      var bw = Math.floor((width - 4 * (rows[r].length - 1)) / rows[r].length);   // EffectCraft doesn't stretch buttons: the row's width shared out
      for (var k = 0; k < rows[r].length; k++) (function (item) {
        var b = g.add("button", undefined, item.label, { name: item.id });
        b.helpTip = item.tip;
        b.preferredSize = [bw, 28];
        b.minimumSize = [30, 28];
        b.onClick = function () { Overcraft_run(item.id); };
      })(rows[r][k]);
    }
    return true;
  };
  return box;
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
    // The title in one piece: EffectCraft measures single letters wrongly, so a letter-spaced
    // title drawn letter by letter got uneven gaps ("DEPUI S").
    g.drawString(title, pen, 4, (h - 14) / 2, f);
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

if (!OC11_ENGINE_ONLY) (function (thisObj) {
  var ui = thisObj instanceof Panel ? thisObj : new Window("palette", "Overcraft", undefined, { resizeable: true });
  ui.orientation = "column";
  ui.alignChildren = ["fill", "top"];
  ui.margins = 0;   // EffectCraft adds its own padding: a margin here makes the tab scroll by that much
  ui.spacing = 8;

  // Top sections: text buttons (as in VectorCraft's panel).
  var boxes = [];
  for (var si = 0; si < Overcraft_TOP.length; si++) {
    var sec = Overcraft_TOP[si], body = Overcraft_section(ui, sec.key, sec.title, true);
    boxes.push(Overcraft_buttons(body, sec.items));
  }
  function buildGrid(width) {
    var changed = false;
    for (var bi = 0; bi < boxes.length; bi++) if (boxes[bi].overcraftBuild(width)) changed = true;
    return changed;
  }
  buildGrid(ui.size && ui.size[0] > 0 ? ui.size[0] : 300);

  // SYSTÈME: placement (for every app's transfers), image folder, export scale, connection and help.
  var sys = Overcraft_section(ui, "system", "SYSTEM", false);
  ui.centerBox = sys.add("checkbox", undefined, "Center in composition", { name: "center" });
  ui.centerBox.helpTip = "On: what comes from an app is centered in the composition. Off: in its place on the artboard.";
  sys.add("statictext", undefined, "Image folder");
  var frow = sys.add("group");
  frow.orientation = "row"; frow.alignChildren = ["left", "center"]; frow.spacing = 8; frow.alignment = ["fill", "top"];
  ui.relBox = frow.add("checkbox", undefined, "Relative", { name: "relative" });
  ui.relBox.helpTip = "On: path next to the EffectCraft project. Off: absolute path.";
  ui.folder = frow.add("edittext", undefined, "./Overcraft", { name: "folder" });
  ui.folder.alignment = ["fill", "center"];
  ui.folder.preferredSize = [-1, 24];
  ui.folder.minimumSize = [50, 24];
  var srow = sys.add("group");
  srow.orientation = "row"; srow.alignChildren = ["left", "center"]; srow.spacing = 8; srow.alignment = ["fill", "top"];
  srow.add("statictext", undefined, "Export scale");
  ui.scale = srow.add("edittext", undefined, "2.00", { name: "scale" });
  ui.scale.preferredSize = [60, 24];
  ui.scale.minimumSize = [40, 24];
  ui.scale.helpTip = "Rasterize: the image is made at this scale, then shown at its size.";
  var brow = sys.add("group");
  brow.orientation = "row"; brow.spacing = 8; brow.alignChildren = ["fill", "center"]; brow.alignment = ["fill", "top"];
  var bSetup = brow.add("button", undefined, "Connection");
  bSetup.helpTip = "Check the apps' connection (VectorCraft, FigCraft, DesignCraft, PhotoCraft) and open the Overcraft panel in VectorCraft";
  var bHelp = brow.add("button", undefined, "Help");
  bSetup.preferredSize = bHelp.preferredSize = [-1, 30];
  bSetup.minimumSize = bHelp.minimumSize = [40, 30];
  bSetup.onClick = function () { Overcraft_run("link"); };
  bHelp.onClick = function () { Overcraft_run("help"); };

  // GROUPS (closed at first): layer groups in EffectCraft, last (precompose, decompose, show / hide, delete).
  var groups = Overcraft_section(ui, "groups", "GROUPS", false);
  var gbox = Overcraft_buttons(groups, Overcraft_GROUPS);
  boxes.push(gbox);
  gbox.overcraftBuild(ui.size && ui.size[0] > 0 ? ui.size[0] : 300);


  Overcraft_ui = ui;
  Overcraft_showOptions(Overcraft_parse(Overcraft_get("options", "")) || {});
  ui.centerBox.onClick = ui.relBox.onClick = Overcraft_saveOptions;
  ui.folder.onChange = Overcraft_saveOptions;
  ui.scale.onChange = function () { var v = parseFloat(ui.scale.text); ui.scale.text = (v > 0 ? v : 2).toFixed(2); Overcraft_saveOptions(); };

  // Footer: status, connection, version.
  // The status line is drawn (two lines at most, cut with "…"): a long message never makes the
  // panel wider than the tab. Its text lives in a hidden field Overcraft can set ("status").
  ui.status = ui.add("statictext", undefined, "Select in your design app, then click.", { name: "status" });
  ui.status.visible = false;
  ui.status.maximumSize = [0, 0];
  var statusView = ui.add("button", undefined, "", { name: "statusView" });
  statusView.preferredSize = [-1, 34];
  statusView.minimumSize = [40, 34];
  statusView.onDraw = Overcraft_textDraw(function () { return ui.status.text; }, [0.16, 0.16, 0.16, 1]);

  ui.link = ui.add("statictext", undefined, "…", { name: "link" });
  ui.link.visible = false;
  ui.link.maximumSize = [0, 0];
  var linkView = ui.add("button", undefined, "", { name: "linkView" });
  linkView.preferredSize = [-1, 34];
  linkView.minimumSize = [40, 34];
  linkView.onDraw = Overcraft_textDraw(function () { return ui.link.text; }, [0.13, 0.13, 0.13, 1]);
  ui.add("statictext", undefined, "Overcraft - " + Overcraft_VERSION);

  Overcraft_ui = ui;
  OC11_onStatus = function (text) { if (Overcraft_ui) Overcraft_ui.status.text = text; };
  ui.link.text = OC11_link(true);   // every port now: the watcher checks them only every 3 s

  // The watcher: this same file, evaluated in the task context (app.scheduleTask code runs in its
  // own global, not the panel's; $.evalFile doesn't define functions there), reloaded when the
  // panel is (stamp). It reports through the script settings.
  var task = null;
  try { app.cancelTask(Number(Overcraft_get("task", ""))); } catch (e) {}   // a panel opened earlier
  if (OC11_paths) {
    var stamp = JSON.stringify(String(OC11_now()));
    var code = "if (typeof OC11_STAMP === \"undefined\" || OC11_STAMP !== " + stamp + ") {" +
               " OC11_ENGINE_ONLY = true; var f = new File(" + JSON.stringify(OC11_paths.panel) + "); f.open(\"r\"); var src = f.read(); f.close();" +
               " (0, eval)(src); OC11_STAMP = " + stamp + "; }" +
               " OC11_tick();";
    task = app.scheduleTask(code, 300, true);
    Overcraft_set("task", String(task));
  } else {
    ui.status.text = "⚠ " + OC11_noPaths();
  }
  ui.addEventListener("mouseover", Overcraft_poll);
  ui.addEventListener("mousemove", Overcraft_poll);
  ui.onClose = function () { if (task !== null) app.cancelTask(task); Overcraft_ui = null; };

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
      buildGrid(this.size[0] - Overcraft_SLACK - Overcraft_SCROLLBAR);
      Overcraft_fit(this);
    } catch (e) {}
    busy = false;
  };

  if (ui instanceof Window) { ui.center(); ui.show(); } else {
    var v0 = Overcraft_view();
    buildGrid(v0 ? v0[0] - Overcraft_SLACK - Overcraft_SCROLLBAR : 300);
    Overcraft_fit(ui);
  }
})(this);
