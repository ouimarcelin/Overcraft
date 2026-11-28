// ToVectorCraft.swift: EffectCraft → VectorCraft, Overlord's push back to the design app.
// The selected shape layers are read in EffectCraft (a script walks their contents at the
// current time: paths, rectangles, ellipses, fills, strokes, group and layer transforms),
// written as SVG in comp coordinates, and placed in VectorCraft as editable paths.
import Foundation

enum ToVectorCraft {
    static let walker = #"""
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

"""#

    /// Reads the selected EffectCraft shape layers.
    static func readSelection() throws -> [String: Any] {
        let r = try ec("script.run", ["code": walker]) as? [String: Any]
        if let err = r?["error"] as? String, !err.isEmpty { throw OCError(err) }
        guard let text = r?["result"] as? String, let data = text.data(using: .utf8),
              let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw OCError("EffectCraft n'a pas renvoyé la sélection.")
        }
        if let e = o["error"] as? String { throw OCError(e) }
        return o
    }

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// SVG of the comp: an invisible frame the comp's size (to place the shapes where they sit
    /// in the comp), then one path per painted shape, bottom first.
    static func svg(_ o: [String: Any]) -> (svg: String, count: Int) {
        let size = o["comp"] as? [Double] ?? [1920, 1080]
        let shapes = o["shapes"] as? [[String: Any]] ?? []
        var s = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(size[0])\" height=\"\(size[1])\" viewBox=\"0 0 \(size[0]) \(size[1])\">"
        s += "<rect x=\"0\" y=\"0\" width=\"\(size[0])\" height=\"\(size[1])\" fill=\"#000000\" fill-opacity=\"0\"/>"
        for sh in shapes.reversed() {   // the walker lists the top layer first
            var a = "d=\"\(sh["d"] as? String ?? "")\""
            if let f = sh["fill"] as? [String: Any] {
                a += " fill=\"\(f["color"] as? String ?? "#000000")\" fill-opacity=\"\(f["opacity"] as? Double ?? 1)\""
            } else { a += " fill=\"none\"" }
            if let st = sh["stroke"] as? [String: Any] {
                a += " stroke=\"\(st["color"] as? String ?? "#000000")\" stroke-opacity=\"\(st["opacity"] as? Double ?? 1)\" stroke-width=\"\(st["width"] as? Double ?? 1)\""
            }
            if let op = sh["opacity"] as? Double, op < 1 { a += " opacity=\"\(op)\"" }
            s += "<path \(a)><title>\(esc(sh["layer"] as? String ?? ""))</title></path>"
        }
        return (s + "</svg>", shapes.count)
    }

    static func bounds(_ o: Any?) -> (x: Double, y: Double, w: Double, h: Double)? {
        guard let b = o as? [String: Any], let x = Bridge.num(b["x"]), let y = Bridge.num(b["y"]),
              let w = Bridge.num(b["width"]), let h = Bridge.num(b["height"]) else { return nil }
        return (x, y, w, h)
    }

    /// Finds an object by id in document.inspect's layer tree.
    static func find(_ id: Int, in nodes: [[String: Any]]) -> [String: Any]? {
        for n in nodes {
            if (n["id"] as? Int) == id { return n }
            if let hit = find(id, in: n["children"] as? [[String: Any]] ?? []) { return hit }
        }
        return nil
    }

    static func ensureVectorCraft() throws {
        if !Control.isOpen(Ports.vectorCraft) { throw OCError("VectorCraft n'est pas connecté (ouvre-le depuis le Dock ou le Setup).") }
    }

    static func run(_ action: String, center: Bool) throws -> String {
        try ensureVectorCraft()
        switch action {
        case "newdoc":
            guard let comp = try? Bridge.activeComp() else { throw OCError("Ouvre une composition d'abord.") }
            let w = Bridge.num(comp["width"]) ?? 1920, h = Bridge.num(comp["height"]) ?? 1080
            let name = comp["name"] as? String ?? "EffectCraft"
            _ = try vc("file.new", ["name": name, "width": w, "height": h, "units": "Pixels"])
            return "Document VectorCraft « \(name) » créé (\(Int(w))×\(Int(h)) px)."
        case "pushvc":
            let o = try readSelection()
            let (text, count) = svg(o)
            if count == 0 { throw OCError("Aucune forme à envoyer : sélectionne des calques de forme.") }
            let size = o["comp"] as? [Double] ?? [1920, 1080]
            let compName = o["name"] as? String ?? "EffectCraft"
            if (try? vc("document.inspect")) == nil {   // no document: one the comp's size
                _ = try vc("file.new", ["name": compName, "width": size[0], "height": size[1], "units": "Pixels"])
            }
            let placed = try vc("file.place", ["name": "\(compName).svg", "dataBase64": Data(text.utf8).base64EncodedString(),
                                               "link": false]) as? [String: Any]
            guard let gid = (placed?["ids"] as? [Any])?.first.flatMap({ Bridge.num($0) }).map({ Int($0) }) else {
                throw OCError("VectorCraft n'a pas placé les formes.")
            }
            var ins = try vc("document.inspect") as? [String: Any] ?? [:]
            let boards = ins["artboards"] as? [[String: Any]] ?? []
            let active = (ins["activeArtboard"] as? Int).flatMap { boards.indices.contains($0) ? $0 : nil } ?? 0
            let ab = boards.isEmpty ? (x: 0.0, y: 0.0, w: size[0], h: size[1]) : bounds(boards[active]) ?? (0, 0, size[0], size[1])
            guard let group = find(gid, in: ins["layers"] as? [[String: Any]] ?? []), let gb = bounds(group["bounds"]) else {
                throw OCError("Formes placées, mais introuvables dans le document.")
            }
            // The frame (the comp) goes centred on the artboard: the shapes keep their place in the comp.
            _ = try vc("object.move", ["ids": [gid], "dx": ab.x + (ab.w - size[0]) / 2 - gb.x, "dy": ab.y + (ab.h - size[1]) / 2 - gb.y])
            if let frame = (group["children"] as? [[String: Any]])?.last?["id"] { _ = try vc("edit.clear", ["ids": [frame]]) }
            if center {   // the shapes' centre on the artboard's centre
                ins = try vc("document.inspect") as? [String: Any] ?? [:]
                if let g2 = find(gid, in: ins["layers"] as? [[String: Any]] ?? []), let b = bounds(g2["bounds"]) {
                    _ = try vc("object.move", ["ids": [gid], "dx": ab.x + ab.w / 2 - (b.x + b.w / 2), "dy": ab.y + ab.h / 2 - (b.y + b.h / 2)])
                }
            }
            _ = try? vc("object.setProps", ["ids": [gid], "name": compName])
            _ = try? vc("select.set", ["ids": [gid]])
            let skipped = Int(Bridge.num(o["skipped"]) ?? 0)
            return "\(count) forme\(count > 1 ? "s" : "") envoyée\(count > 1 ? "s" : "") vers VectorCraft"
                + (skipped > 0 ? " (\(skipped) calque\(skipped > 1 ? "s" : "") sans forme ignoré\(skipped > 1 ? "s" : ""))." : ".")
        default:
            throw OCError("Action inconnue : \(action)")
        }
    }
}
