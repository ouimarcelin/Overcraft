// Bridge.swift: talks to VectorCraft and EffectCraft and moves the artwork.
import CryptoKit
import Foundation

struct OCError: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

enum Ports {
    static let vectorCraft: UInt16 = 7979
    static let effectCraft: UInt16 = 9877
    static let figCraft: UInt16 = 7981
    static let designCraft: UInt16 = 7983
    static let photoCraft: UInt16 = 7985
}

/// One request on an app's control channel: TCP on 127.0.0.1, one JSON object per line.
enum Control {
    static func call(_ port: UInt16, _ app: String, method: String,
                     params: [String: Any] = [:], timeout: Int = 30) throws -> Any? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw OCError("socket impossible") }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else {
            throw OCError("\(app) n'est pas ouvert avec Overcraft (port \(port) fermé).")
        }
        let line = LineSocket(fd: fd, app: app)
        if port == Ports.photoCraft { try line.authenticate() }
        return try line.request(method, params)
    }

    static func isOpen(_ port: UInt16) -> Bool {
        (try? call(port, "", method: "engine.commands", timeout: 2)) != nil
    }
}

func vc(_ command: String, _ params: [String: Any] = [:]) throws -> Any? {
    try Control.call(Ports.vectorCraft, "VectorCraft", method: "engine.execute",
                     params: ["command": command, "params": params])
}

func ec(_ command: String, _ params: [String: Any] = [:]) throws -> Any? {
    try Control.call(Ports.effectCraft, "EffectCraft", method: "engine.execute",
                     params: ["command": command, "params": params])
}

/// One control connection, one JSON object per line each way.
final class LineSocket {
    let fd: Int32, app: String
    private var buffer = Data()
    init(fd: Int32, app: String) { self.fd = fd; self.app = app }

    func send(_ obj: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: obj)
        data.append(10)
        try data.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = Darwin.send(fd, raw.baseAddress! + sent, raw.count - sent, 0)
                if n <= 0 { throw OCError("\(app) : envoi interrompu") }
                sent += n
            }
        }
    }

    func readLine() throws -> [String: Any] {
        var chunk = [UInt8](repeating: 0, count: 1 << 16)
        while !buffer.contains(10) {
            let n = recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { throw OCError("\(app) : réponse interrompue") }
            buffer.append(chunk, count: n)
        }
        let i = buffer.firstIndex(of: 10)!
        let line = buffer[buffer.startIndex..<i]
        buffer.removeSubrange(buffer.startIndex...i)
        guard let obj = try JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            throw OCError("\(app) : réponse illisible")
        }
        return obj
    }

    func request(_ method: String, _ params: [String: Any]) throws -> Any? {
        try send(["id": 1, "method": method, "params": params])
        let obj = try readLine()
        if obj["ok"] as? Bool != true {
            throw OCError("\(app) : \(obj["error"] as? String ?? "erreur inconnue")")
        }
        return obj["result"]
    }

    /// PhotoCraft's challenge authentication: the token never leaves this Mac's file, and
    /// the server proves it holds it before Overcraft answers.
    func authenticate() throws {
        guard let token = try? String(contentsOf: Paths.pcToken, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !token.isEmpty else {
            throw OCError("PhotoCraft : jeton absent (relance PhotoCraft après avoir coché Connecter PhotoCraft).")
        }
        var nonce = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, 32, &nonce)
        let client = nonce.map { String(format: "%02x", $0) }.joined()
        let r = try request("auth.challenge", ["clientNonce": client]) as? [String: Any] ?? [:]
        guard let server = r["serverNonce"] as? String, let proof = r["serverProof"] as? String else {
            throw OCError("PhotoCraft : défi d'authentification invalide")
        }
        let key = SymmetricKey(data: Data(token.utf8))
        func mac(_ label: String) -> String {
            HMAC<SHA256>.authenticationCode(for: Data("\(label)\n\(client)\n\(server)".utf8), using: key)
                .map { String(format: "%02x", $0) }.joined()
        }
        guard mac("photocraft-control-v1 server") == proof.lowercased() else {
            throw OCError("PhotoCraft : le serveur n'a pas prouvé qu'il détient le jeton (rien n'a été envoyé).")
        }
        _ = try request("auth", ["proof": mac("photocraft-control-v1 client")])
    }
}

