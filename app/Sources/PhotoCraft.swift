// PhotoCraft.swift: PhotoCraft → EffectCraft, modelled on Overlord's Photoshop buttons.
// PhotoCraft is a pixel editor: layers travel as pixels. Its control channel writes files
// only beneath its automation write root (Overcraft's exchange folder), and app.save
// re-targets the document it saves, so Overcraft always saves a duplicate (Image ›
// Duplicate), then closes it: the person's document is never touched.
import Foundation

enum PhotoCraftActions {
    static let all: [(id: String, name: String)] = [
        ("setup", "Système"),
        ("combine", "Rastériser la sélection"),
        ("sequence", "Séquence d'images"),
        ("importdoc", "Importer le document PhotoCraft"),
        ("newcomp", "Nouvelle compo depuis le document"),
        ("guides", "Transférer les repères"),
        ("swatches", "Transférer les nuances"),
        ("push", "Transférer les calques vers EffectCraft"),
    ]

    static func pc(_ cmd: String, _ p: [String: Any] = [:]) throws -> Any? {
        try Control.call(Ports.photoCraft, "PhotoCraft", method: "engine.execute", params: ["command": cmd, "params": p])
    }
    static func method(_ m: String, _ p: [String: Any] = [:]) throws -> Any? {
        try Control.call(Ports.photoCraft, "PhotoCraft", method: m, params: p, timeout: 55)
    }

    static func inspect() throws -> [String: Any] { try pc("document.inspect") as? [String: Any] ?? [:] }

    /// Saves a duplicate of the active document as `name` in the exchange folder; returns its URL.
    /// `keep`: layer names to leave visible (nil: all, as they are).
    static func saveDuplicate(_ name: String, keep: Set<String>? = nil) throws -> URL {
        let tmp = Paths.pcExchange.appendingPathComponent("tmp")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        _ = try pc("image.duplicate", ["name": "overcraft-tmp"])
        defer { _ = try? pc("file.close", ["save": "discard"]) }   // closes the duplicate
        if let keep {
            let layers = (try pc("layer.list", ["flat": true]) as? [String: Any])?["layers"] as? [[String: Any]] ?? []
            for l in layers where !(keep.contains(l["name"] as? String ?? "")) && (l["kind"] as? String) != "Group" {
                _ = try? pc("layer.hideLayers", ["layer": l["id"] ?? 0])
            }
        }
        _ = try method("app.save", ["path": "tmp/\(name)", "maximizeCompatibility": true])
        return tmp.appendingPathComponent(name)
    }

    static func selectedLayers() throws -> [[String: Any]] {
        let info = try inspect()
        let ids = Set((info["selectedLayers"] as? [Any] ?? []).map { "\($0)" })
        let layers = (try pc("layer.list", ["flat": true]) as? [String: Any])?["layers"] as? [[String: Any]] ?? []
        let chosen = layers.filter { ids.contains("\($0["id"] ?? "")") && ($0["kind"] as? String) != "Group" }
        if chosen.isEmpty { throw OCError("Aucun calque sélectionné dans PhotoCraft.") }
        return chosen
    }

    static func rect(_ l: [String: Any]) -> Rect4? {
        guard let b = l["bounds"] as? [Any], b.count == 4, let x = Bridge.num(b[0]), let y = Bridge.num(b[1]),
              let w = Bridge.num(b[2]), let h = Bridge.num(b[3]) else { return nil }
        return (x, y, w, h)
    }

    /// Where a canvas-sized footage layer goes: the canvas maps onto the comp, or, with
    /// `center`, the selection's centre goes to the comp's centre.
    static func position(canvas: (Double, Double), comp: (Double, Double), group: Rect4?, center: Bool) -> [Double] {
        let cc = (canvas.0 / 2, canvas.1 / 2)
        guard center, let g = group else { return [cc.0 + (comp.0 - canvas.0) / 2, cc.1 + (comp.1 - canvas.1) / 2] }
        return [comp.0 / 2 - (g.x + g.w / 2) + cc.0, comp.1 / 2 - (g.y + g.h / 2) + cc.1]
    }

    /// Imports a file into the active comp and returns the new layer's id.
    static func importLayer(_ params: [String: Any]) throws -> Any {
        let ids = { () throws -> Set<String> in
            Set(((try Bridge.activeComp())["layers"] as? [[String: Any]] ?? []).compactMap { $0["id"].map { "\($0)" } })
        }
        let before = try ids()
        var p = params
        p["addToComp"] = true
        _ = try ec("file.import", p)
        let layers = (try Bridge.activeComp())["layers"] as? [[String: Any]] ?? []
        guard let id = layers.first(where: { !before.contains("\($0["id"] ?? "")") })?["id"] else {
            throw OCError("EffectCraft n'a pas ajouté le calque.")
        }
        return id
    }

