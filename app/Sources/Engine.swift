// Engine.swift: watches the in-app extensions and runs the transfers.
import AppKit
import Foundation
import ServiceManagement

final class Engine: ObservableObject {
    static let shared = Engine()

    // Host state shown in the menu and the Setup window.
    @Published var vcRunning = false
    @Published var vcPort = false
    @Published var vcPlugin = false
    @Published var ecRunning = false
    @Published var ecPort = false
    @Published var ecPanel = false
    @Published var vcLibrary = false
    @Published var fcRunning = false
    @Published var fcPort = false
    @Published var fcPlugin = false
    @Published var dcRunning = false
    @Published var dcPort = false
    @Published var dcLibrary = false
    @Published var pcRunning = false
    @Published var pcPort = false
    @Published var blPort = false          // Blender open with the Overcraft add-on
    @Published var blInstalled = false
    /// Where the design apps send: "EffectCraft" or "Blender" (the palette's switch).
    @Published var target = UserDefaults.standard.string(forKey: "target") ?? "EffectCraft" {
        didSet { UserDefaults.standard.set(target, forKey: "target") }
    }
    /// The actions that can go to Blender; the others only make sense in EffectCraft.
    static let blenderActions: Set<String> = ["push", "split", "combine", "update"]
    @Published var pcActions = false
    @Published var autoControlPortPC = UserDefaults.standard.object(forKey: "autoControlPortPC") as? Bool ?? true
    @Published var autoControlPortFC = UserDefaults.standard.object(forKey: "autoControlPortFC") as? Bool ?? true
    @Published var autoControlPortDC = UserDefaults.standard.object(forKey: "autoControlPortDC") as? Bool ?? true
    @Published var lastMessage = "Prêt."
    @Published var lastOK = true
    @Published var working = false
    @Published var launcherPage: LauncherPage = .setup
    /// Set by the app: shows the floating Overcraft palette.
    var showPalette: (() -> Void)?
    @Published var launchAtLogin = false
    @Published var autoControlPort = UserDefaults.standard.object(forKey: "autoControlPort") as? Bool ?? true
    @Published var autoControlPortVC = UserDefaults.standard.object(forKey: "autoControlPortVC") as? Bool ?? true

    private let queue = DispatchQueue(label: "overcraft.engine")
    private var pluginStamp: Date?
    private var panelRequestSeq: String?
    private var busy = false
    private var lastAlive = Date.distantPast
    private var lastHostCheck = Date.distantPast
    private var lastSymbolPoll = Date.distantPast
    private var vcPortCached = false
    private var fcPortCached = false
    private var dcPortCached = false
    private var pcPortCached = false
    private var blPortCached = false
    private var lastBlenderPoll = Date.distantPast
    private var lastHostPoll = Date.distantPast

    var resources: URL { Bundle.main.resourceURL ?? URL(fileURLWithPath: ".") }
    var pluginFile: URL { resources.appendingPathComponent("Overcraft.wasm") }
    var panelFile: URL { resources.appendingPathComponent("Overcraft.jsx") }