/// Files the two in-app extensions write.
enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let support = home.appendingPathComponent("Library/Application Support")
    static let pluginID = "app.overcraft.vectorcraft"

    static let overcraftSupport = support.appendingPathComponent("Overcraft")
    static let fcPluginFolder = overcraftSupport.appendingPathComponent("FigCraft")
    static let pcFolder = overcraftSupport.appendingPathComponent("PhotoCraft")
    static let pcToken = pcFolder.appendingPathComponent("control.token")
    static let pcExchange = pcFolder.appendingPathComponent("out")
    static let dcLibrary = overcraftSupport.appendingPathComponent("DesignCraft/Overcraft.dclib")
    static let vcLibrary = support.appendingPathComponent("VectorCraft/Symbols/Overcraft.vectorcraft")
    static let ecSettingsFolder = support.appendingPathComponent("EffectCraft")
    static let ecScriptSettings = ecSettingsFolder.appendingPathComponent("script_settings.json")
    static let ecPanelFolder = ecSettingsFolder.appendingPathComponent("Scripts/ScriptUI Panels/Overcraft")
    static let ecPanel = ecPanelFolder.appendingPathComponent("Overcraft.jsx")

    /// VectorCraft's Plug-ins folder: the one VectorCraft reports, else the usual places.
    static var vcPlugins: URL {
        if let r = try? vc("plugin.list") as? [String: Any], let f = r["folder"] as? String {
            return URL(fileURLWithPath: f)
        }
        let candidates = [
            support.appendingPathComponent("VectorCraft/Plug-ins"),
            support.appendingPathComponent("VectorCraft/plugins"),
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) } ?? candidates[0]
    }
    /// VectorCraft names the storage folder from the id: `id-` + the id with `_` → `_1`, `.` → `_0`
    /// (seen: `id-app_0overcraft_0vectorcraft`). Falls back to a folder that names Overcraft.
    static var vcStorage: URL {
        let storage = vcPlugins.appendingPathComponent("storage")
        let encoded = "id-" + pluginID.replacingOccurrences(of: "_", with: "_1")
            .replacingOccurrences(of: ".", with: "_0")
        let guess = storage.appendingPathComponent(encoded)
        if FileManager.default.fileExists(atPath: guess.path) { return guess }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: storage.path)) ?? []
        if let found = names.first(where: { $0.contains("overcraft") && !$0.hasSuffix(".removed") }) {
            return storage.appendingPathComponent(found)
        }
        return guess
    }
}

/// Where a pasted layer goes. Centres are in VectorCraft points, relative to the artboard.
struct Placement {
    var center: (Double, Double)? = nil   // this piece's centre
    var group: (Double, Double)? = nil    // centre of the whole selection
}

/// One piece of artwork to paste.
struct Piece {
    var svg: String
    var name: String
    var placement: Placement
}

enum Bridge {
    // MARK: VectorCraft side

    static func selectionIDs(_ info: [String: Any]) -> [Any] { info["selection"] as? [Any] ?? [] }

    /// Name of one VectorCraft object, when it has one of its own.
    static func objectName(_ id: Any) -> String? {
        guard let node = try? vc("document.node", ["id": id, "summary": true]) as? [String: Any],
              let n = node["name"] as? String, !n.isEmpty, !n.hasPrefix("<") else { return nil }
        return n
    }

    /// The current selection as SVG through VectorCraft's own exporter.
    private static func exportCurrentSelection() throws -> String {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("overcraft-\(UUID().uuidString).svg")
        defer { try? FileManager.default.removeItem(at: tmp) }
        _ = try vc("document.exportSelection", ["path": tmp.path, "format": "svg"])
        return try String(contentsOf: tmp, encoding: .utf8)
    }

    /// The selection through the control port: one piece, or one per selected object.
    static func piecesFromControl(separate: Bool) throws -> [Piece] {
        let info = try vc("document.inspect", ["depth": 0]) as? [String: Any] ?? [:]
        let ids = selectionIDs(info)
        if ids.isEmpty { throw OCError("Rien n'est sélectionné dans VectorCraft.") }
        let group = info["selectionBounds"].flatMap { artboardCenter(bounds: $0, info: info) }

        if !separate || ids.count == 1 {
            let name = ids.count == 1 ? (objectName(ids[0]) ?? "VectorCraft") : "VectorCraft (\(ids.count) formes)"
            return [Piece(svg: try exportCurrentSelection(), name: name,
                          placement: Placement(center: group, group: group))]
        }
        defer { _ = try? vc("select.set", ["ids": ids]) }   // give the selection back
        var pieces: [Piece] = []
        for (i, id) in ids.enumerated() {
            _ = try vc("select.set", ["ids": [id]])
            let one = try vc("document.inspect", ["depth": 0]) as? [String: Any] ?? [:]
            let c = one["selectionBounds"].flatMap { artboardCenter(bounds: $0, info: one) }
            pieces.append(Piece(svg: try exportCurrentSelection(),
                                name: objectName(id) ?? "Forme \(i + 1)",
                                placement: Placement(center: c, group: group)))
        }
        return pieces
    }

