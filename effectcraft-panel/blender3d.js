// ------------------------------------------------------------------ Blender → EffectCraft
// The Blender add-on (overcraft_blender, « Envoyer vers EffectCraft ») exports a .glb (meshes,
// materials, animation, cameras, lights) and a .json sidecar, then writes
// <Overcraft>/Blender/request.json: {glb, json, label, seq}. The watcher below picks it up
// and builds the EffectCraft side: a comp, the model layer(s), cameras and lights.

var OC11_lastBlender = null;
var OC11_PX_PER_METRE = 100;   // Model Scale of every model layer, and the factor for positions

function OC11_blenderTick() {
  var path = OC11_paths.overcraft + "/Blender/request.json";
  var text = OC11_read(path);
  if (text === null || text === OC11_lastBlender) return;
  var first = OC11_lastBlender === null;
  OC11_lastBlender = text;
  var req = OC11_parse(text);
  if (!req || !req.json) return;
  if (first && OC11_now() / 1000 - (+req.seq || 0) > 30) return;   // an old request from before EffectCraft started
  OC11_busy = true;
  OC11_status("… Blender: building the scene", null);
  try { OC11_status(OC11_blender3D(req), true); }
  catch (e) { OC11_status(String(e.message || e), false); }
  finally { OC11_busy = false; }
}

// Moves a file into <output folder>/Blender (the project links to it); returns the new path.
function OC11_keepFile(path, folder) {
  var f = new File(path);
  if (!f.exists) return null;
  var dst = folder + "/" + f.name;
  var old = new File(dst);
  if (old.exists) old.remove();
  if (!f.copy(dst)) throw new Error("Cannot copy: " + f.name);
  f.remove();
  return dst;
}

function OC11_blender3D(req) {
  var infoText = OC11_read(req.json);
  if (infoText === null) throw new Error("Blender export not found.");
  var info = OC11_parse(infoText);
  if (!info) throw new Error("Unreadable Blender export description.");
  var folder = OC11_outputFolder() + "/Blender";
  OC11_mkdirs(folder);
  var mainGlb = OC11_keepFile(req.glb, folder);
  var tracks = info.tracks || [];
  for (var i = 0; i < tracks.length; i++) if (tracks[i].glb) tracks[i].glb = OC11_keepFile(tracks[i].glb, folder);
  try { new File(req.json).remove(); } catch (e) {}

  var fps = +info.fps || 25;
  var frames = Math.max(1, (+info.frameEnd || 250) - (+info.frameStart || 1) + 1);
  var file = String(info.file || "Blender").replace(/\.[^.]+$/, "") || "Blender";
  var cameras = info.cameras || [], lights = info.lights || [];

  // 1. The comp: a new one shaped like the Blender scene, or the active one.
  var comp, size = [+info.width || 1920, +info.height || 1080];
  if (info.newComp !== false) {
    var r = app.run("comp.new", { name: file + " (Blender)", width: size[0], height: size[1],
                                  pixelAspect: info.pixelAspect || 1, frameRate: fps, duration: frames / fps,
                                  renderer: "advanced3D", open: true }) || {};
    if (r.comp === undefined || r.comp === null) throw new Error("EffectCraft did not create the composition.");
    comp = r.comp;
  } else {
    var st = app.run("editor.state", {}) || {};
    if (st.active_comp === null || st.active_comp === undefined) throw new Error("No composition open in EffectCraft.");
    comp = st.active_comp;
    var ci = app.run("comp.info", { comp: comp }) || {};
    size = [+ci.width || size[0], +ci.height || size[1]];
  }

  var n = (info.objects || []).length;
  var parts = [(n + " 3D object" + OC11_plural(n, "s"))];
  var count = function (k, word) { if (k) parts.push(k + " " + word + OC11_plural(k, "s")); };
  var CAM = "camera", LIGHT = "light";

  if (info.mode === "keys") {
    var made = OC11_blenderKeys(info, tracks, mainGlb, comp, size, file);
    count(made.cameras.length, CAM); count(made.lights.length, LIGHT);
    parts.push(made.keys ? made.keys + " key" + OC11_plural(made.keys, "s") : "no keys (scene without animation)");
    var msg = "Blender → EffectCraft" + ": " + parts.join(", ") + ".";
    if (info.deforming && info.deforming.length) msg += " Inner animation kept for: " + info.deforming.join(", ") + ".";
    return msg;
  }
  if (!mainGlb) throw new Error("Blender export not found.");

  // 2. The model layer (switches a Classic 3D comp to Advanced 3D).
  var m = app.run("layer.newModel", { path: mainGlb, name: file }) || {};
  if (m.layer === undefined || m.layer === null) throw new Error("EffectCraft could not read the 3D model.");

  // 3. Cameras and lights from the file, back under their Blender names.
  var made3 = [];
  var add = function (cmd, kind) {
    try {
      var ids = (app.run(cmd, { comp: comp, layers: [m.layer] }) || {}).layers || [];
      for (var k = 0; k < ids.length; k++) made3.push({ id: ids[k], kind: kind });
    } catch (e) {}
  };
  if (cameras.length) add("camera.fromModel", "camera");
  if (lights.length) add("light.fromModel", "light");
  var layers = (app.run("comp.info", { comp: comp }) || {}).layers || [];
  var nameOf = function (id) {
    for (var k = 0; k < layers.length; k++) if (String(layers[k].id) === String(id)) return layers[k].name;
    return null;
  };
  var shadows = false, cams = 0, lits = 0;
  for (var j = 0; j < made3.length; j++) {
    var it = made3[j], pool = it.kind === "camera" ? cameras : lights, nm = nameOf(it.id), src = null;
    if (it.kind === "camera") cams++; else lits++;
    for (var q = 0; q < pool.length; q++) if (pool[q].data === nm) { src = pool[q]; break; }
    if (!src) continue;
    try {
      if (src.name) app.run("layer.rename", { layer: it.id, name: src.name });
      if (it.kind === "light") {
        app.run("prop.set", { layer: it.id, path: "lightOptions/intensity", value: OC11_lightIntensity(src) });
        if (src.color) app.run("prop.set", { layer: it.id, path: "lightOptions/color", value: [src.color[0], src.color[1], src.color[2], 1] });
        if (src.shadow !== false) { app.run("layer.lightSettings", { layer: it.id, castsShadows: true }); shadows = true; }
      } else if (src.dof === true) {
        app.run("layer.cameraSettings", { layer: it.id, dof: true, fStop: src.fStop || 2.8 });
      }
    } catch (e) {}
  }
  // Blender objects cast and receive shadows; EffectCraft model layers don't by default.
  if (shadows) { try { app.run("material.set", { layers: [m.layer], castsShadows: "on", acceptsShadows: "on" }); } catch (e) {} }
  count(cams, CAM); count(lits, LIGHT);
  return "Blender → EffectCraft" + ": " + parts.join(", ") + ".";
}