    func start() {
        applyControlPortEnvironment()
        launchAtLogin = SMAppService.mainApp.status == .enabled
        // The design app in front last is the source of the palette and the EffectCraft import.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.localizedName ?? ""
            if ["VectorCraft", "FigCraft", "DesignCraft", "PhotoCraft"].contains(app) { self?.lastSource = app }
        }
        queue.async {
            self.pluginStamp = self.pluginSettingsDate()
            self.panelRequestSeq = self.panelRequest()?.seq
            self.refreshHosts()
        }
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.queue.async { self?.tick() }
        }
    }

    // MARK: Watching

    private func tick() {
        if busy { return }
        // 1. The VectorCraft plug-in ran: its settings file changed.
        let stamp = pluginSettingsDate()
        if let stamp, stamp != pluginStamp {
            pluginStamp = stamp
            let center = Bridge.panelOptions()["center"] as? Bool ?? true
            switch pluginCommand() {
            case "panel":
                // The docked Overcraft tab when it is installed, else the floating palette.
                if vcLibrary, (try? vc("window.symbolLibrary", ["library": "Overcraft"])) != nil {
                } else { DispatchQueue.main.async { self.showPalette?() } }
            case "separate":
                if vcPortCached { perform("split", source: "VectorCraft") }
                else { run(center: center, separate: true, fromPlugin: true, seq: NSNull()) }
            default:
                if vcPortCached { perform("push", source: "VectorCraft") }
                else { run(center: center, separate: true, fromPlugin: true, seq: NSNull()) }
            }
        }
        // 1b. A button of the Overcraft panel in VectorCraft was clicked: the symbol
        //     library panel added an "Overcraft · …" symbol to the document.
        if vcPortCached, Date().timeIntervalSince(lastSymbolPoll) > 0.3 {
            lastSymbolPoll = Date()
            pollPanelButtons()
        }
        // 1c. FigCraft's Overcraft panel and DesignCraft's Overcraft library.
        if Date().timeIntervalSince(lastHostPoll) > 0.3 {
            lastHostPoll = Date()
            if fcPortCached { pollFigCraft() }
            if dcPortCached { pollDesignCraft() }
            if pcPortCached { pollPhotoCraft() }
        }
        // 1d. The Blender add-on's buttons: always sent to Blender, from VectorCraft when it is open.
        if blPortCached, Date().timeIntervalSince(lastBlenderPoll) > 0.4 {
            lastBlenderPoll = Date()
            for req in BlenderLink.pending() {
                guard let action = req["action"] as? String else { continue }
                if action == "toEffectCraft" {
                    sendBlender3D(req)
                } else if Engine.blenderActions.contains(action) {
                    let src = vcPortCached ? "VectorCraft" : lastSource
                    perform(action, source: src, toBlender: true)
                }
            }
        }
        // 2. The EffectCraft panel asked for an import (from the design app used last).
        if let req = panelRequest(), req.seq != panelRequestSeq {
            panelRequestSeq = req.seq
            // "pull" is the old panel's import; every other request names an Overcraft action.
            let action = req.action == "pull" ? "push" : req.action
            if !action.isEmpty { perform(action, source: lastSource, center: req.center, seq: req.seq, toBlender: false) }
        }
        // 3. Tell the panel Overcraft is here, and refresh host state.
        if Date().timeIntervalSince(lastAlive) > 4 {
            lastAlive = Date()
            Bridge.heartbeat(connected: true)
            Bridge.tellPanel("source", lastSource)   // the panel's first tile shows it
        }
        if Date().timeIntervalSince(lastHostCheck) > 3 { refreshHosts() }
    }

    private func run(center: Bool, separate: Bool = false, fromPlugin: Bool, seq: Any) {
        busy = true
        DispatchQueue.main.async { self.working = true }
        defer { busy = false; DispatchQueue.main.async { self.working = false } }
        do {
            let msg = try Bridge.transfer(center: center, separate: separate, fromPlugin: fromPlugin)
            report(true, msg, seq: seq)
        } catch {
            report(false, "\(error)", seq: seq)
            if fromPlugin { NSSound.beep() }
        }
    }

    private func report(_ ok: Bool, _ msg: String, seq: Any) {
        Bridge.reportToPanel(ok: ok, msg, seq: seq)
        DispatchQueue.main.async {
            self.lastOK = ok
            self.lastMessage = msg
        }
    }

    /// Buttons of the VectorCraft panel (symbol library "Overcraft"): symbol name → action.
    /// The panel holds one button, which opens or closes the floating palette (the older
    /// one-symbol-per-action libraries still work).
    static let paletteSymbol = "Overcraft · Panneau flottant"
    static let panelButtons: [String: String] = Dictionary(uniqueKeysWithValues:
        Actions.all.map { ("Overcraft · \($0.name)", $0.id) } + [(paletteSymbol, "palette")])

    private func pollPanelButtons() {
        guard let list = try? vc("symbol.list") as? [String: Any],
              let symbols = list["symbols"] as? [[String: Any]] else { return }
        let clicked = symbols.compactMap { $0["name"] as? String }.filter { Engine.panelButtons[$0] != nil }
        guard let name = clicked.first, let action = Engine.panelButtons[name] else { return }
        // Take the button's symbol (and an instance a drag placed) out of the document again.
        _ = try? vc("symbol.delete", ["names": clicked, "expandInstances": false])
        perform(action, source: "VectorCraft")
    }

    // FigCraft: a press writes "▶ <label> · #<n> <action>" in the panel's État field.
    static let figCraftPlugin = "app.overcraft.figcraft"
    private var fcLastPress: String?

    private func pollFigCraft() {
        guard let ui = try? Control.call(Ports.figCraft, "FigCraft", method: "engine.execute",
                                         params: ["command": "plugin.ui", "params": ["id": Engine.figCraftPlugin]], timeout: 3)
                as? [String: Any],
              let status = (ui["values"] as? [String: Any])?["status"] as? String,
              let mark = status.range(of: " · #") else { return }
        let tail = String(status[mark.upperBound...])          // "<n> <action>"
        guard tail != fcLastPress else { return }
        let first = fcLastPress == nil
        fcLastPress = tail
        if first && !status.hasPrefix("▶") { return }
        guard let action = tail.split(separator: " ").last.map(String.init) else { return }
        perform(action, source: "FigCraft")
    }

    private func tellFigCraft(_ text: String) {
        _ = try? Control.call(Ports.figCraft, "FigCraft", method: "engine.execute",
                              params: ["command": "plugin.event",
                                       "params": ["id": Engine.figCraftPlugin, "control": "status", "value": text]], timeout: 5)
    }

    // DesignCraft: Place in the Library panel puts an object labelled "overcraft:<action>".
    private var dcItemCount = -1
    private var dcSelection: [Any] = []

    private func pollDesignCraft() {
        guard let info = try? Control.call(Ports.designCraft, "DesignCraft", method: "engine.execute",
                                           params: ["command": "document.inspect", "params": [:]], timeout: 3)
                as? [String: Any] else { return }
        let count = (info["spreads"] as? [[String: Any]] ?? []).reduce(0) { $0 + (($1["items"] as? [Any])?.count ?? 0) }
        let selection = (info["selection"] as? [String: Any])?["items"] as? [Any] ?? []
        guard dcItemCount >= 0, count > dcItemCount else {
            dcItemCount = count
            dcSelection = selection   // what the user selected before a Place
            return
        }
        // Something was added: is it an Overcraft button?
        let dc = DesignCraftSource()
        var clicked: String? = nil
        var removed = 0
        for action in Actions.all.map(\.id) {
            let found = try? dc.call("object.findByLabel", ["label": "overcraft:\(action)"])
            let ids = (found as? [Any]) ?? ((found as? [String: Any])?["ids"] as? [Any]) ?? []
            if ids.isEmpty { continue }
            _ = try? dc.call("edit.clear", ["ids": ids])
            removed += ids.count
            if clicked == nil { clicked = action }
        }
        dcItemCount = count - removed
        guard let action = clicked else {
            dcSelection = selection
            return
        }
        dc.setSelection(dcSelection)
        perform(action, source: "DesignCraft")
    }

    // PhotoCraft: a button of the Overcraft action set (Actions panel, Button Mode) adds a
    // swatch named "overcraft:<action>"; Overcraft deletes it and runs the action.
    private func pollPhotoCraft() {
        guard let list = try? Control.call(Ports.photoCraft, "PhotoCraft", method: "engine.execute",
                                           params: ["command": "swatches.list", "params": [:]], timeout: 3) as? [String: Any]
        else { return }
        let names = (list["groups"] as? [[String: Any]] ?? []).flatMap { $0["swatches"] as? [[String: Any]] ?? [] }
            .compactMap { $0["name"] as? String }.filter { $0.hasPrefix("overcraft:") }
        guard let first = names.first else { return }
        _ = try? PhotoCraftActions.pc("swatches.delete", ["swatch": names])
        perform(String(first.dropFirst("overcraft:".count)), source: "PhotoCraft")
    }

    /// Builds (or rebuilds) the "Overcraft" action set: one action per visible button,
    /// coloured for the Actions panel's Button Mode.
    func buildPhotoCraftActions(hidden: Set<String>) throws {
        let colors = ["push": "violet", "combine": "orange", "sequence": "red", "newcomp": "green",
                      "importdoc": "green", "guides": "yellow", "swatches": "yellow", "setup": "gray"]
        let list = (try PhotoCraftActions.pc("actions.list") as? [String: Any])?["actions"] as? [[String: Any]] ?? []
        for a in list where a["set"] as? String == "Overcraft" {
            _ = try? PhotoCraftActions.pc("actions.delete", ["action": a["name"] ?? ""])
        }
        let sets = (try PhotoCraftActions.pc("actions.list") as? [String: Any])?["sets"] as? [String] ?? []
        if !sets.contains("Overcraft") { _ = try PhotoCraftActions.pc("actions.newSet", ["name": "Overcraft"]) }
        for action in PhotoCraftActions.all where !hidden.contains(action.id) {
            let name = "Overcraft · \(action.name)"
            _ = try PhotoCraftActions.pc("actions.record", ["name": name, "set": "Overcraft"])
            _ = try PhotoCraftActions.pc("actions.stop")
            _ = try PhotoCraftActions.pc("actions.insert", ["action": name, "id": "swatches.add",
                                                            "params": ["color": "#000000", "name": "overcraft:\(action.id)"]])
            _ = try PhotoCraftActions.pc("actions.setColor", ["action": name, "color": colors[action.id] ?? ""])
        }
    }

    func installBlender() {
        queue.async {
            do { self.report(true, try BlenderLink.install(from: self.resources), seq: NSNull()) }
            catch { self.report(false, "Blender : \(error)", seq: NSNull()) }
            self.refreshHosts()
        }
    }

    func uninstallBlender() {
        queue.async { BlenderLink.uninstall(); self.report(true, "Plug-in Blender retiré.", seq: NSNull()); self.refreshHosts() }
    }

    func openBlender() { NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Blender.app")) }

    func installPhotoCraftActions() {
        queue.async {
            do {
                guard Control.isOpen(Ports.photoCraft) else {
                    throw OCError("Ouvre PhotoCraft (connecté) puis clique à nouveau sur Installer.")
                }
                try self.buildPhotoCraftActions(hidden: self.hidden["PhotoCraft"] ?? [])
                UserDefaults.standard.set(true, forKey: "pcActionsInstalled")
                self.report(true, "Actions PhotoCraft installées : Fenêtre › Actions › Overcraft (mode Boutons).", seq: NSNull())
            } catch { self.report(false, "Actions PhotoCraft : \(error)", seq: NSNull()) }
            self.refreshHosts()
        }
    }

    func uninstallPhotoCraftActions() {
        queue.async {
            try? self.buildPhotoCraftActions(hidden: Set(PhotoCraftActions.all.map(\.id)))
            UserDefaults.standard.set(false, forKey: "pcActionsInstalled")
            self.refreshHosts()
        }
    }

    /// The design app used last (VectorCraft, FigCraft or DesignCraft): the source for the
    /// palette, the menu and the EffectCraft panel's import.
    var lastSource: String {
        get { UserDefaults.standard.string(forKey: "lastSource") ?? "VectorCraft" }
        set { UserDefaults.standard.set(newValue, forKey: "lastSource") }
    }

    /// The Blender add-on's "Envoyer vers EffectCraft": its 3D export into EffectCraft.
    private func sendBlender3D(_ req: [String: Any]) {
        busy = true
        DispatchQueue.main.async { self.working = true }
        defer { busy = false; DispatchQueue.main.async { self.working = false } }
        do {
            guard Control.isOpen(Ports.effectCraft) else { throw OCError("EffectCraft n'est pas ouvert avec Overcraft.") }
            let msg = try Blender3D.run(req)
            report(true, msg, seq: NSNull())
            BlenderLink.status(true, msg)
        } catch {
            report(false, "\(error)", seq: NSNull())
            BlenderLink.status(false, "\(error)")
            NSSound.beep()
        }
    }

    /// Runs one Overcraft action on the engine queue's thread.
    /// toBlender nil: follows the palette's target (EffectCraft or Blender).
    private func perform(_ action: String, source: String? = nil, center: Bool? = nil, seq: Any = NSNull(), toBlender: Bool? = nil) {
        let app = source ?? lastSource
        let blender = Engine.blenderActions.contains(action) && (toBlender ?? (target == "Blender"))
        if action == "palette" {
            DispatchQueue.main.async { PaletteController.shared.toggle() }
            return
        }
        if action == "help" {
            DispatchQueue.main.async { self.openHelp() }
            report(true, "Aide ouverte.", seq: seq)
            return
        }
        if action == "setup" {
            DispatchQueue.main.async { (NSApp.delegate as? AppDelegate)?.showSetup() }
            report(true, "Setup ouvert.", seq: seq)
            if app == "FigCraft" { tellFigCraft("Setup ouvert.") }
            return
        }
        busy = true
        DispatchQueue.main.async { self.working = true }
        defer { busy = false; DispatchQueue.main.async { self.working = false } }
        let c = center ?? (Bridge.panelOptions()["center"] as? Bool ?? true)
        do {
            let msg: String
            if blender {
                msg = try BlenderLink.send(action, app: app)
            } else if ["pushvc", "newdoc"].contains(action) {   // EffectCraft → VectorCraft
                msg = try ToVectorCraft.run(action, center: c)
            } else {
                msg = try Actions.run(action, center: c, app: app)
            }
            report(true, msg, seq: seq)
            if blender { BlenderLink.status(true, msg) }
            if app == "FigCraft" { tellFigCraft("✓ " + msg) }
        } catch {
            report(false, "\(error)", seq: seq)
            if blender && blPortCached { BlenderLink.status(false, "\(error)") }
            if app == "FigCraft" { tellFigCraft("⚠ \(error)") }
            NSSound.beep()
        }
    }

    /// Runs an action from the palette, the menu or a URL.
    func runAction(_ action: String) {
        queue.async { if !self.busy { self.perform(action) } }
    }

    /// The plug-in command that ran last: setting `last` = "<counter>:<command>".
    /// VectorCraft keeps each setting's bytes base64-encoded in settings.json.
    private func pluginCommand() -> String {
        let file = Paths.vcStorage.appendingPathComponent("settings.json")
        guard let data = try? Data(contentsOf: file),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = obj["last"] as? String else { return "push" }
        let text = Data(base64Encoded: raw).flatMap { String(data: $0, encoding: .utf8) } ?? raw
        return text.split(separator: ":").last.map(String.init) ?? "push"
    }

    private func pluginSettingsDate() -> Date? {
        let file = Paths.vcStorage.appendingPathComponent("settings.json")
        return (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    private func panelRequest() -> (seq: String, action: String, center: Bool)? {
        guard let raw = Bridge.panelSetting("request"), let d = raw.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return ("\(o["seq"] ?? "")", o["action"] as? String ?? "", o["center"] as? Bool ?? true)
    }

    // MARK: Hosts

    func refreshHosts() {
        lastHostCheck = Date()
        let apps = NSWorkspace.shared.runningApplications.compactMap { $0.localizedName }
        let vcRunning = apps.contains("VectorCraft")
        let ecRunning = apps.contains("EffectCraft")
        let vcPort = vcRunning && Control.isOpen(Ports.vectorCraft)
        let ecPort = ecRunning && Control.isOpen(Ports.effectCraft)
        let vcPlugin = pluginInstalled(portOpen: vcPort)
        let ecPanel = FileManager.default.fileExists(atPath: Paths.ecPanel.path)
        let vcLibrary = FileManager.default.fileExists(atPath: Paths.vcLibrary.path)
        let fcRunning = apps.contains("FigCraft"), dcRunning = apps.contains("DesignCraft")
        let fcPort = fcRunning && Control.isOpen(Ports.figCraft)
        let dcPort = dcRunning && Control.isOpen(Ports.designCraft)
        var fcPlugin = FileManager.default.fileExists(atPath: Paths.fcPluginFolder.path)
        if fcPort, let r = try? FigCraftSource().call("plugin.list") as? [String: Any],
           let list = r["plugins"] as? [[String: Any]] {
            fcPlugin = list.contains { $0["id"] as? String == Engine.figCraftPlugin }
        }
        let dcLibrary = FileManager.default.fileExists(atPath: Paths.dcLibrary.path)
        let pcRunning = apps.contains("PhotoCraft")
        let pcPort = pcRunning && Control.isOpen(Ports.photoCraft)
        var pcActions = UserDefaults.standard.bool(forKey: "pcActionsInstalled")
        if pcPort, let r = try? PhotoCraftActions.pc("actions.list") as? [String: Any] {
            pcActions = (r["actions"] as? [[String: Any]] ?? []).contains { $0["set"] as? String == "Overcraft" }
        }
        let blRunning = apps.contains("Blender")
        let blPort = blRunning && BlenderLink.isOpen
        let blInstalled = BlenderLink.installed
        vcPortCached = vcPort; fcPortCached = fcPort; dcPortCached = dcPort; pcPortCached = pcPort; blPortCached = blPort
        DispatchQueue.main.async {
            self.vcRunning = vcRunning; self.ecRunning = ecRunning
            self.vcPort = vcPort; self.ecPort = ecPort
            self.vcPlugin = vcPlugin; self.ecPanel = ecPanel; self.vcLibrary = vcLibrary
            self.fcRunning = fcRunning; self.fcPort = fcPort; self.fcPlugin = fcPlugin
            self.dcRunning = dcRunning; self.dcPort = dcPort; self.dcLibrary = dcLibrary
            self.pcRunning = pcRunning; self.pcPort = pcPort; self.pcActions = pcActions
            self.blPort = blPort; self.blInstalled = blInstalled
        }
    }

    private func pluginInstalled(portOpen: Bool) -> Bool {
        if portOpen, let r = try? vc("plugin.list") as? [String: Any],
           let list = r["plugins"] as? [[String: Any]] {
            return list.contains { $0["id"] as? String == Paths.pluginID }
        }
        // Without the port: an installed module in the Plug-ins folder holds our id.
        let folder = Paths.vcPlugins
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let needle = Data(Paths.pluginID.utf8)
        return files.filter { $0.hasSuffix(".wasm") }.contains {
            (try? Data(contentsOf: folder.appendingPathComponent($0)))?.range(of: needle) != nil
        }
    }

    // MARK: Actions

    /// center nil: the option the EffectCraft panel keeps (default on).
    func pushNow(center: Bool? = nil, separate: Bool = false) {
        queue.async {
            if self.busy { return }
            let c = center ?? (Bridge.panelOptions()["center"] as? Bool ?? true)
            self.run(center: c, separate: separate, fromPlugin: false, seq: NSNull())
        }
    }

    /// Opens the Overcraft panel in EffectCraft (Window › Overcraft).
    func openEffectCraftPanel() {
        queue.async {
            do { _ = try ec("window.scriptPanel", ["name": "Overcraft/Overcraft.jsx"]) }
            catch { self.report(false, "\(error)", seq: NSNull()) }
        }
    }

    /// Opens VectorCraft's own install dialog for the plug-in (VectorCraft asks the user to approve it).
    func installPlugin() {
        open(app: "VectorCraft", port: Ports.vectorCraft, file: pluginFile)
    }

    var libraryFile: URL { resources.appendingPathComponent("Overcraft.vectorcraft") }

    /// Installs the Overcraft panel of VectorCraft: a symbol library in the User Defined folder
    /// (Window › Symbol Libraries › Overcraft), opened as a persistent tab beside Properties.
    func installLibrary() {
        queue.async {
            do {
                let fm = FileManager.default
                try fm.createDirectory(at: Paths.vcLibrary.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: Paths.vcLibrary.path) { try fm.removeItem(at: Paths.vcLibrary) }
                try fm.copyItem(at: self.libraryFile, to: Paths.vcLibrary)
                if Control.isOpen(Ports.vectorCraft) {
                    _ = try? vc("symbol.libraries")   // rescans the User Defined folder
                    let opened = try vc("window.symbolLibrary", ["library": "Overcraft"]) as? [String: Any]
                    if let panel = opened?["panel"] {
                        _ = try? vc("ui.libraryPanel", ["panel": panel, "view": "largeThumb",
                                                         "showFind": false, "persistent": true])
                        _ = try? vc("window.panel.dock", ["panel": panel, "anchor": "properties", "zone": "tab"])
                    }
                }
                self.report(true, "Panneau VectorCraft installé : Fenêtre › Bibliothèques de symboles › Overcraft.", seq: NSNull())
            } catch {
                self.report(false, "Panneau VectorCraft : \(error)", seq: NSNull())
            }
            self.refreshHosts()
        }
    }

    func uninstallLibrary() {
        queue.async {
            _ = try? vc("window.symbolLibrary", ["library": NSNull()])
            try? FileManager.default.removeItem(at: Paths.vcLibrary)
            self.refreshHosts()
        }
    }

    func uninstallPlugin() {
        queue.async {
            do { _ = try vc("plugin.remove", ["id": Paths.pluginID]) }
            catch { self.report(false, "Désinstallation : \(error)", seq: NSNull()) }
            self.refreshHosts()
        }
    }

    func installPanel() {
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: Paths.ecPanelFolder, withIntermediateDirectories: true)
            if fm.fileExists(atPath: Paths.ecPanel.path) { try fm.removeItem(at: Paths.ecPanel) }
            try fm.copyItem(at: panelFile, to: Paths.ecPanel)
            try embedAppIcons(in: Paths.ecPanel)
            report(true, "Panneau installé : EffectCraft › Fenêtre › Overcraft.", seq: NSNull())
            queue.async {
                _ = try? ec("window.scriptPanel", ["name": "Overcraft/Overcraft.jsx"])
                self.refreshHosts()
            }
        } catch {
            report(false, "Installation du panneau : \(error.localizedDescription)", seq: NSNull())
        }
    }

    /// Puts the source apps' icons (from their bundles in /Applications) into the installed panel.
    private func embedAppIcons(in file: URL) throws {
        var entries: [String] = []
        for app in ["VectorCraft", "FigCraft", "DesignCraft", "PhotoCraft"] {
            guard let icon = AppIcon.load(app) else { continue }
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 96, pixelsHigh: 96, bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            icon.draw(in: NSRect(x: 0, y: 0, width: 96, height: 96))
            NSGraphicsContext.restoreGraphicsState()
            guard let png = rep.representation(using: .png, properties: [:]) else { continue }
            let lit = png.map { String(format: "\\x%02x", $0) }.joined()
            entries.append("\"\(app)\": \"\(lit)\"")
        }
        var text = try String(contentsOf: file, encoding: .utf8)
        text = text.replacingOccurrences(of: "//@@APPICONS@@", with: "var Overcraft_APPICONS = {" + entries.joined(separator: ", ") + "};")
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    func uninstallPanel() {
        try? FileManager.default.removeItem(at: Paths.ecPanelFolder)
        queue.async { self.refreshHosts() }
    }

    func openVectorCraft() { open(app: "VectorCraft", port: Ports.vectorCraft, file: nil) }
    func openFigCraft() { open(app: "FigCraft", port: Ports.figCraft, file: nil) }
    func openDesignCraft() { open(app: "DesignCraft", port: Ports.designCraft, file: nil) }
    func openPhotoCraft() { open(app: "PhotoCraft", port: Ports.photoCraft, file: nil) }

    /// FigCraft: imports the Overcraft plug-in (a copy kept in Overcraft's support folder)
    /// and opens its panel (Plugins › Overcraft).
    func installFigCraftPlugin() {
        queue.async {
            do {
                let fm = FileManager.default
                try fm.createDirectory(at: Paths.fcPluginFolder, withIntermediateDirectories: true)
                for f in ["figcraft-plugin.json", "overcraft_figcraft.wasm"] {
                    let dst = Paths.fcPluginFolder.appendingPathComponent(f)
                    if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
                    try fm.copyItem(at: self.resources.appendingPathComponent("FigCraft/\(f)"), to: dst)
                }
                let fc = FigCraftSource()
                guard Control.isOpen(Ports.figCraft) else {
                    throw OCError("Ouvre FigCraft (connecté) puis clique à nouveau sur Installer.")
                }
                _ = try fc.call("plugin.import", ["path": Paths.fcPluginFolder.appendingPathComponent("figcraft-plugin.json").path])
                _ = try fc.call("plugin.run", ["id": Engine.figCraftPlugin, "command": "panel"])
                self.report(true, "Plug-in FigCraft installé : Plug-ins › Overcraft.", seq: NSNull())
            } catch { self.report(false, "Plug-in FigCraft : \(error)", seq: NSNull()) }
            self.refreshHosts()
        }
    }

    func uninstallFigCraftPlugin() {
        queue.async {
            _ = try? FigCraftSource().call("plugin.remove", ["id": Engine.figCraftPlugin])
            try? FileManager.default.removeItem(at: Paths.fcPluginFolder)
            self.refreshHosts()
        }
    }

    /// DesignCraft: opens the Overcraft object library in the Library panel, docked as a tab.
    func installDesignCraftLibrary() {
        queue.async {
            do {
                let fm = FileManager.default
                try fm.createDirectory(at: Paths.dcLibrary.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: Paths.dcLibrary.path) { try fm.removeItem(at: Paths.dcLibrary) }
                try fm.copyItem(at: self.resources.appendingPathComponent("Overcraft.dclib"), to: Paths.dcLibrary)
                try self.openDesignCraftLibrary()
                self.report(true, "Bibliothèque DesignCraft installée : panneau Bibliothèque › Place.", seq: NSNull())
            } catch { self.report(false, "Bibliothèque DesignCraft : \(error)", seq: NSNull()) }
            self.refreshHosts()
        }
    }

    func openDesignCraftLibrary() throws {
        guard Control.isOpen(Ports.designCraft) else {
            throw OCError("Ouvre DesignCraft (connecté) puis clique à nouveau sur Installer.")
        }
        let dc = DesignCraftSource()
        _ = try dc.call("library.open", ["path": Paths.dcLibrary.path])
        _ = try? dc.call("window.panel.dock", ["panel": "library", "anchor": "properties", "zone": "tab"])
        _ = try? dc.call("window.panel.activate", ["panel": "library"])
    }

    // MARK: Button visibility (Hosts page)

    /// Hidden buttons per source app, by action id.
    @Published var hidden: [String: Set<String>] = {
        var out: [String: Set<String>] = [:]
        for app in ["VectorCraft", "FigCraft", "DesignCraft", "PhotoCraft"] {
            out[app] = Set(UserDefaults.standard.stringArray(forKey: "hidden.\(app)") ?? [])
        }
        return out
    }()

    func visibleActions(_ app: String) -> [(id: String, name: String)] {
        Actions.actionsFor(app).filter { !(hidden[app] ?? []).contains($0.id) }
    }

    /// Saves the Hosts page and rebuilds each app's Overcraft panel with the buttons kept.
    func saveVisibility(_ new: [String: Set<String>]) {
        hidden = new
        for (app, set) in new { UserDefaults.standard.set(Array(set).sorted(), forKey: "hidden.\(app)") }
        queue.async {
            var notes: [String] = []
            for app in ["VectorCraft", "FigCraft", "DesignCraft", "PhotoCraft"] {
                do { try self.applyVisibility(app, hidden: new[app] ?? []) }
                catch { notes.append("\(app) : \(error)") }
            }
            self.report(notes.isEmpty, notes.isEmpty ? "Boutons enregistrés." : notes.joined(separator: " · "), seq: NSNull())
        }
    }

    private func applyVisibility(_ app: String, hidden: Set<String>) throws {
        let keep = Actions.all.filter { !hidden.contains($0.id) }
        switch app {
        case "PhotoCraft":
            guard pcActions, Control.isOpen(Ports.photoCraft) else { return }
            try buildPhotoCraftActions(hidden: hidden)
        case "FigCraft":
            guard Control.isOpen(Ports.figCraft) else { return }   // applied when the panel next asks
            _ = try FigCraftSource().call("plugin.event", ["id": Engine.figCraftPlugin, "control": "status",
                                                           "value": "config:hide=" + hidden.sorted().joined(separator: ",")])
        case "DesignCraft":
            guard FileManager.default.fileExists(atPath: Paths.dcLibrary.path) else { return }
            try? FileManager.default.removeItem(at: Paths.dcLibrary)
            try FileManager.default.copyItem(at: resources.appendingPathComponent("Overcraft.dclib"), to: Paths.dcLibrary)
            guard Control.isOpen(Ports.designCraft) else { return }
            let dc = DesignCraftSource()
            _ = try dc.call("library.open", ["path": Paths.dcLibrary.path])
            let ids = Actions.all.map(\.id)   // library rows are in Actions order
            for (index, id) in ids.enumerated().reversed() where hidden.contains(id) {
                _ = try dc.call("library.remove", ["index": index])
            }
        case "VectorCraft":   // its panel only opens the palette, which shows the visible buttons
            DispatchQueue.main.async { self.objectWillChange.send() }
            return
        default:   // (unused) VectorCraft's older panel: save the library again with the buttons kept
            guard FileManager.default.fileExists(atPath: Paths.vcLibrary.path), Control.isOpen(Ports.vectorCraft) else { return }
            let full = resources.appendingPathComponent("Overcraft.vectorcraft")
            _ = try vc("document.open", ["path": full.path])
            defer {
                if let r = try? vc("file.close") as? [String: Any], r["pending"] != nil {
                    _ = try? Control.call(Ports.vectorCraft, "VectorCraft", method: "ui.dialog.set",
                                          params: ["field": "discard", "value": true, "action": "confirm"])
                }
            }
            _ = try vc("symbol.saveLibrary", ["names": keep.map { "Overcraft · \($0.name)" }, "name": "Overcraft", "user": true])
            _ = try? vc("symbol.libraries")
            _ = try? vc("ui.libraryPanel", ["panel": "library:symbols:user/Overcraft.vectorcraft", "library": "Overcraft"])
        }
    }

    /// Apps connected now, with their version, for the Hosts page.
    var connectedApps: [(name: String, version: String)] {
        let ports: [(String, Bool)] = [("VectorCraft", vcPort), ("FigCraft", fcPort), ("DesignCraft", dcPort),
                                       ("PhotoCraft", pcPort), ("EffectCraft", ecPort), ("Blender", blPort)]
        return ports.filter(\.1).map { app, _ in
            let v = Bundle(url: URL(fileURLWithPath: "/Applications/\(app).app"))?
                .infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
            return (app, v)
        }
    }

    /// The design app the palette sends from is connected.
    var sourcePort: Bool {
        switch lastSource {
        case "FigCraft": return fcPort
        case "DesignCraft": return dcPort
        case "PhotoCraft": return pcPort
        default: return vcPort
        }
    }

    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"

    func openHelp() {
        let readme = resources.appendingPathComponent("README.md")
        NSWorkspace.shared.open(readme)
    }

    func revealSupportFolder() {
        try? FileManager.default.createDirectory(at: Paths.overcraftSupport, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([Paths.overcraftSupport])
    }

    /// Forgets Overcraft's own preferences (visibility, last source, palette); the
    /// extensions installed in the apps stay.
    func resetSettings() {
        if let id = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: id) }
        hidden = ["VectorCraft": [], "FigCraft": [], "DesignCraft": [], "PhotoCraft": []]
        report(true, "Réglages réinitialisés.", seq: NSNull())
    }

    func uninstallDesignCraftLibrary() {
        try? FileManager.default.removeItem(at: Paths.dcLibrary)
        queue.async { self.refreshHosts() }
    }
    func openEffectCraft() { open(app: "EffectCraft", port: Ports.effectCraft, file: nil) }

    /// Opens an app with its control port. A copy already running without the port keeps running as it is.
    private func open(app: String, port: UInt16, file: URL?) {
        let ws = NSWorkspace.shared
        guard let appURL = ws.urlForApplication(withBundleIdentifier: bundleID(app))
                ?? URL(string: "file:///Applications/\(app).app") else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.arguments = ["--control", "\(port)"]
        if app == "PhotoCraft" {
            config.arguments += ["--control-token-file", Paths.pcToken.path,
                                 "--automation-write-root", Paths.pcExchange.path,
                                 "--automation-read-root", Paths.pcExchange.path]
        }
        config.activates = true
        let done: (NSRunningApplication?, Error?) -> Void = { _, err in
            if let err { self.report(false, "\(app) : \(err.localizedDescription)", seq: NSNull()) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.queue.async { self.refreshHosts() } }
        }
        if let file {
            ws.open([file], withApplicationAt: appURL, configuration: config, completionHandler: done)
        } else {
            ws.openApplication(at: appURL, configuration: config, completionHandler: done)
        }
    }

    private func bundleID(_ app: String) -> String {
        let url = URL(fileURLWithPath: "/Applications/\(app).app")
        return Bundle(url: url)?.bundleIdentifier ?? app
    }

    // MARK: Settings

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            report(false, "Lancement à l'ouverture de session : \(error.localizedDescription)", seq: NSNull())
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func setAutoControlPort(_ on: Bool) {
        autoControlPort = on
        UserDefaults.standard.set(on, forKey: "autoControlPort")
        applyControlPortEnvironment()
    }

    func setAutoControlPortFC(_ on: Bool) {
        autoControlPortFC = on
        UserDefaults.standard.set(on, forKey: "autoControlPortFC")
        applyControlPortEnvironment()
    }

    func setAutoControlPortDC(_ on: Bool) {
        autoControlPortDC = on
        UserDefaults.standard.set(on, forKey: "autoControlPortDC")
        applyControlPortEnvironment()
    }

    func setAutoControlPortVC(_ on: Bool) {
        autoControlPortVC = on
        UserDefaults.standard.set(on, forKey: "autoControlPortVC")
        applyControlPortEnvironment()
    }

    /// Both apps read their port from the environment at launch
    /// (EFFECTCRAFT_CONTROL_PORT, VECTORCRAFT_CONTROL_PORT): with it in the session's
    /// environment, the app opened from the Dock or Finder has its port.
    private func applyControlPortEnvironment() {
        launchctl(autoControlPort, "EFFECTCRAFT_CONTROL_PORT", Ports.effectCraft)
        launchctl(autoControlPortVC, "VECTORCRAFT_CONTROL_PORT", Ports.vectorCraft)
        launchctl(autoControlPortFC, "FIGCRAFT_CONTROL_PORT", Ports.figCraft)
        launchctl(autoControlPortDC, "DESIGNCRAFT_CONTROL_PORT", Ports.designCraft)
        // PhotoCraft authenticates its control channel: a token file of Overcraft's own
        // (PhotoCraft creates it, mode 0600) and an exchange folder it may write in.
        try? FileManager.default.createDirectory(at: Paths.pcExchange, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Paths.pcFolder.path)
        launchctl(autoControlPortPC, "PHOTOCRAFT_CONTROL_PORT", Ports.photoCraft)
        setenv(autoControlPortPC, "PHOTOCRAFT_CONTROL_TOKEN_FILE", Paths.pcToken.path)
        setenv(autoControlPortPC, "PHOTOCRAFT_AUTOMATION_WRITE_ROOT", Paths.pcExchange.path)
        setenv(autoControlPortPC, "PHOTOCRAFT_AUTOMATION_READ_ROOT", Paths.pcExchange.path)
    }

    private func setenv(_ on: Bool, _ name: String, _ value: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = on ? ["setenv", name, value] : ["unsetenv", name]
        try? p.run()
        p.waitUntilExit()
    }

    func setAutoControlPortPC(_ on: Bool) {
        autoControlPortPC = on
        UserDefaults.standard.set(on, forKey: "autoControlPortPC")
        applyControlPortEnvironment()
    }

    private func launchctl(_ on: Bool, _ name: String, _ port: UInt16) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = on ? ["setenv", name, "\(port)"] : ["unsetenv", name]
        try? p.run()
        p.waitUntilExit()
    }
}
