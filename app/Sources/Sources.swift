// Sources.swift: the design apps Overcraft sends from. Each adapter answers the same
// questions (selection, bounds, SVG, boards, guides, swatches…) through its app's
// control channel, so the actions in Actions.swift work the same from all three.
import AppKit
import Foundation

typealias Rect4 = (x: Double, y: Double, w: Double, h: Double)

struct Board { var rect: Rect4; var name: String }

struct SNode {
    var id: Any
    var name: String?
    var isGroup: Bool
    var bounds: Rect4?
    var children: [SNode]
}

/// What "Update properties" can take from the first selected object.
struct UpdateSource {
    var path: [String: Any]? = nil
    var fill: [Double]? = nil
    var stroke: [Double]? = nil
    var strokeWidth: Double? = nil
    var size: [Double]? = nil
}

protocol Source {
    var app: String { get }
    var port: UInt16 { get }
    /// What "Nouvelle compo depuis …" calls a board here.
    var boardWord: String { get }
    func selection() throws -> [Any]
    func setSelection(_ ids: [Any])
    func bounds(_ ids: [Any]) throws -> Rect4?
    func boards() throws -> [Board]
    func svg(_ ids: [Any]) throws -> String
    func name(_ id: Any) -> String?
    func tree(_ ids: [Any]) throws -> [SNode]
    func guides() throws -> [(vertical: Bool, pos: Double)]
    func swatches() throws -> [(name: String, hex: String)]
    func raster(_ ids: [Any], to url: URL) throws
    func exportPDF(to url: URL) throws -> String
    func updateSource(_ id: Any) throws -> UpdateSource
}

func union(_ rects: [Rect4]) -> Rect4? {
    guard let f = rects.first else { return nil }
    var x0 = f.x, y0 = f.y, x1 = f.x + f.w, y1 = f.y + f.h
    for r in rects.dropFirst() {
        x0 = min(x0, r.x); y0 = min(y0, r.y); x1 = max(x1, r.x + r.w); y1 = max(y1, r.y + r.h)
    }
    return (x0, y0, x1 - x0, y1 - y0)
}

func rect4(_ v: Any?) -> Rect4? { Bridge.rect(v).map { ($0.0, $0.1, $0.2, $0.3) } }

/// RGBA 0–1 from a "#rrggbb" string.
func rgba(_ hex: String) -> [Double]? {
    var h = hex.trimmingCharacters(in: .whitespaces)
    if h.hasPrefix("#") { h.removeFirst() }
    guard h.count >= 6, let v = Int(h.prefix(6), radix: 16) else { return nil }
    var a = 1.0
    if h.count == 8, let av = Int(h.suffix(2), radix: 16) { a = Double(av) / 255 }
    return [Double((v >> 16) & 255) / 255, Double((v >> 8) & 255) / 255, Double(v & 255) / 255, a]
}

func sourceFor(_ app: String) -> Source {
    switch app {
    case "FigCraft": return FigCraftSource()
    case "DesignCraft": return DesignCraftSource()
    default: return VectorCraftSource()
    }
}

// MARK: - VectorCraft

struct VectorCraftSource: Source {
    let app = "VectorCraft", port = Ports.vectorCraft, boardWord = "le plan de travail"

    func selection() throws -> [Any] {
        Bridge.selectionIDs(try vc("document.inspect", ["depth": 0]) as? [String: Any] ?? [:])
    }
    func setSelection(_ ids: [Any]) { _ = try? vc("select.set", ["ids": ids]) }

    func nodes(_ ids: [Any], depth: Int = 0) throws -> [[String: Any]] {
        (try vc("document.inspect", ["ids": ids, "depth": depth]) as? [String: Any])?["nodes"] as? [[String: Any]] ?? []
    }
    func bounds(_ ids: [Any]) throws -> Rect4? { union(try nodes(ids).compactMap { rect4($0["bounds"]) }) }

    func boards() throws -> [Board] {
        let info = try vc("document.inspect", ["depth": 0]) as? [String: Any] ?? [:]
        return (info["artboards"] as? [[String: Any]] ?? []).compactMap { d in
            rect4(d).map { Board(rect: $0, name: d["name"] as? String ?? "Plan de travail") }
        }
    }

    func svg(_ ids: [Any]) throws -> String {
        _ = try vc("select.set", ["ids": ids])
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("overcraft-\(UUID().uuidString).svg")
        defer { try? FileManager.default.removeItem(at: tmp) }
        _ = try vc("document.exportSelection", ["path": tmp.path, "format": "svg"])
        return try String(contentsOf: tmp, encoding: .utf8)
    }

