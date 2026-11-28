// Actions.swift: the Overcraft buttons, modelled on Overlord's Illustrator panel
// (https://battleaxe.co/overlord/docs/illustrator). They run from any source app
// (VectorCraft, FigCraft, DesignCraft: Sources.swift) into the active EffectCraft comp.
//   push      Transfer: each selected object becomes a shape layer (a group: one layer)
//   split     Layer split: every element its own layer, groups rebuilt as parented nulls
//   combine   Combine as single layer: the whole selection as one shape layer
//   newcomp   Create new comp: a comp matching the artboard / frame / page
//   importdoc Import file: the document, as PDF, into the open comp
//   rasterize Rasterize selection: a PNG at 2x, imported at 50 %
//   guides    Transfer guides: ruler guides become comp guides
//   swatches  Transfer swatches: the document's colours as a guide layer beside the comp
//   update    Update properties: the selected EffectCraft properties take the first
//             selected object's path, size, fill or stroke colour, or stroke width
//   setup     SYSTEM: Overcraft's Setup (handled by the Engine)
import Foundation

enum Actions {
    static let all: [(id: String, name: String)] = [
        ("setup", "Système"),
        ("rasterize", "Rastériser la sélection"),
        ("update", "Mettre à jour les propriétés"),
        ("importdoc", "Importer le document VectorCraft"),
        ("newcomp", "Nouvelle compo depuis le plan de travail"),
        ("guides", "Transférer les repères"),
        ("swatches", "Transférer les nuances"),
        ("push", "Transférer vers EffectCraft"),
        ("split", "Diviser en calques"),
        ("combine", "Combiner en un seul calque"),
    ]

    /// The buttons an app's panel offers (PhotoCraft has its own set, from Overlord's Photoshop panel).
    static func actionsFor(_ app: String) -> [(id: String, name: String)] {
        app == "PhotoCraft" ? PhotoCraftActions.all : all
    }

    static func run(_ action: String, center: Bool, app: String) throws -> String {
        if app == "PhotoCraft" {
            guard Control.isOpen(Ports.photoCraft) else {
                throw OCError("PhotoCraft n'est pas connecté (Setup › Connecter PhotoCraft automatiquement, puis relance-le).")
            }
            return try PhotoCraftActions.run(action, center: center)
        }
        return try run(action, center: center, source: sourceFor(app))
    }

    static func run(_ action: String, center: Bool, source: Source) throws -> String {
        guard Control.isOpen(source.port) else {
            throw OCError("\(source.app) n'est pas connecté (Setup › Connecter \(source.app) automatiquement, puis relance-le).")
        }
        switch action {
        case "push": return try transfer(source, center: center, separate: true)
        case "combine": return try transfer(source, center: center, separate: false)
        case "split": return try split(source, center: center)
        case "newcomp": return try newComp(source)
        case "importdoc": return try importDocument(source)
        case "rasterize": return try rasterize(source, center: center)
        case "guides": return try guides(source, center: center)
        case "swatches": return try swatches(source)
        case "update": return try updateProperties(source)
        default: throw OCError("Action inconnue : \(action)")
        }
    }

    // MARK: Placement

    static func compSize() throws -> (Double, Double) {
        let comp = try Bridge.activeComp()
        return (Bridge.num(comp["width"]) ?? 1920, Bridge.num(comp["height"]) ?? 1080)
    }

    /// The board holding `r`'s centre, else the first one.
    static func board(_ source: Source, for r: Rect4?) -> Board {
        let boards = (try? source.boards()) ?? []
        if let r {
            let cx = r.x + r.w / 2, cy = r.y + r.h / 2
            if let hit = boards.first(where: { cx >= $0.rect.x && cx <= $0.rect.x + $0.rect.w && cy >= $0.rect.y && cy <= $0.rect.y + $0.rect.h }) {
                return hit
            }
        }
        return boards.first ?? Board(rect: (0, 0, 1920, 1080), name: "Plan de travail")
    }

    static func centre(_ r: Rect4?, _ b: Board) -> (Double, Double)? {
        r.map { ($0.x + $0.w / 2 - b.rect.x, $0.y + $0.h / 2 - b.rect.y) }
    }

    /// Comp position of a point given relative to the board (Overlord maps the board onto
    /// the comp). With `center`, the selection's centre goes to the comp's centre.
    static func position(_ p: (Double, Double), group: (Double, Double)?, comp: (Double, Double), center: Bool) -> [Double] {
        guard center, let g = group else { return [p.0, p.1] }
        return [comp.0 / 2 + p.0 - g.0, comp.1 / 2 + p.1 - g.1]
    }