    /// Centre of `bounds` relative to the artboard that holds it.
    static func artboardCenter(bounds: Any, info: [String: Any]) -> (Double, Double)? {
        guard let r = rect(bounds) else { return nil }
        let cx = r.0 + r.2 / 2, cy = r.1 + r.3 / 2
        var origin = (0.0, 0.0)
        if let boards = info["artboards"] as? [Any] {
            for b in boards {
                let d = b as? [String: Any]
                if let a = rect(d?["rect"] ?? d?["bounds"] ?? b), cx >= a.0, cx <= a.0 + a.2, cy >= a.1, cy <= a.1 + a.3 {
                    origin = (a.0, a.1); break
                }
            }
        }
        return (cx - origin.0, cy - origin.1)
    }

    /// Reads {x,y,width,height}, {left,top,right,bottom} or [x0,y0,x1,y1].
    static func rect(_ v: Any?) -> (Double, Double, Double, Double)? {
        if let d = v as? [String: Any] {
            if let x = num(d["x"]), let y = num(d["y"]), let w = num(d["width"]), let h = num(d["height"]) {
                return (x, y, w, h)
            }
            if let l = num(d["left"]), let t = num(d["top"]), let r = num(d["right"]), let b = num(d["bottom"]) {
                return (l, t, r - l, b - t)
            }
        }
        if let a = v as? [Any], a.count == 4, let x0 = num(a[0]), let y0 = num(a[1]),
           let x1 = num(a[2]), let y1 = num(a[3]) {
            return (x0, y0, x1 - x0, y1 - y0)
        }
        return nil
    }

    static func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