    func name(_ id: Any) -> String? { Bridge.objectName(id) }

    func tree(_ ids: [Any]) throws -> [SNode] {
        func conv(_ n: [String: Any]) -> SNode {
            let kids = (n["children"] as? [[String: Any]] ?? []).reversed().map(conv)   // inspect lists the top first
            let name = (n["name"] as? String).flatMap { $0.hasPrefix("<") ? nil : $0 }
            return SNode(id: n["id"] ?? 0, name: name, isGroup: (n["kind"] as? String ?? "").lowercased() == "group" && !kids.isEmpty,
                         bounds: rect4(n["bounds"]), children: kids)
        }
        return try nodes(ids, depth: 64).map(conv)
    }

    func guides() throws -> [(vertical: Bool, pos: Double)] {
        (try vc("guide.list") as? [[String: Any]] ?? []).map { ($0["vertical"] as? Bool ?? false, Bridge.num($0["pos"]) ?? 0) }
    }

    func swatches() throws -> [(name: String, hex: String)] {
        let list = (try vc("swatch.list") as? [String: Any])?["swatches"] as? [[String: Any]] ?? []
        return list.filter { $0["kind"] as? String == "color" && !(($0["name"] as? String ?? "").hasPrefix("[")) }
            .map { ($0["name"] as? String ?? "", SVGWriter.hex($0["color"])) }
    }

    func raster(_ ids: [Any], to url: URL) throws {
        _ = try vc("select.set", ["ids": ids])
        _ = try vc("document.exportSelection", ["path": url.path, "format": "png", "scale": Bridge.exportScale])
    }

    func exportPDF(to url: URL) throws -> String {
        _ = try vc("document.export", ["path": url.path, "format": "pdf"])
        return (try vc("document.inspect", ["depth": 0]) as? [String: Any])?["title"] as? String ?? "VectorCraft"
    }

    func updateSource(_ id: Any) throws -> UpdateSource {
        guard let node = try vc("document.node", ["id": id]) as? [String: Any] else { return UpdateSource() }
        var u = UpdateSource()
        u.path = Actions.pathValue(node)
        u.fill = Actions.colorValue(node, stroke: false)
        u.stroke = Actions.colorValue(node, stroke: true)
        u.strokeWidth = Actions.strokeWidth(node)
        if let b = try bounds([id]) { u.size = [b.w, b.h] }
        return u
    }
}

// MARK: - FigCraft

struct FigCraftSource: Source {
    let app = "FigCraft", port = Ports.figCraft, boardWord = "le cadre"

    func call(_ cmd: String, _ p: [String: Any] = [:]) throws -> Any? {
        try Control.call(port, app, method: "engine.execute", params: ["command": cmd, "params": p])
    }
    func node(_ id: Any, _ fields: [String]? = nil) -> [String: Any] {
        var p: [String: Any] = ["id": id]
        if let fields { p["fields"] = fields }
        return (try? call("node.get", p)) as? [String: Any] ?? [:]
    }

    func selection() throws -> [Any] {
        let ui = try Control.call(port, app, method: "ui.inspect") as? [String: Any] ?? [:]
        return (ui["status"] as? [String: Any])?["selection"] as? [Any] ?? []
    }
    func setSelection(_ ids: [Any]) { _ = try? call("select.set", ["ids": ids]) }

    func bounds(_ ids: [Any]) throws -> Rect4? { union(ids.compactMap { rect4(node($0)["absoluteBounds"]) }) }

    func boards() throws -> [Board] {
        let found = (try call("node.find", ["type": "FRAME", "limit": 500]) as? [String: Any])?["ids"] as? [Any] ?? []
        return found.compactMap { id in
            let n = node(id)
            return rect4(n["absoluteBounds"]).map { Board(rect: $0, name: n["name"] as? String ?? "Cadre") }
        }.sorted { $0.rect.w * $0.rect.h > $1.rect.w * $1.rect.h }   // outer frames first
    }

    func svg(_ ids: [Any]) throws -> String {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("overcraft-\(UUID().uuidString).svg")
        defer { try? FileManager.default.removeItem(at: tmp) }
        _ = try call("file.exportSvg", ["ids": ids, "path": tmp.path])
        return try String(contentsOf: tmp, encoding: .utf8)
    }

    func name(_ id: Any) -> String? { node(id)["name"] as? String }

