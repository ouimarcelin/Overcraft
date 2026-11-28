// Palette.swift: the Overcraft panel for VectorCraft.
// VectorCraft has no panel API yet, so Overcraft shows this floating palette over
// VectorCraft's window: it never takes the focus from VectorCraft, shows only while
// VectorCraft (or Overcraft) is in front, and keeps its place.
import AppKit
import SwiftUI

final class PaletteController: NSObject {
    static let shared = PaletteController()

    private var panel: NSPanel?
    private let vectorCraftID = Bundle(url: URL(fileURLWithPath: "/Applications/VectorCraft.app"))?
        .bundleIdentifier ?? "VectorCraft"

    /// The user's choice: the palette is open (it still hides while another app is in front).
    private var isOpen: Bool {
        get { UserDefaults.standard.bool(forKey: "paletteOpen") }
        set { UserDefaults.standard.set(newValue, forKey: "paletteOpen") }
    }

    /// Apps the palette floats over. DesignCraft gets it by default: its Library panel can only list names.
    static var hosts: Set<String> {
        var h: Set<String> = ["VectorCraft"]
        if UserDefaults.standard.object(forKey: "paletteDesignCraft") as? Bool ?? true { h.insert("DesignCraft") }
        return h
    }

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        if isOpen { updateVisibility() }
    }

    func show() {
        isOpen = true
        makePanel()
        panel?.orderFrontRegardless()
    }

    func toggle() { isOpen && panel?.isVisible == true ? close() : show() }

    func close() {
        isOpen = false
        panel?.orderOut(nil)
    }

    @objc private func appActivated(_ note: Notification) {
        let app = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.localizedName
        if app == "DesignCraft", PaletteController.hosts.contains("DesignCraft"), !isOpen { show() }
        updateVisibility()
    }

    private func updateVisibility() {
        guard isOpen else { return }
        let front = NSWorkspace.shared.frontmostApplication
        let ours = front?.bundleIdentifier == Bundle.main.bundleIdentifier
        let host = PaletteController.hosts.contains(front?.localizedName ?? "")
        if ours || host {
            makePanel()
            panel?.orderFrontRegardless()
        } else {
            panel?.orderOut(nil)
        }
    }

    private func makePanel() {
        if panel != nil { return }
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 260),
                        styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel, .hudWindow],
                        backing: .buffered, defer: false)
        p.title = "Overcraft"
        p.level = .floating
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        let host = NSHostingView(rootView: PaletteView().environmentObject(Engine.shared))
        p.contentView = host   // the window follows the content's size (SYSTÈME open or folded)
        p.setContentSize(host.fittingSize)
        p.delegate = self
        if !p.setFrameUsingName("OvercraftPalette2") {
            if let screen = NSScreen.main?.visibleFrame {
                p.setFrameOrigin(NSPoint(x: screen.maxX - 560 - 340, y: screen.minY + 120))
            }
        }
        p.setFrameAutosaveName("OvercraftPalette2")
        panel = p
    }
}

extension PaletteController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) { isOpen = false }
}

// MARK: Content
// Laid out like Overlord's panel: one row of buttons (EffectCraft first), then a SYSTEM
// section (image export folder and scale, Setup, Help) and a footer.

struct PaletteView: View {
    @EnvironmentObject var engine: Engine
    @AppStorage("paletteSystemOpen") private var systemOpen = true
    @State private var relative = true
    @State private var folder = "./Overcraft"
    @State private var scale = "2.00"

    /// The row, in Overlord's order. "pushvc" and "newdoc" bring EffectCraft back into VectorCraft.
    static let order = ["push", "update", "split", "newcomp", "importdoc", "swatches", "guides", "pushvc", "newdoc"]
    static let names: [String: String] = [
        "pushvc": "Envoyer les calques de forme sélectionnés d'EffectCraft vers VectorCraft",
        "newdoc": "Nouveau document VectorCraft à la taille de la compo EffectCraft",
    ]

