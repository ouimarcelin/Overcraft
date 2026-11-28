(function (D) {
  var c = app.project.itemByID(D.comp), s = D.s, O = D.origin, nKeys = 0;
  var out = {models: [], cameras: [], lights: [], keys: 0};
  var KIT = {linear: KeyframeInterpolationType.LINEAR, bezier: KeyframeInterpolationType.BEZIER,
             hold: KeyframeInterpolationType.HOLD};
  function setModel(L) {
    L.threeDLayer = true;
    L.property("geometryOptions").property("unitScale").setValue(s);
    var T = L.property("ADBE Transform Group");
    T.property("ADBE Anchor Point").setValue([0, 0, 0]);
    out.models.push(L.id);
  }
  // keys: [{t, v, in, out, speedIn, speedOut, infIn, infOut}]; val(v) -> property value;
  // spd(speeds) -> per-dimension speeds of the property; dims: 1 for scalar properties.
  function keysOn(p, keys, val, spd, dims, easeOK) {
    if (keys.length == 1 && keys[0].still) { p.setValue(val(keys[0].v)); return; }
    var times = [], vals = [];
    for (var i = 0; i < keys.length; i++) { times.push(keys[i].t); vals.push(val(keys[i].v)); }
    p.setValuesAtTimes(times, vals);
    for (var i = 0; i < keys.length; i++) {
      var k = keys[i], idx = p.nearestKeyIndex(k.t);
      var inT = easeOK ? k["in"] : (k["in"] == "bezier" ? "linear" : k["in"]);
      var outT = easeOK ? k.out : (k.out == "bezier" ? "linear" : k.out);
      p.setInterpolationTypeAtKey(idx, KIT[inT], KIT[outT]);
      if (inT == "bezier" || outT == "bezier") {
        var si = k.speedIn ? spd(k.speedIn) : null, so = k.speedOut ? spd(k.speedOut) : null;
        var ei = [], eo = [];
        for (var d = 0; d < dims; d++) {
          ei.push(new KeyframeEase(inT == "bezier" && si ? si[d] : 0, inT == "bezier" ? k.infIn : 33.33));
          eo.push(new KeyframeEase(outT == "bezier" && so ? so[d] : 0, outT == "bezier" ? k.infOut : 33.33));
        }
        p.setTemporalEaseAtKey(idx, ei, eo);
      }
    }
    out.keys += keys.length;
  }
  function scalar(d, f) { return function (v) { return f(v[d]); }; }
  function scalarSpeed(d, f) { return function (sp) { return [f(sp[d])]; }; }
  function id(x) { return x; }
  function transform(L, P) {
    var T = L.property("ADBE Transform Group");
    if (P.pos) {
      var pos = T.property("ADBE Position");
      if (P.pos.length > 1 || !P.pos[0].still) {
        pos.dimensionsSeparated = true;
        for (var d = 0; d < 3; d++) (function (d) {
          keysOn(T.property("ADBE Position_" + d), P.pos,
                 scalar(d, function (x) { return O[d] + s * x; }),
                 scalarSpeed(d, function (x) { return s * x; }), 1, true);
        })(d);
      } else {
        var v = P.pos[0].v; pos.setValue([O[0] + s * v[0], O[1] + s * v[1], O[2] + s * v[2]]);
      }
    }
    if (P.rot) {
      T.property("ADBE Orientation").setValue([0, 0, 0]);
      var names = ["ADBE Rotate X", "ADBE Rotate Y", "ADBE Rotate Z"];
      for (var d = 0; d < 3; d++)
        keysOn(T.property(names[d]), P.rot, scalar(d, id), scalarSpeed(d, id), 1, true);
    }
    if (P.scale) keysOn(T.property("ADBE Scale"), P.scale, id, id, 3, true);
  }
  if (D.main) {
    var M = c.layers.add(app.project.itemByID(D.main)); M.name = D.name; setModel(M);
  }
  var m = 0;
  for (var i = 0; i < D.tracks.length; i++) {
    var t = D.tracks[i], P = t.props, L;
    if (t.kind == "mesh") {
      L = c.layers.add(app.project.itemByID(D.items[m++])); L.name = t.name; setModel(L);
    } else if (t.kind == "camera") {
      L = c.layers.addCamera(t.name, [O[0], O[1]]);
      L.autoOrient = AutoOrientType.NO_AUTO_ORIENT;
      var span = t.fit == "VERTICAL" ? D.size[1] : D.size[0];
      if (P.lens) keysOn(L.property("ADBE Camera Options Group").property("ADBE Camera Zoom"), P.lens,
                         function (v) { return v[0] / t.sensor * span; },
                         function (sp) { return [sp[0] / t.sensor * span]; }, 1, true);
      out.cameras.push({id: L.id, dof: t.dof, fStop: t.fStop});
    } else {
      L = c.layers.addLight(t.name, [O[0], O[1]]);
      L.lightType = {SUN: LightType.PARALLEL, POINT: LightType.POINT, SPOT: LightType.SPOT,
                     AREA: LightType.SPOT}[t.type] || LightType.POINT;
      L.autoOrient = AutoOrientType.NO_AUTO_ORIENT;
      var LO = L.property("ADBE Light Options Group");
      var k = t.type == "SUN" ? 100 / 3 : 0.1;
      if (P.energy) keysOn(LO.property("ADBE Light Intensity"), P.energy,
                           function (v) { return v[0] * k; }, function (sp) { return [sp[0] * k]; }, 1, true);
      if (P.color) keysOn(LO.property("ADBE Light Color"), P.color,
                          function (v) { return [v[0], v[1], v[2], 1]; }, id, 4, false);
      var info = {id: L.id, shadow: t.shadow};
      if (t.type == "SPOT") { info.cone = t.cone; info.feather = t.feather; }
      out.lights.push(info);
    }
    transform(L, P);
  }
  return JSON.stringify(out);
})(__DATA__);