    func tree(_ ids: [Any]) throws -> [SNode] {
        func conv(_ id: Any) -> SNode {
            let n = node(id)
            let type = (n["type"] as? String ?? "").uppercased()
            let kids = (n["children"] as? [Any] ?? []).map { c -> Any in (c as? [String: Any])?["id"] ?? c }
            let isGroup = ["GROUP", "FRAME", "SECTION", "COMPONENT", "INSTANCE"].contains(type) && !kids.isEmpty
            return SNode(id: id, name: n["name"] as? String, isGroup: isGroup, bounds: rect4(n["absoluteBounds"]),
                         children: isGroup ? kids.map(conv) : [])
        }
        return ids.map(conv)
    }

    func guides() throws -> [(vertical: Bool, pos: Double)] {
        throw OCError("FigCraft ne permet pas de relire ses repères (son API ne fait que les créer).")
    }

    /// "#rrggbb" from FigCraft's {r, g, b} (0–1), or a hex string as it is.
    func hex(_ c: Any?) -> String? {
        if let s = c as? String { return s }
        guard let d = c as? [String: Any], let r = Bridge.num(d["r"]), let g = Bridge.num(d["g"]), let b = Bridge.num(d["b"]) else { return nil }
        return SVGWriter.hex(["model": "rgb", "r": r, "g": g, "b": b])
    }

    func swatches() throws -> [(name: String, hex: String)] {
        let styles = try call("style.list", ["type": "fill"])
        let list = (styles as? [[String: Any]]) ?? ((styles as? [String: Any])?["styles"] as? [[String: Any]]) ?? []
        var out: [(String, String)] = []
        for s in list {
            let paints = s["fills"] as? [Any] ?? s["paints"] as? [Any] ?? []
            if let p = paints.first as? [String: Any], let h = hex(p["color"]) { out.append((s["name"] as? String ?? "Style", h)) }
        }
        if out.isEmpty {   // no colour styles: the selection's colours
            let colors = (try call("selection.colors", [:]) as? [String: Any])?["colors"] as? [[String: Any]] ?? []
            for (i, c) in colors.enumerated() {
                let paint = c["paint"] as? [String: Any]
                if let h = hex(paint?["color"]) { out.append(((c["style"] as? String) ?? "Couleur \(i + 1)", h)) }
            }
        }
        return out
    }

    func raster(_ ids: [Any], to url: URL) throws {
        _ = try call("file.export", ["ids": ids, "format": "png", "scale": Bridge.exportScale, "path": url.path])
    }

    func exportPDF(to url: URL) throws -> String {
        _ = try call("file.exportFramesPdf", ["path": url.path])
        let docs = try call("doc.list") as? [[String: Any]] ?? []
        return docs.first { $0["active"] as? Bool == true }?["name"] as? String ?? "FigCraft"
    }

    func updateSource(_ id: Any) throws -> UpdateSource {
        let n = node(id)
        var u = UpdateSource()
        if let f = (n["fills"] as? [[String: Any]])?.first, let c = hex(f["color"]) { u.fill = rgba(c) }
        if let s = (n["strokes"] as? [[String: Any]])?.first, let c = hex(s["color"]) { u.stroke = rgba(c) }
        u.strokeWidth = Bridge.num(n["strokeWeight"])
        if let w = Bridge.num(n["width"]), let h = Bridge.num(n["height"]) { u.size = [w, h] }
        return u
    }
}

// MARK: - DesignCraft

/// DesignCraft has no SVG export: Overcraft reads the geometry from a copy of the document
/// (file.saveACopy, a zip whose document.json holds every item's path) and writes the SVG.
final class DesignCraftSource: Source {
    let app = "DesignCraft", port = Ports.designCraft, boardWord = "la page"
    private var modelCache: [String: Any]?

    func call(_ cmd: String, _ p: [String: Any] = [:]) throws -> Any? {
        try Control.call(port, app, method: "engine.execute", params: ["command": cmd, "params": p])
    }

    func inspect() throws -> [String: Any] { try call("document.inspect") as? [String: Any] ?? [:] }