    /// The selection the plug-in left in its cache (VectorCraft without control port).
    static func piecesFromPlugin(separate: Bool) throws -> [Piece] {
        let cache = Paths.vcStorage.appendingPathComponent("cache")
        let files = (try? FileManager.default.contentsOfDirectory(
            at: cache, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let newest = files.max {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a < b
        }
        guard let file = newest, let data = try? Data(contentsOf: file),
              let doc = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw OCError("Aucune sélection reçue du plug-in VectorCraft.")
        }
        if doc["tooLarge"] as? Bool == true {
            throw OCError("Sélection trop lourde : coche « Connecter VectorCraft automatiquement » dans Setup.")
        }
        let objects = doc["objects"] as? [[String: Any]] ?? []
        if objects.isEmpty { throw OCError("Rien n'est sélectionné dans VectorCraft (ou aucun tracé).") }
        let ctx = doc["context"] as? [String: Any] ?? [:]
        var origin = (0.0, 0.0)
        if let a = rect(ctx["artboard"]) { origin = (a.0, a.1) }
        func centre(_ b: Any?) -> (Double, Double)? {
            rect(b).map { ($0.0 + $0.2 / 2 - origin.0, $0.1 + $0.3 / 2 - origin.1) }
        }
        let group = centre(ctx["bounds"])
        func name(_ o: [String: Any]) -> String? {
            guard let n = o["name"] as? String, !n.isEmpty, !n.hasPrefix("<") else { return nil }
            return n
        }
        if !separate || objects.count == 1 {
            let n = objects.count == 1 ? (name(objects[0]) ?? "VectorCraft") : "VectorCraft (\(objects.count) formes)"
            return [Piece(svg: SVGWriter.svg(objects: objects), name: n,
                          placement: Placement(center: group, group: group))]
        }
        return objects.enumerated().map { i, o in
            Piece(svg: SVGWriter.svg(objects: [o]), name: name(o) ?? "Forme \(i + 1)",
                  placement: Placement(center: centre(o["bounds"]), group: group))
        }
    }

    // MARK: EffectCraft side

    static func activeComp() throws -> [String: Any] {
        let state = try ec("editor.state") as? [String: Any] ?? [:]
        guard let comp = state["active_comp"], !(comp is NSNull) else {
            throw OCError("Aucune composition ouverte dans EffectCraft.")
        }
        return try ec("comp.info", ["comp": comp]) as? [String: Any] ?? [:]
    }

    /// Pastes the pieces as shape layers in the active comp, then places them.
    /// center: the selection's centre goes to the comp's centre (pieces keep their
    /// layout); otherwise each piece keeps its place on the artboard.
    static func paste(_ pieces: [Piece], center: Bool) throws -> String {
        let comp = try activeComp()
        let cw = num(comp["width"]) ?? 1920, ch = num(comp["height"]) ?? 1080
        var skipped: [String] = []
        for piece in pieces {   // paint order, bottom first: each paste lands on top
            let result = try ec("edit.pasteSvg", ["svg": piece.svg, "name": piece.name]) as? [String: Any] ?? [:]
            guard let layer = result["layer"] else { throw OCError("EffectCraft n'a pas créé de calque.") }
            _ = try ec("layer.transform", ["layers": [layer], "op": "center"])
            skipped += (result["skipped"] as? [Any] ?? []).map { "\($0)" }
            guard let c = piece.placement.center else { continue }
            var pos: [Double]? = nil
            if !center {
                pos = [c.0, c.1]
            } else if pieces.count > 1, let g = piece.placement.group {
                pos = [cw / 2 + c.0 - g.0, ch / 2 + c.1 - g.1]
            }
            if let pos { _ = try ec("prop.set", ["layer": layer, "path": "transform/position", "value": pos]) }
        }
        var msg = pieces.count == 1 ? "« \(pieces[0].name) » ajouté" : "\(pieces.count) calques ajoutés"
        msg += center ? ", centré." : "."
        if !skipped.isEmpty { msg += " Ignoré : \(skipped.joined(separator: ", "))" }
        return msg
    }

    /// Full transfer. `fromPlugin`: started by the VectorCraft plug-in.
    static func transfer(center: Bool, separate: Bool = false, fromPlugin: Bool) throws -> String {
        let pieces: [Piece]
        if Control.isOpen(Ports.vectorCraft) {
            pieces = try piecesFromControl(separate: separate)
        } else if fromPlugin {
            pieces = try piecesFromPlugin(separate: separate)
        } else {
            throw OCError("VectorCraft n'est pas connecté. Relance-le (Setup › Connecter VectorCraft automatiquement), ou envoie depuis VectorCraft : Objet › Plug-ins › Overcraft.")
        }
        return try paste(pieces, center: center)
    }

    // MARK: Panel messages (EffectCraft script settings, section "Overcraft")

    static func panelSetting(_ key: String) -> String? {
        guard let data = try? Data(contentsOf: Paths.ecScriptSettings),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let section = obj["Overcraft"] as? [String: Any] else { return nil }
        return section[key] as? String
    }

    /// The options shared by the EffectCraft panel and the palette (center, relative, folder,
    /// scale): the copy changed last wins (EffectCraft's script settings, or Overcraft's own
    /// when EffectCraft isn't open to save them).
    static func panelOptions() -> [String: Any] {
        var ec: [String: Any] = [:]
        if let raw = panelSetting("options"), let d = raw.data(using: .utf8),
           let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { ec = o }
        let mine = UserDefaults.standard.dictionary(forKey: "options") ?? [:]
        let tEC = num(ec["t"]) ?? 0, tMine = num(mine["t"]) ?? 0
        return tMine > tEC ? ec.merging(mine) { $1 } : mine.merging(ec) { $1 }
    }

    /// Saves options from the palette: Overcraft keeps them, and EffectCraft's panel gets them.
    static func savePanelOptions(_ changes: [String: Any]) {
        var o = panelOptions()
        for (k, v) in changes { o[k] = v }
        o["t"] = Date().timeIntervalSince1970
        UserDefaults.standard.set(o, forKey: "options")
        if let d = try? JSONSerialization.data(withJSONObject: o), let s = String(data: d, encoding: .utf8) {
            DispatchQueue.global().async { tellPanel("options", s) }
        }
    }

    /// Image export scale (Rasterize): the PNG is made this many times larger, then shown at 1/scale.
    static var exportScale: Double {
        let v = num(panelOptions()["scale"]) ?? 2
        return min(max(v, 0.1), 16)
    }

    static func tellPanel(_ key: String, _ value: String) {
        _ = try? ec("script.settings.save", ["section": "Overcraft", "key": key, "value": value])
    }

    static func reportToPanel(ok: Bool, _ msg: String, seq: Any = NSNull()) {
        let status: [String: Any] = ["ok": ok, "msg": msg, "seq": seq, "t": Date().timeIntervalSince1970]
        if let d = try? JSONSerialization.data(withJSONObject: status), let s = String(data: d, encoding: .utf8) {
            tellPanel("status", s)
        }
        setPanelText("status", (ok ? "✓ " : "⚠ ") + msg)
    }

    /// The open Overcraft panels (EffectCraft only runs their scheduled tasks while it
    /// draws frames, so Overcraft writes the panel's texts itself).
    static func panelWindows() -> [Any] {
        guard let list = try? Control.call(Ports.effectCraft, "EffectCraft", method: "engine.execute",
                                           params: ["command": "scriptui.list", "params": [:]], timeout: 5)
                as? [[String: Any]] else { return [] }
        return list.filter { ($0["script"] as? String ?? "").hasSuffix("Overcraft.jsx") }.compactMap { $0["window"] }
    }

    static func setPanelText(_ widget: String, _ text: String) {
        for w in panelWindows() {
            _ = try? ec("scriptui.set", ["window": w, "widget": widget, "value": text])
        }
    }

    /// Heartbeat: the panel enables its button while Overcraft is alive.
    static func heartbeat(connected: Bool) {
        tellPanel("alive", connected ? String(Date().timeIntervalSince1970) : "0")
        setPanelText("link", connected ? "● Overcraft connecté" : "○ Overcraft n'est pas lancé")
    }
}