    static func run(_ action: String, center: Bool) throws -> String {
        let info = try inspect()
        let canvas = (Bridge.num(info["width"]) ?? 1920, Bridge.num(info["height"]) ?? 1080)
        let title = (info["name"] as? String ?? "PhotoCraft").replacingOccurrences(of: "/", with: "-")
        let stamp = Actions.stamp()
        switch action {
        case "push":
            _ = try Bridge.activeComp()
            let layers = try selectedLayers()
            let comp = try Actions.compSize()
            let group = union(layers.compactMap(rect))
            let psd = try saveDuplicate("\(title) \(stamp).psd")
            for l in layers.reversed() {   // bottom first, each import lands above
                let id = try importLayer(["paths": [psd.path], "layer": l["name"] ?? ""])
                _ = try ec("prop.set", ["layer": id, "path": "transform/position",
                                        "value": position(canvas: canvas, comp: comp, group: group, center: center)])
            }
            return "\(layers.count) calque\(layers.count > 1 ? "s" : "") PhotoCraft transféré\(layers.count > 1 ? "s" : "")."
        case "combine":
            _ = try Bridge.activeComp()
            let layers = try selectedLayers()
            let comp = try Actions.compSize()
            let png = try saveDuplicate("\(title) \(stamp).png", keep: Set(layers.compactMap { $0["name"] as? String }))
            let id = try importLayer(["paths": [png.path]])
            _ = try ec("prop.set", ["layer": id, "path": "transform/position",
                                    "value": position(canvas: canvas, comp: comp, group: union(layers.compactMap(rect)), center: center)])
            return "Sélection rastérisée en un calque (\(layers.count) calque\(layers.count > 1 ? "s" : "") PhotoCraft)."
        case "sequence":
            _ = try Bridge.activeComp()
            guard let tl = (try pc("timeline.info") as? [String: Any])?["timeline"] as? [String: Any] else {
                throw OCError("Ce document PhotoCraft n'a pas de timeline (Fenêtre › Timeline).")
            }
            let fps = Bridge.num(tl["fps"]) ?? 30
            let frames = Int(Bridge.num(tl["frames"]) ?? ((Bridge.num(tl["duration"]) ?? 1) * fps))
            if frames > 600 { throw OCError("Séquence trop longue (\(frames) images, 600 au plus).") }
            let start = Bridge.num(tl["current"]) ?? 0
            defer { _ = try? pc("timeline.setFrame", ["frame": start]) }
            let folder = "\(title) \(stamp)"
            var first: URL? = nil
            for f in 0..<max(frames, 1) {
                _ = try pc("timeline.setFrame", ["frame": f])
                let url = try saveDuplicate("\(folder) \(String(format: "%04d", f)).png")
                if first == nil { first = url }
            }
            guard let first else { throw OCError("Aucune image exportée.") }
            let comp = try Actions.compSize()
            let id = try importLayer(["paths": [first.path], "sequence": true, "frameRate": fps])
            _ = try ec("prop.set", ["layer": id, "path": "transform/position",
                                    "value": position(canvas: canvas, comp: comp, group: nil, center: false)])
            return "Séquence de \(frames) images importée à \(Int(fps)) i/s."
        case "newcomp":
            var params: [String: Any] = ["name": title, "width": Int(canvas.0), "height": Int(canvas.1)]
            if let current = try? Bridge.activeComp(), let fps = current["frameRate"] { params["frameRate"] = fps }
            _ = try ec("comp.new", params)
            return "Compo « \(title) » créée (\(Int(canvas.0))×\(Int(canvas.1)))."
        case "importdoc":
            _ = try Bridge.activeComp()
            let psd = try saveDuplicate("\(title) \(stamp).psd")
            _ = try ec("file.import", ["paths": [psd.path], "importAs": "composition", "addToComp": true])
            return "Document « \(title) » importé dans la compo (calques gardés)."
        case "guides":
            throw OCError("PhotoCraft ne permet pas de relire ses repères (son API ne fait que les créer).")
        case "swatches":
            let groups = (try pc("swatches.list") as? [String: Any])?["groups"] as? [[String: Any]] ?? []
            let colors = groups.flatMap { $0["swatches"] as? [[String: Any]] ?? [] }
                .filter { !(($0["name"] as? String ?? "").hasPrefix("overcraft:")) }
                .compactMap { s -> (String, String)? in (s["hex"] as? String).map { (s["name"] as? String ?? "", $0) } }
            return try Actions.swatchLayer(colors, app: "PhotoCraft")
        default:
            throw OCError("Action inconnue : \(action)")
        }
    }
}