    static func requireSelection(_ source: Source) throws -> [Any] {
        let ids = try source.selection()
        if ids.isEmpty { throw OCError("Rien n'est sélectionné dans \(source.app).") }
        return ids
    }

    /// Folder for files Overcraft makes, from the EffectCraft panel's System section:
    /// "Relatif" puts the path beside the EffectCraft project (else ~/Documents); otherwise
    /// the path is used as it is (~ allowed). Default: ./Overcraft, relative.
    static func outputFolder() -> URL {
        let opts = Bridge.panelOptions()
        var path = (opts["folder"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        if path.isEmpty { path = "./Overcraft" }
        let out: URL
        if opts["relative"] as? Bool ?? true {
            let res = try? ec("script.run", ["code": "app.project.file ? app.project.file.parent.fsName : ''"]) as? [String: Any]
            let dir = (res?["result"] as? String).flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
                ?? Paths.home.appendingPathComponent("Documents")
            out = dir.appendingPathComponent(path).standardizedFileURL
        } else {
            out = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        }
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        return out
    }

    static func stamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }

    // MARK: Transfer / Combine

    static func transfer(_ source: Source, center: Bool, separate: Bool) throws -> String {
        let ids = try requireSelection(source)
        defer { source.setSelection(ids) }
        let all = try source.bounds(ids)
        let b = board(source, for: all)
        let group = centre(all, b)
        var pieces: [Piece] = []
        if separate {
            for (i, id) in ids.enumerated() {
                pieces.append(Piece(svg: try source.svg([id]), name: source.name(id) ?? "Forme \(i + 1)",
                                    placement: Placement(center: centre(try source.bounds([id]), b), group: group)))
            }
        } else {
            let name = ids.count == 1 ? (source.name(ids[0]) ?? source.app) : "\(source.app) (\(ids.count) formes)"
            pieces.append(Piece(svg: try source.svg(ids), name: name, placement: Placement(center: group, group: group)))
        }
        return try Bridge.paste(pieces, center: center)
    }

    // MARK: Layer split

    static func split(_ source: Source, center: Bool) throws -> String {
        let ids = try requireSelection(source)
        defer { source.setSelection(ids) }
        let all = try source.bounds(ids)
        let b = board(source, for: all)
        let group = centre(all, b)
        let comp = try compSize()
        var count = 0

        func place(_ layer: Any, _ r: Rect4?) throws {
            if let c = centre(r, b) {
                _ = try ec("prop.set", ["layer": layer, "path": "transform/position",
                                        "value": position(c, group: group, comp: comp, center: center)])
            }
        }
        func build(_ node: SNode) throws -> Any? {
            if node.isGroup {
                let made = try ec("layer.newNull", ["name": node.name ?? "Groupe"]) as? [String: Any] ?? [:]
                guard let null = made["layer"] else { return nil }
                try place(null, node.bounds)
                for child in node.children {   // bottom first
                    if let layer = try build(child) {
                        _ = try ec("layer.setParent", ["layers": [layer], "parent": null, "compensate": true])
                    }
                }
                return null
            }
            let made = try ec("edit.pasteSvg", ["svg": try source.svg([node.id]), "name": node.name ?? "Forme \(count + 1)"]) as? [String: Any] ?? [:]
            guard let layer = made["layer"] else { return nil }
            _ = try ec("layer.transform", ["layers": [layer], "op": "center"])
            try place(layer, try source.bounds([node.id]) ?? node.bounds)
            count += 1
            return layer
        }
        _ = try Bridge.activeComp()
        for node in try source.tree(ids) { _ = try build(node) }
        return "\(count) calque\(count > 1 ? "s" : "") créé\(count > 1 ? "s" : ""), groupes en nulls parents."
    }

    // MARK: Create new comp

    static func newComp(_ source: Source) throws -> String {
        let sel = (try? source.selection()) ?? []
        let b = board(source, for: sel.isEmpty ? nil : try source.bounds(sel))
        let w = Int(b.rect.w.rounded()), h = Int(b.rect.h.rounded())
        var params: [String: Any] = ["name": b.name, "width": w, "height": h]
        if let current = try? Bridge.activeComp(), let fps = current["frameRate"] { params["frameRate"] = fps }
        _ = try ec("comp.new", params)
        return "Compo « \(b.name) » créée (\(w)×\(h))."
    }

    // MARK: Import the document

    static func importDocument(_ source: Source) throws -> String {
        _ = try Bridge.activeComp()
        let pdf = outputFolder().appendingPathComponent("\(source.app) \(stamp()).pdf")
        let title = try source.exportPDF(to: pdf)
        _ = try ec("file.import", ["paths": [pdf.path], "importAs": "composition", "addToComp": true])
        return "Document « \(title) » importé dans la compo."
    }

    // MARK: Rasterize

    static func rasterize(_ source: Source, center: Bool) throws -> String {
        let ids = try requireSelection(source)
        defer { source.setSelection(ids) }
        let comp = try compSize()
        let r = try source.bounds(ids)
        let c = centre(r, board(source, for: r))
        let png = outputFolder().appendingPathComponent("Rastérisation \(stamp()).png")
        try source.raster(ids, to: png)
        func layerIDs() throws -> Set<String> {
            Set(((try Bridge.activeComp())["layers"] as? [[String: Any]] ?? []).compactMap { $0["id"].map { "\($0)" } })
        }
        let before = try layerIDs()
        _ = try ec("file.import", ["paths": [png.path], "addToComp": true])
        // file.import puts the layer above the selected one, not always on top: find the new one.
        let layers = (try Bridge.activeComp())["layers"] as? [[String: Any]] ?? []
        guard let layer = layers.first(where: { !before.contains("\($0["id"] ?? "")") })?["id"] else {
            throw OCError("L'image n'a pas été ajoutée.")
        }
        _ = try ec("prop.set", ["layer": layer, "path": "transform/scale", "value": [100 / Bridge.exportScale, 100 / Bridge.exportScale]])
        if let c {
            _ = try ec("prop.set", ["layer": layer, "path": "transform/position",
                                    "value": position(c, group: c, comp: comp, center: center)])
        }
        return "Sélection rastérisée (PNG 2x, à 50 %) : \(png.lastPathComponent)."
    }

    // MARK: Guides

    static func guides(_ source: Source, center: Bool) throws -> String {
        let comp = try compSize()
        let list = try source.guides()
        if list.isEmpty { throw OCError("Aucun repère lisible dans \(source.app).") }
        let sel = (try? source.selection()) ?? []
        let b = board(source, for: sel.isEmpty ? nil : try source.bounds(sel))
        let dx = center ? (comp.0 - b.rect.w) / 2 : 0, dy = center ? (comp.1 - b.rect.h) / 2 : 0
        for g in list {
            _ = try ec("view.addGuide", ["orientation": g.vertical ? "vertical" : "horizontal",
                                         "position": g.vertical ? g.pos - b.rect.x + dx : g.pos - b.rect.y + dy])
        }
        return "\(list.count) repère\(list.count > 1 ? "s" : "") transféré\(list.count > 1 ? "s" : "")."
    }

    // MARK: Swatches

    static func swatches(_ source: Source) throws -> String {
        try swatchLayer(try source.swatches(), app: source.app)
    }

    /// The colours as squares on a guide layer to the right of the comp.
    static func swatchLayer(_ colors: [(name: String, hex: String)], app: String) throws -> String {
        let comp = try compSize()
        if colors.isEmpty { throw OCError("Aucune couleur à transférer dans \(app).") }
        let size = 60.0, gap = 10.0, perColumn = 12
        let cols = (colors.count + perColumn - 1) / perColumn
        let rows = min(colors.count, perColumn)
        let w = Double(cols) * (size + gap) - gap, h = Double(rows) * (size + gap) - gap
        var body = ""
        for (i, s) in colors.enumerated() {
            let x = Double(i / perColumn) * (size + gap), y = Double(i % perColumn) * (size + gap)
            body += "<rect id=\"\(SVGWriter.xml(s.name))\" x=\"\(x)\" y=\"\(y)\" width=\"\(size)\" height=\"\(size)\" fill=\"\(String(s.hex.prefix(7)))\"/>\n"
        }
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(w)\" height=\"\(h)\" viewBox=\"0 0 \(w) \(h)\">\n\(body)</svg>"
        let made = try ec("edit.pasteSvg", ["svg": svg, "name": "Nuances \(app)"]) as? [String: Any] ?? [:]
        guard let layer = made["layer"] else { throw OCError("EffectCraft n'a pas créé le calque des nuances.") }
        _ = try ec("layer.transform", ["layers": [layer], "op": "center"])
        _ = try ec("prop.set", ["layer": layer, "path": "transform/position", "value": [comp.0 + 40 + w / 2, 40 + h / 2]])
        _ = try ec("layer.setSwitch", ["layers": [layer], "switch": "guide", "value": true])
        return "\(colors.count) couleur\(colors.count > 1 ? "s" : "") en calque guide, à droite de la compo."
    }

    // MARK: Update properties

    static func updateProperties(_ source: Source) throws -> String {
        let state = try ec("editor.state") as? [String: Any] ?? [:]
        let selected = state["selected_props"] as? [[Any]] ?? []
        if selected.isEmpty { throw OCError("Sélectionne une propriété dans EffectCraft (tracé, taille, couleur ou épaisseur).") }
        guard let first = try source.selection().first else { throw OCError("Sélectionne une forme dans \(source.app).") }
        let u = try source.updateSource(first)
        var updated = 0
        for pair in selected where pair.count == 2 {
            let layer = pair[0], uid = pair[1]
            guard let prop = findProp(layer: layer, uid: uid) else { continue }
            let path = prop["path"] as? String ?? ""
            var value: Any? = nil
            switch prop["type"] as? String {
            case "path": value = u.path
            case "color": value = path.contains("stroke") ? u.stroke : u.fill
            case "vec2" where path.hasSuffix("/size"): value = u.size
            default: if path.hasSuffix("/width") { value = u.strokeWidth }
            }
            guard let value else { continue }
            _ = try ec("prop.set", ["layer": layer, "prop": uid, "value": value])
            updated += 1
        }
        if updated == 0 { throw OCError("Aucune propriété compatible (tracé, taille, couleur, épaisseur de contour).") }
        return "\(updated) propriété\(updated > 1 ? "s" : "") mise\(updated > 1 ? "s" : "") à jour."
    }

    static func findProp(layer: Any, uid: Any) -> [String: Any]? {
        guard let tree = try? ec("layer.tree", ["layer": layer]) as? [String: Any] else { return nil }
        let want = "\(uid)"
        func walk(_ n: Any?) -> [String: Any]? {
            guard let d = n as? [String: Any] else { return nil }
            if let u = d["uid"], "\(u)" == want, d["type"] != nil { return d }
            for c in d["children"] as? [Any] ?? [] { if let f = walk(c) { return f } }
            return nil
        }
        return walk(tree["properties"])
    }

    /// First subpath of a VectorCraft-form path, centred on its bounds, in EffectCraft's form.
    static func pathValue(_ node: [String: Any]) -> [String: Any]? {
        guard let kind = node["kind"] as? [String: Any], let path = kind["path"] as? [String: Any],
              let sub = (path["subpaths"] as? [[String: Any]])?.first,
              let anchors = sub["anchors"] as? [[String: Any]], !anchors.isEmpty else { return nil }
        let pts = anchors.compactMap { SVGWriter.point($0["p"]) }
        let cx = (pts.map(\.0).min()! + pts.map(\.0).max()!) / 2
        let cy = (pts.map(\.1).min()! + pts.map(\.1).max()!) / 2
        var vertices: [[Double]] = [], ins: [[Double]] = [], outs: [[Double]] = []
        for a in anchors {
            guard let p = SVGWriter.point(a["p"]) else { continue }
            vertices.append([p.0 - cx, p.1 - cy])
            let i = SVGWriter.point(a["in"]) ?? p, o = SVGWriter.point(a["out"]) ?? p
            ins.append([i.0 - p.0, i.1 - p.1])
            outs.append([o.0 - p.0, o.1 - p.1])
        }
        return ["closed": sub["closed"] as? Bool ?? false, "vertices": vertices,
                "in_tangents": ins, "out_tangents": outs]
    }

    static func appearance(_ node: [String: Any], _ kind: String) -> [String: Any]? {
        let items = (node["appearance"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
        return items.last { $0["kind"] as? String == kind }
    }

    static func colorValue(_ node: [String: Any], stroke: Bool) -> [Double]? {
        guard let item = appearance(node, stroke ? "stroke" : "fill"),
              let paint = item["paint"] as? [String: Any], paint["type"] as? String == "solid" else { return nil }
        return rgba(SVGWriter.hex(paint["color"]))
    }

    static func strokeWidth(_ node: [String: Any]) -> Double? {
        appearance(node, "stroke").flatMap { Bridge.num($0["width"]) }
    }
}