// A sun of 3 (Blender's default) reads like a 100 % parallel light; point, spot and area
// power (W) divided by 10.
function OC11_lightIntensity(l) {
  var e = +l.energy || 1;
  return l.type === "SUN" ? e * 100 / 3 : e / 10;
}

// The project item of a file (imported now, or before: EffectCraft doesn't import a file twice).
function OC11_importItem(path) {
  var r = app.run("file.import", { paths: [path] }) || {};
  if (r.items && r.items.length) return r.items[0];
  for (var i = 1; i <= app.project.numItems; i++) {
    var it = app.project.item(i);
    try { if (it.file && String(it.file.fsName).replace(/\\/g, "/") === String(path).replace(/\\/g, "/")) return it.id; } catch (e) {}
  }
  throw new Error("EffectCraft could not read the 3D model " + String(path).split("/").pop() + ".");
}

// « Clés d'animation »: each moving object is its own model layer whose keys are the Blender
// keys (keys3d.py did the axis and angle work); cameras and lights are made here, with keys.
// tracks: [{kind, name, props: {pos|rot|scale|lens|energy|color: [{t, v, in, out, speed…}]}}].
function OC11_blenderKeys(info, tracks, mainGlb, compId, size, name) {
  var items = [];
  var mainItem = mainGlb ? OC11_importItem(mainGlb) : null;
  for (var i = 0; i < tracks.length; i++) if (tracks[i].glb) items.push(OC11_importItem(tracks[i].glb));

  var c = app.project.itemByID(compId), s = OC11_PX_PER_METRE, O = [size[0] / 2, size[1] / 2, 0];
  var out = { models: [], cameras: [], lights: [], keys: 0 };
  var KIT = { linear: KeyframeInterpolationType.LINEAR, bezier: KeyframeInterpolationType.BEZIER,
              hold: KeyframeInterpolationType.HOLD };
  function setModel(L) {
    L.threeDLayer = true;
    L.property("geometryOptions").property("unitScale").setValue(s);
    L.property("ADBE Transform Group").property("ADBE Anchor Point").setValue([0, 0, 0]);
    out.models.push(L.id);
  }
  function keysOn(p, keys, val, spd, dims, easeOK) {
    if (keys.length === 1 && keys[0].still) { p.setValue(val(keys[0].v)); return; }
    var times = [], vals = [], i, d;
    for (i = 0; i < keys.length; i++) { times.push(keys[i].t); vals.push(val(keys[i].v)); }
    p.setValuesAtTimes(times, vals);
    for (i = 0; i < keys.length; i++) {
      var k = keys[i], idx = p.nearestKeyIndex(k.t);
      var inT = easeOK ? k["in"] : (k["in"] === "bezier" ? "linear" : k["in"]);
      var outT = easeOK ? k.out : (k.out === "bezier" ? "linear" : k.out);
      p.setInterpolationTypeAtKey(idx, KIT[inT], KIT[outT]);
      if (inT === "bezier" || outT === "bezier") {
        var si = k.speedIn ? spd(k.speedIn) : null, so = k.speedOut ? spd(k.speedOut) : null, ei = [], eo = [];
        for (d = 0; d < dims; d++) {
          ei.push(new KeyframeEase(inT === "bezier" && si ? si[d] : 0, inT === "bezier" ? k.infIn : 33.33));
          eo.push(new KeyframeEase(outT === "bezier" && so ? so[d] : 0, outT === "bezier" ? k.infOut : 33.33));
        }
        p.setTemporalEaseAtKey(idx, ei, eo);
      }
    }
    out.keys += keys.length;
  }
  function scalar(d, f) { return function (v) { return f(v[d]); }; }
  function scalarSpeed(d, f) { return function (sp) { return [f(sp[d])]; }; }
  function same(x) { return x; }
  function transform(L, P) {
    var T = L.property("ADBE Transform Group"), d;
    if (P.pos) {
      var pos = T.property("ADBE Position");
      if (P.pos.length > 1 || !P.pos[0].still) {
        pos.dimensionsSeparated = true;
        for (d = 0; d < 3; d++) (function (d) {
          keysOn(T.property("ADBE Position_" + d), P.pos, scalar(d, function (x) { return O[d] + s * x; }),
                 scalarSpeed(d, function (x) { return s * x; }), 1, true);
        })(d);
      } else {
        var v = P.pos[0].v; pos.setValue([O[0] + s * v[0], O[1] + s * v[1], O[2] + s * v[2]]);
      }
    }
    if (P.rot) {
      T.property("ADBE Orientation").setValue([0, 0, 0]);
      var names = ["ADBE Rotate X", "ADBE Rotate Y", "ADBE Rotate Z"];
      for (d = 0; d < 3; d++) keysOn(T.property(names[d]), P.rot, scalar(d, same), scalarSpeed(d, same), 1, true);
    }
    if (P.scale) keysOn(T.property("ADBE Scale"), P.scale, same, same, 3, true);
  }

  app.beginUndoGroup("Overcraft: Blender scene");
  try {
    if (mainItem !== null) { var M = c.layers.add(app.project.itemByID(mainItem)); M.name = name; setModel(M); }
    var mi = 0;
    for (var t = 0; t < tracks.length; t++) {
      var tr = tracks[t], P = tr.props || {}, L;
      if (tr.kind === "mesh") {
        L = c.layers.add(app.project.itemByID(items[mi++])); L.name = tr.name; setModel(L);
      } else if (tr.kind === "camera") {
        L = c.layers.addCamera(tr.name, [O[0], O[1]]);
        L.autoOrient = AutoOrientType.NO_AUTO_ORIENT;
        var span = tr.fit === "VERTICAL" ? size[1] : size[0];
        if (P.lens) (function (tr, span) {
          keysOn(L.property("ADBE Camera Options Group").property("ADBE Camera Zoom"), P.lens,
                 function (v) { return v[0] / tr.sensor * span; }, function (sp) { return [sp[0] / tr.sensor * span]; }, 1, true);
        })(tr, span);
        out.cameras.push({ id: L.id, dof: tr.dof, fStop: tr.fStop });
      } else {
        L = c.layers.addLight(tr.name, [O[0], O[1]]);
        L.lightType = { SUN: LightType.PARALLEL, POINT: LightType.POINT, SPOT: LightType.SPOT, AREA: LightType.SPOT }[tr.type] || LightType.POINT;
        L.autoOrient = AutoOrientType.NO_AUTO_ORIENT;
        var LO = L.property("ADBE Light Options Group"), k = tr.type === "SUN" ? 100 / 3 : 0.1;
        if (P.energy) (function (k) {
          keysOn(LO.property("ADBE Light Intensity"), P.energy, function (v) { return v[0] * k; }, function (sp) { return [sp[0] * k]; }, 1, true);
        })(k);
        if (P.color) keysOn(LO.property("ADBE Light Color"), P.color, function (v) { return [v[0], v[1], v[2], 1]; }, same, 4, false);
        var li = { id: L.id, shadow: tr.shadow };
        if (tr.type === "SPOT") { li.cone = tr.cone; li.feather = tr.feather; }
        out.lights.push(li);
      }
      transform(L, P);
    }
  } finally {
    app.endUndoGroup();
  }

  // What ExtendScript can't reach is set with the app's own commands.
  try { if (out.models.length) app.run("material.set", { layers: out.models, castsShadows: "on", acceptsShadows: "on" }); } catch (e) {}
  for (var l = 0; l < out.lights.length; l++) {
    var p = { layer: out.lights[l].id, castsShadows: out.lights[l].shadow !== false };
    if (out.lights[l].cone !== undefined) p.coneAngle = out.lights[l].cone;
    if (out.lights[l].feather !== undefined) p.coneFeather = out.lights[l].feather;
    try { app.run("layer.lightSettings", p); } catch (e) {}
  }
  for (var cc = 0; cc < out.cameras.length; cc++) {
    if (out.cameras[cc].dof === true) {
      try { app.run("layer.cameraSettings", { layer: out.cameras[cc].id, dof: true, fStop: out.cameras[cc].fStop || 2.8 }); } catch (e) {}
    }
  }
  return out;
}
