(function () {
  var comp = app.project.activeItem;
  if (!(comp instanceof CompItem)) return JSON.stringify({ error: "Ouvre une composition d'abord." });
  var sel = comp.selectedLayers, t = comp.time, shapes = [], skipped = 0;
  if (!sel.length) return JSON.stringify({ error: "Sélectionne des calques de forme dans EffectCraft." });
  function v(p) { return p.valueAtTime(t, false); }
  function mat(a, s, r, p) {   // translate(p) rotate(r) scale(s) translate(-a), as [a b c d e f]
    var rad = r * Math.PI / 180, cs = Math.cos(rad), sn = Math.sin(rad), sx = s[0] / 100, sy = s[1] / 100;
    var A = cs * sx, B = sn * sx, C = -sn * sy, D = cs * sy;
    return [A, B, C, D, p[0] - (A * a[0] + C * a[1]), p[1] - (B * a[0] + D * a[1])];
  }
  function mul(m, n) {   // m ∘ n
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
  // One contour as SVG path data, through matrix m.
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
  // Walks a contents group: paths collect until the group's fill / stroke paint them.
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
    // shapes of one layer: earlier contents draw on top, so reverse them into SVG order
    var mine = shapes.splice(before, shapes.length - before).reverse();
    for (var k = 0; k < mine.length; k++) mine[k].layer = L.name;
    shapes = shapes.concat(mine);
    if (shapes.length === before) skipped++;
  }
  // SVG order: bottom layer first
  var idx = []; for (var q = 0; q < sel.length; q++) idx.push(sel[q].index);
  return JSON.stringify({ comp: [comp.width, comp.height], name: comp.name, shapes: shapes, skipped: skipped });
})()