    private var buttons: [(id: String, name: String)] {
        let visible = engine.visibleActions(engine.lastSource)
        return Self.order.compactMap { id in
            if let n = Self.names[id] { return (id, n) }
            return visible.first { $0.id == id }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Where the shapes go: EffectCraft (layers) or Blender (curves / meshes).
            HStack(spacing: 8) {
                Text("Envoyer vers").font(.system(size: 12)).foregroundStyle(.secondary)
                ForEach(["EffectCraft", "Blender"], id: \.self) { app in
                    TargetChip(app: app, selected: engine.target == app,
                               connected: app == "Blender" ? engine.blPort : engine.ecPort) { engine.target = app }
                }
                Spacer()
            }
            .padding(.horizontal, 10).padding(.top, 10)

            HStack(spacing: 6) {
                PaletteButton(help: "Transférer la sélection vers \(engine.target)") {
                    if let icon = engine.target == "Blender" ? AppIcon.load("Blender") : AppIcon.effectCraft {
                        Image(nsImage: icon).resizable().interpolation(.high).frame(width: 38, height: 38)
                    }
                } action: { engine.runAction("push") }
                ForEach(buttons, id: \.id) { b in
                    if b.id == "push" { TransferButton() } else {
                        let usable = engine.target != "Blender" || Engine.blenderActions.contains(b.id)
                        PaletteButton(help: usable ? b.name : "\(b.name) (EffectCraft seulement)") { PaletteIcon(id: b.id) } action: { engine.runAction(b.id) }
                            .disabled(!usable).opacity(usable ? 1 : 0.3)
                    }
                }
            }
            .padding(10)

            Divider().opacity(0.4)

            Button { withAnimation(.easeOut(duration: 0.15)) { systemOpen.toggle() } } label: {
                HStack {
                    Text("SYSTÈME").font(.system(size: 12, weight: .medium)).kerning(2.5)
                    Spacer()
                    Image(systemName: systemOpen ? "chevron.down" : "chevron.right").font(.system(size: 12, weight: .semibold))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.vertical, 10)

            if systemOpen {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Export d'images relatif").font(.system(size: 12)).foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Toggle("Depuis le projet EffectCraft", isOn: $relative)
                            .toggleStyle(.checkbox).font(.system(size: 12))
                            .help("Coché : le dossier est à côté du projet EffectCraft. Décoché : chemin absolu.")
                            .onChange(of: relative) { Bridge.savePanelOptions(["relative": $0]) }
                        TextField("./Overcraft", text: $folder)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { Bridge.savePanelOptions(["folder": folder]) }
                    }
                    HStack(spacing: 10) {
                        Text("Échelle d'export des images").font(.system(size: 12)).foregroundStyle(.secondary)
                        TextField("2.00", text: $scale)
                            .textFieldStyle(.roundedBorder).frame(width: 64)
                            .help("Rastériser : l'image est faite à cette échelle, puis affichée à sa taille dans EffectCraft.")
                            .onSubmit {
                                let v = Double(scale.replacingOccurrences(of: ",", with: ".")) ?? 2
                                let ok = v > 0 ? min(v, 16) : 2
                                scale = String(format: "%.2f", ok)
                                Bridge.savePanelOptions(["scale": ok])
                            }
                    }
                    Divider().opacity(0.4)
                    HStack(spacing: 8) {
                        Button { (NSApp.delegate as? AppDelegate)?.showSetup() } label: { Text("Setup").frame(maxWidth: .infinity) }
                        Button { engine.openHelp() } label: { Text("Aide").frame(maxWidth: .infinity) }
                    }
                    .controlSize(.large)
                }
                .padding(.horizontal, 14).padding(.bottom, 12)
            }

            Divider().opacity(0.4)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if engine.working { ProgressView().controlSize(.small) }
                    Text((engine.lastOK ? "" : "⚠ ") + engine.lastMessage)
                        .font(.system(size: 11))
                        .foregroundStyle(engine.lastOK ? Color.secondary : Color.orange)
                        .lineLimit(2)
                    Spacer()
                    Dot(on: engine.sourcePort, label: String(engine.lastSource.prefix(1)) + "c")
                    Dot(on: engine.ecPort, label: "Ec")
                }
                Text("Overcraft - \(Engine.version)").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: loadOptions)
    }

    private func loadOptions() {
        let o = Bridge.panelOptions()
        relative = o["relative"] as? Bool ?? true
        folder = (o["folder"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "./Overcraft"
        scale = String(format: "%.2f", Bridge.num(o["scale"]) ?? 2)
    }
}

/// Transfer with its other methods: a click transfers, a press and hold (or the corner) opens the menu.
struct TransferButton: View {
    @EnvironmentObject var engine: Engine
    @State private var hover = false

    var body: some View {
        Menu {
            let blender = engine.target == "Blender"
            Button(blender ? "Envoyer (un objet par objet)" : "Transférer") { engine.runAction("push") }
            Button(blender ? "Un objet par forme" : "Diviser en calques") { engine.runAction("split") }
            Button(blender ? "Un seul objet" : "Combiner en un seul calque") { engine.runAction("combine") }
            if blender {
                Button("Mettre à jour dans Blender") { engine.runAction("update") }
            } else {
                Button("Rastériser la sélection") { engine.runAction("rasterize") }
            }
        } label: {
            PaletteIcon(id: "push")
        } primaryAction: {
            engine.runAction("push")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 46, height: 46)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(hover ? 0.16 : 0.07)))
        .overlay(alignment: .bottomTrailing) {
            Path { p in p.move(to: CGPoint(x: 7, y: 0)); p.addLine(to: CGPoint(x: 7, y: 7)); p.addLine(to: CGPoint(x: 0, y: 7)); p.closeSubpath() }
                .fill(Color.primary.opacity(0.8)).frame(width: 7, height: 7).padding(3)
                .allowsHitTesting(false)
        }
        .help("Transférer vers EffectCraft (maintenir : autres méthodes)")
        .onHover { hover = $0 }
    }
}

