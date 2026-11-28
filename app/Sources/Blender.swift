// Blender.swift: VectorCraft (or FigCraft, DesignCraft) → Blender, through the Overcraft add-on.
//
// The add-on (blender-addon/overcraft_blender) listens on 127.0.0.1:7987 and only answers
// requests carrying the token Overcraft keeps in Application Support/Overcraft/Blender/token.
// Overcraft hands it clean SVG; the add-on builds curves or meshes itself (not Blender's SVG
// importer), so the usual import troubles are dealt with on both sides:
//   here      strokes and text become filled outlines (VectorCraft's Expand), every object
//             is tagged with its id, and the document is put back as it was (undo);
//   add-on    true scale, holes, nonzero contours, gradients averaged, one material per
//             colour, shapes stacked a hair apart, clean meshes, update in place.
import Foundation

enum BlenderLink {
    static let port: UInt16 = 7987
    static let folder = Paths.overcraftSupport.appendingPathComponent("Blender")
    static let tokenFile = folder.appendingPathComponent("token")
    static let addonName = "overcraft_blender"

    /// The token the add-on checks (made once, readable by this user only).
    static func token() -> String {
        if let t = try? String(contentsOf: tokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            return t
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let t = bytes.map { String(format: "%02x", $0) }.joined()
        FileManager.default.createFile(atPath: tokenFile.path, contents: Data(t.utf8), attributes: [.posixPermissions: 0o600])
        return t
    }

    static func call(_ method: String, _ params: [String: Any] = [:], timeout: Int = 120) throws -> Any? {
        var p = params
        p["token"] = token()
        return try Control.call(port, "Blender", method: method, params: p, timeout: timeout)
    }

    static var isOpen: Bool { (try? call("hello", timeout: 2)) != nil }

    static func status(_ ok: Bool, _ msg: String) {
        _ = try? call("status", ["ok": ok, "msg": msg], timeout: 3)
    }

    /// Requests from the add-on's panel buttons: {action: "push" | "update" | "toEffectCraft", ...}.
    static func pending() -> [[String: Any]] {
        guard let r = try? call("poll", timeout: 2) as? [String: Any] else { return [] }
        return r["requests"] as? [[String: Any]] ?? []
    }

    /// Sends the design app's selection to Blender. action: push (one object per object),
    /// split (one per shape), combine (one object), update (replace what was sent before).
    static func send(_ action: String, app: String) throws -> String {
        guard isOpen else {
            throw OCError("Blender n'est pas connecté : ouvre Blender avec le plug-in Overcraft (Setup › Blender).")
        }
        let svg: String, doc: String, names: [String: String]
        switch app {
        case "VectorCraft":
            (svg, doc, names) = try vectorCraftSVG()
        case "FigCraft", "DesignCraft":
            let src = sourceFor(app)
            let ids = try src.selection()
            if ids.isEmpty { throw OCError("Rien n'est sélectionné dans \(app).") }
            svg = try src.svg(ids); doc = app; names = [:]
        default:
            throw OCError("\(app) n'envoie que des pixels : Blender reçoit des formes de VectorCraft, FigCraft ou DesignCraft.")
        }
        let r = try call("import", ["svg": svg, "doc": doc, "name": doc, "action": action, "names": names]) as? [String: Any]
        return "Blender : " + (r?["message"] as? String ?? "formes envoyées.")
    }

    /// VectorCraft's selection as SVG, each object tagged "overcraft-<id>", strokes and text
    /// outlined; the document is then put back exactly as it was.
    static func vectorCraftSVG() throws -> (String, String, [String: String]) {
        let ids = try VectorCraftSource().selection()
        if ids.isEmpty { throw OCError("Rien n'est sélectionné dans VectorCraft.") }
        let info = try vc("document.inspect", ["depth": 0]) as? [String: Any] ?? [:]
        let doc = (info["title"] as? String ?? "VectorCraft").replacingOccurrences(of: ".vectorcraft", with: "")
        var names: [String: String] = [:]
        var steps = 0   // changes to undo afterwards
        defer {
            for _ in 0..<steps { _ = try? vc("edit.undo") }
            _ = try? vc("select.set", ["ids": ids])
        }
        for id in ids {
            let key = "overcraft-\(id)"
            if let n = Bridge.objectName(id), !n.hasPrefix("<") { names[key] = n }
            if (try? vc("object.setProps", ["ids": [id], "name": key])) != nil { steps += 1 }
        }
        _ = try vc("select.set", ["ids": ids])
        // Outlines strokes and text, bakes effects; gradients stay (the add-on averages them).
        if (try? vc("object.expand", ["object": true, "fill": false, "stroke": true])) != nil { steps += 1 }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("overcraft-blender-\(UUID().uuidString).svg")
        defer { try? FileManager.default.removeItem(at: tmp) }
        _ = try vc("document.exportSelection", ["path": tmp.path, "format": "svg"])
        return (try String(contentsOf: tmp, encoding: .utf8), doc, names)
    }

    // MARK: Install

    /// Blender's user add-ons folder for each version installed (newest first).
    static func addonFolders() -> [URL] {
        let base = Paths.support.appendingPathComponent("Blender")
        let versions = ((try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? [])
            .filter { $0.first?.isNumber == true }
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        if versions.isEmpty, let v = appVersion() { return [base.appendingPathComponent("\(v)/scripts/addons")] }
        return versions.map { base.appendingPathComponent("\($0)/scripts/addons") }
    }

    static func appVersion() -> String? {
        guard let s = Bundle(url: URL(fileURLWithPath: "/Applications/Blender.app"))?.infoDictionary?["CFBundleShortVersionString"] as? String
        else { return nil }
        return s.split(separator: ".").prefix(2).joined(separator: ".")
    }

    static var installed: Bool {
        addonFolders().contains { FileManager.default.fileExists(atPath: $0.appendingPathComponent(addonName).path) }
    }

    /// Copies the add-on into every Blender version's add-ons folder and turns it on (Blender
    /// saves that in its preferences). Blender must be closed for the preference to stick.
    static func install(from resources: URL) throws -> String {
        let src = resources.appendingPathComponent("Blender/\(addonName)")
        _ = token()
        for folder in addonFolders() {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let dst = folder.appendingPathComponent(addonName)
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.copyItem(at: src, to: dst)
        }
        let blender = "/Applications/Blender.app/Contents/MacOS/Blender"
        guard FileManager.default.isExecutableFile(atPath: blender) else {
            return "Plug-in copié. Blender introuvable dans Applications : active « Overcraft » dans Préférences › Add-ons."
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: blender)
        p.arguments = ["-b", "--python-expr",
                       "import bpy, addon_utils; addon_utils.enable('\(addonName)', default_set=True, persistent=True); bpy.ops.wm.save_userpref()"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); p.waitUntilExit()
        return "Plug-in Blender installé et activé : vue 3D › barre latérale (N) › Overcraft."
    }

    static func uninstall() {
        for folder in addonFolders() { try? FileManager.default.removeItem(at: folder.appendingPathComponent(addonName)) }
    }
}