    func model() throws -> [String: Any] {
        if let m = modelCache { return m }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("overcraft-\(UUID().uuidString).designcraft")
        defer { try? FileManager.default.removeItem(at: tmp) }
        _ = try call("file.saveACopy", ["path": tmp.path])
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("overcraft-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: out) }
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-q", "-o", tmp.path, "document.json", "-d", out.path]
        try unzip.run(); unzip.waitUntilExit()
        let data = try Data(contentsOf: out.appendingPathComponent("document.json"))
        let m = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        modelCache = m
        return m
    }

    /// Every item by id, with the transform of the groups above it.
    func items() throws -> [String: (item: [String: Any], xf: [Double])] {
        var out: [String: ([String: Any], [Double])] = [:]
        func walk(_ list: [[String: Any]], _ parent: [Double]) {
            for it in list {
                let xf = compose(parent, (it["xf"] as? [Any])?.compactMap { Bridge.num($0) } ?? [1, 0, 0, 1, 0, 0])
                if let id = it["id"] { out["\(id)"] = (it, xf) }
                let content = it["content"] as? [String: Any]
                if content?["type"] as? String == "group" { walk(content?["items"] as? [[String: Any]] ?? [], xf) }
            }
        }
        for s in try model()["spreads"] as? [[String: Any]] ?? [] { walk(s["items"] as? [[String: Any]] ?? [], [1, 0, 0, 1, 0, 0]) }
        return out
    }

    func compose(_ a: [Double], _ b: [Double]) -> [Double] {
        guard a.count == 6, b.count == 6 else { return b.count == 6 ? b : a }
        return [a[0] * b[0] + a[2] * b[1], a[1] * b[0] + a[3] * b[1],
                a[0] * b[2] + a[2] * b[3], a[1] * b[2] + a[3] * b[3],
                a[0] * b[4] + a[2] * b[5] + a[4], a[1] * b[4] + a[3] * b[5] + a[5]]
    }

    func apply(_ xf: [Double], _ p: Any?) -> [Double]? {
        guard let q = SVGWriter.point(p) else { return nil }
        return [xf[0] * q.0 + xf[2] * q.1 + xf[4], xf[1] * q.0 + xf[3] * q.1 + xf[5]]
    }

    func swatchColor(_ name: String?, tint: Double) -> [String: Any]? {
        guard let name, name != "[None]",
              let sw = (try? model())?["swatches"] as? [[String: Any]],
              let v = sw.first(where: { $0["name"] as? String == name })?["value"] as? [String: Any],
              let color = v["color"] else { return nil }
        let hex = SVGWriter.hex(color)
        guard let c = rgba(hex) else { return nil }
        let t = min(max(tint, 0), 1)
        return ["model": "rgb", "r": 1 - t * (1 - c[0]), "g": 1 - t * (1 - c[1]), "b": 1 - t * (1 - c[2])]
    }

    /// The leaves under `id` in the form SVGWriter takes (paths in spread coordinates).
    func objects(_ id: Any, _ all: [String: (item: [String: Any], xf: [Double])]) -> [[String: Any]] {
        guard let (it, xf) = all["\(id)"] else { return [] }
        let content = it["content"] as? [String: Any]
        if content?["type"] as? String == "group" {
            return (content?["items"] as? [[String: Any]] ?? []).flatMap { objects($0["id"] ?? 0, all) }
        }
        let subs = ((it["path"] as? [String: Any])?["subpaths"] as? [[String: Any]] ?? []).map { sub -> [String: Any] in
            let anchors = (sub["anchors"] as? [[String: Any]] ?? []).map { a -> [String: Any] in
                var o: [String: Any] = [:]
                if let p = apply(xf, a["p"]) { o["p"] = p }
                if let p = apply(xf, a["in"]) { o["in"] = p }
                if let p = apply(xf, a["out"]) { o["out"] = p }
                return o
            }
            return ["closed": sub["closed"] as? Bool ?? false, "anchors": anchors]
        }
        if subs.isEmpty { return [] }
        let pts = subs.flatMap { ($0["anchors"] as? [[String: Any]] ?? []).compactMap { SVGWriter.point($0["p"]) } }
        let bounds: [Double] = [pts.map(\.0).min() ?? 0, pts.map(\.1).min() ?? 0, pts.map(\.0).max() ?? 0, pts.map(\.1).max() ?? 0]
        let fill = it["fill"] as? [String: Any]
        let stroke = it["stroke"] as? [String: Any]
        var o: [String: Any] = ["path": ["subpaths": subs], "bounds": bounds, "opacity": Bridge.num(it["opacity"]) ?? 1]
        if let c = swatchColor(fill?["swatch"] as? String, tint: Bridge.num(fill?["tint"]) ?? 1) {
            o["fills"] = [["type": "solid", "color": c]]
        }
        if let c = swatchColor(stroke?["swatch"] as? String, tint: Bridge.num(stroke?["tint"]) ?? 1) {
            o["strokes"] = [["paint": ["type": "solid", "color": c] as [String: Any], "width": Bridge.num(stroke?["weight"]) ?? 1,
                             "join": stroke?["join"] ?? "miter", "cap": stroke?["cap"] ?? "butt",
                             "miterLimit": stroke?["miterLimit"] ?? 4] as [String: Any]]
        }
        if let n = it["name"] as? String { o["name"] = n }
        return [o]
    }

    func selection() throws -> [Any] {
        modelCache = nil
        return (try inspect()["selection"] as? [String: Any])?["items"] as? [Any] ?? []
    }
    func setSelection(_ ids: [Any]) { _ = try? call("selection.set", ["ids": ids]) }

    func bounds(_ ids: [Any]) throws -> Rect4? {
        let all = try items()
        let objs = ids.flatMap { objects($0, all) }
        return union(objs.compactMap { rect4($0["bounds"]) })
    }

    func boards() throws -> [Board] {
        (try inspect()["spreads"] as? [[String: Any]] ?? []).flatMap { s in
            (s["pages"] as? [[String: Any]] ?? []).compactMap { p in
                rect4(p["bounds"]).map { Board(rect: $0, name: "Page \(p["name"] as? String ?? "")") }
            }
        }
    }

    func svg(_ ids: [Any]) throws -> String {
        let all = try items()
        let objs = ids.flatMap { objects($0, all) }
        if objs.isEmpty { throw OCError("DesignCraft : la sélection n'a aucun tracé (les blocs de texte et les images ne passent pas).") }
        return SVGWriter.svg(objects: objs)
    }

    func name(_ id: Any) -> String? {
        guard let n = (try? items())?["\(id)"]?.item["name"] as? String, !n.isEmpty else { return nil }
        return n
    }

    func tree(_ ids: [Any]) throws -> [SNode] {
        let all = try items()
        func conv(_ id: Any) -> SNode {
            let it = all["\(id)"]?.item ?? [:]
            let content = it["content"] as? [String: Any]
            let isGroup = content?["type"] as? String == "group"
            let kids = isGroup ? (content?["items"] as? [[String: Any]] ?? []).map { conv($0["id"] ?? 0) } : []
            let b = union(objects(id, all).compactMap { rect4($0["bounds"]) })
            return SNode(id: id, name: it["name"] as? String, isGroup: isGroup && !kids.isEmpty, bounds: b, children: kids)
        }
        return ids.map(conv)
    }

    func guides() throws -> [(vertical: Bool, pos: Double)] {
        (try call("guide.list") as? [[String: Any]] ?? []).map {
            (($0["orientation"] as? String ?? "").lowercased().hasPrefix("v"), Bridge.num($0["position"]) ?? 0)
        }
    }

    func swatches() throws -> [(name: String, hex: String)] {
        (try model()["swatches"] as? [[String: Any]] ?? []).compactMap { s in
            guard let v = s["value"] as? [String: Any], v["kind"] as? String == "color",
                  let name = s["name"] as? String, !name.hasPrefix("[") else { return nil }
            return (name, SVGWriter.hex(v["color"]))
        }
    }

    /// DesignCraft exports pages only: the selection's SVG is drawn into a PNG at 2x.
    func raster(_ ids: [Any], to url: URL) throws {
        let svg = try self.svg(ids)
        guard let image = NSImage(data: Data(svg.utf8)) else { throw OCError("Rastérisation impossible.") }
        let w = Int(image.size.width * 2), h = Int(image.size.height * 2)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw OCError("Rastérisation impossible.")
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        try rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    func exportPDF(to url: URL) throws -> String {
        _ = try call("file.exportPdf", ["path": url.path])
        return try inspect()["title"] as? String ?? "DesignCraft"
    }

    func updateSource(_ id: Any) throws -> UpdateSource {
        let all = try items()
        var u = UpdateSource()
        guard let o = objects(id, all).first else { return u }
        u.path = Actions.pathValue(["kind": ["path": o["path"] ?? [:]]])
        if let c = (o["fills"] as? [[String: Any]])?.first?["color"] { u.fill = rgba(SVGWriter.hex(c)) }
        if let s = (o["strokes"] as? [[String: Any]])?.first {
            u.stroke = rgba(SVGWriter.hex((s["paint"] as? [String: Any])?["color"]))
            u.strokeWidth = Bridge.num(s["width"])
        }
        if let b = try bounds([id]) { u.size = [b.w, b.h] }
        return u
    }
}