struct PaletteButton<Label: View>: View {
    let help: String
    @ViewBuilder let label: () -> Label
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            label()
                .font(.system(size: 20, weight: .regular))
                .frame(width: 46, height: 46)
                .background(RoundedRectangle(cornerRadius: 6)
                    .fill(Color.white.opacity(hover ? 0.16 : 0.07)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .help(help)
        .onHover { hover = $0 }
    }
}

struct Dot: View {
    let on: Bool
    let label: String

    var body: some View {
        HStack(spacing: 3) {
            Circle().fill(on ? Color.green : Color.gray.opacity(0.6)).frame(width: 7, height: 7)
            Text(label).font(.system(size: 10, weight: .semibold))
        }
    }
}

/// The Overcraft button icons (same set as the VectorCraft panel).
struct PaletteIcon: View {
    let id: String
    var body: some View {
        if let glyph = Glyph.image(id) {
            Image(nsImage: glyph).resizable().interpolation(.high).frame(width: 26, height: 26)
        } else if let shape = LineIcon.path(id) {
            shape.stroke(Color.primary, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                .frame(width: 26, height: 26)
        } else if id == "push", let icon = AppIcon.effectCraft {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: 34, height: 34)
        } else {
            Image(systemName: [
                "split": "square.split.2x2", "combine": "square.on.square.squareshape.controlhandles",
                "newcomp": "plus.rectangle", "importdoc": "doc.badge.plus", "rasterize": "photo",
                "guides": "ruler", "swatches": "swatchpalette", "update": "arrow.triangle.2.circlepath",
                "setup": "gearshape", "sequence": "film.stack",
            ][id] ?? "questionmark")
        }
    }
}

/// The icon set from icons-source/icones.pdf (white glyphs, template images: they take the text colour).
enum Glyph {
    /// The design apps' own versions (sending to EffectCraft): send, send rasterized, send updated.
    static let designApp = ["push": "vcpush", "rasterize": "vcrasterize", "update": "vcupdate"]

    static func image(_ id: String) -> NSImage? {
        let id = designApp[id] ?? id
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("Glyphs/\(id).svg"),
              let img = NSImage(contentsOf: url) else { return nil }
        img.isTemplate = true
        return img
    }
}

/// Line icons for the buttons the icon set doesn't cover (26 pt box).
enum LineIcon {
    static func path(_ id: String) -> Path? {
        switch id {
        case "split":    // four squares
            return Path { p in
                for (x, y) in [(2.0, 2.0), (15.0, 2.0), (2.0, 15.0), (15.0, 15.0)] { p.addRect(CGRect(x: x, y: y, width: 9, height: 9)) }
            }
        case "pushvc":   // an arrow down onto a baseline: from EffectCraft into this app
            return Path { p in
                p.move(to: CGPoint(x: 13, y: 2)); p.addLine(to: CGPoint(x: 13, y: 19))
                p.move(to: CGPoint(x: 6, y: 12)); p.addLine(to: CGPoint(x: 13, y: 19)); p.addLine(to: CGPoint(x: 20, y: 12))
                p.move(to: CGPoint(x: 2, y: 24)); p.addLine(to: CGPoint(x: 24, y: 24))
            }
        case "newdoc":   // a page with a plus
            return Path { p in
                p.move(to: CGPoint(x: 4, y: 1)); p.addLine(to: CGPoint(x: 16, y: 1)); p.addLine(to: CGPoint(x: 22, y: 7))
                p.addLine(to: CGPoint(x: 22, y: 25)); p.addLine(to: CGPoint(x: 4, y: 25)); p.closeSubpath()
                p.move(to: CGPoint(x: 13, y: 9)); p.addLine(to: CGPoint(x: 13, y: 19))
                p.move(to: CGPoint(x: 8, y: 14)); p.addLine(to: CGPoint(x: 18, y: 14))
            }
        default: return nil
        }
    }
}

/// One choice of the "Envoyer vers" switch: the app's icon and name, with a dot when connected.
struct TargetChip: View {
    let app: String
    let selected: Bool
    let connected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon = AppIcon.load(app) {
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: 18, height: 18)
                }
                Text(app).font(.system(size: 12, weight: selected ? .semibold : .regular))
                Circle().fill(connected ? Color.green : Color.gray.opacity(0.5)).frame(width: 6, height: 6)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(selected ? 0.18 : 0.05)))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.accentColor.opacity(selected ? 0.8 : 0), lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(app == "Blender" ? "Les boutons envoient vers Blender (courbes ou maillage)" : "Les boutons envoient vers EffectCraft (calques)")
    }
}
