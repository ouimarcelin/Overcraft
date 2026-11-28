// App.swift: Overcraft menu bar app and its Setup window.
import AppKit
import Combine
import SwiftUI

@main
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    private var statusItem: NSStatusItem!
    private var setupWindow: NSWindow?
    private let engine = Engine.shared

    func applicationDidFinishLaunching(_ note: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "arrow.triangle.swap", accessibilityDescription: "Overcraft")
            button.image?.isTemplate = true
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        engine.showPalette = { PaletteController.shared.show() }
        engine.start()
        PaletteController.shared.start()
        if !UserDefaults.standard.bool(forKey: "setupShown") {
            UserDefaults.standard.set(true, forKey: "setupShown")
            showSetup()
        }
    }

    /// overcraft://palette, overcraft://push, overcraft://separate, overcraft://setup
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "overcraft" {
            switch url.host {
            case "palette": PaletteController.shared.show()
            case "push": engine.runAction("push")
            case "separate": engine.runAction("split")
            case "action": if let id = url.pathComponents.dropFirst().first { engine.runAction(id) }
            case "visibility": engine.saveVisibility(engine.hidden)   // re-applies the saved Hosts page
            case "install":
                switch url.pathComponents.dropFirst().first {
                case "figcraft": engine.installFigCraftPlugin()
                case "designcraft": engine.installDesignCraftLibrary()
                case "photocraft": engine.installPhotoCraftActions()
                case "vectorcraft": engine.installLibrary()
                case "effectcraft": engine.installPanel()
                case "blender": engine.installBlender()
                default: break
                }
            case "setup":
                if let p = url.pathComponents.dropFirst().first.flatMap(LauncherPage.init(rawValue:)) { engine.launcherPage = p }
                showSetup()
            default: break
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showSetup()
        return true
    }

    // Rebuilt each time it opens, so it shows the current state.
    func menuNeedsUpdate(_ menu: NSMenu) {
        engine.refreshHosts()
        menu.removeAllItems()
        let title = NSMenuItem(title: "Overcraft · VectorCraft ⇄ EffectCraft", action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        menu.addItem(status("VectorCraft", running: engine.vcRunning, port: engine.vcPort,
                            ext: engine.vcPlugin, extName: "plug-in"))
        menu.addItem(status("EffectCraft", running: engine.ecRunning, port: engine.ecPort,
                            ext: engine.ecPanel, extName: "panneau"))
        let last = NSMenuItem(title: (engine.lastOK ? "✓ " : "⚠ ") + engine.lastMessage, action: nil, keyEquivalent: "")
        last.isEnabled = false
        menu.addItem(last)
        menu.addItem(.separator())
        menu.addItem(item("Envoyer la sélection VectorCraft → EffectCraft", #selector(push)))
        menu.addItem(item("Afficher le panneau Overcraft", #selector(showPalette)))
        menu.addItem(.separator())
        menu.addItem(item("Ouvrir VectorCraft avec Overcraft", #selector(openVC)))
        menu.addItem(item("Ouvrir EffectCraft avec Overcraft", #selector(openEC)))
        menu.addItem(.separator())
        menu.addItem(item("Setup…", #selector(showSetup), key: ","))
        menu.addItem(item("Quitter Overcraft", #selector(quit), key: "q"))
    }

    private func status(_ app: String, running: Bool, port: Bool, ext: Bool, extName: String) -> NSMenuItem {
        let state = !running ? "fermé" : (port ? "connecté" : "ouvert sans Overcraft")
        let item = NSMenuItem(title: "\(port ? "●" : "○") \(app) : \(state) · \(extName) \(ext ? "✓" : "absent")",
                              action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.image = AppIcon.small(app == "VectorCraft" ? AppIcon.vectorCraft : AppIcon.effectCraft)
        return item
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func push() { engine.runAction("push") }
    @objc private func showPalette() { PaletteController.shared.show() }
    @objc private func openVC() { engine.openVectorCraft() }
    @objc private func openEC() { engine.openEffectCraft() }
    @objc private func quit() { NSApp.terminate(nil) }

    func applicationWillTerminate(_ note: Notification) {
        Bridge.heartbeat(connected: false)
    }

    @objc func showSetup() {
        if setupWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                                  styleMask: [.titled, .closable, .miniaturizable],
                                  backing: .buffered, defer: false)
            window.title = "Overcraft"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: LauncherView().environmentObject(engine))
            window.center()
            setupWindow = window
        }
        engine.refreshHosts()
        NSApp.activate(ignoringOtherApps: true)
        setupWindow?.makeKeyAndOrderFront(nil)
    }
}

// MARK: Setup window

struct SetupView: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    general
                    Divider()
                    vectorCraft
                    Divider()
                    figCraft
                    Divider()
                    designCraft
                    Divider()
                    photoCraft
                    Divider()
                    effectCraft
                    Divider()
                    blender
                }
            }
            .frame(width: 520)
            Divider()
            summary
        }
        .onAppear { engine.refreshHosts() }
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: Binding(get: { engine.launchAtLogin }, set: { engine.setLaunchAtLogin($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lancer Overcraft à l'ouverture de session").font(.title3)
                    Text("Overcraft reste dans la barre de menus").foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: Binding(get: { engine.autoControlPortVC }, set: { engine.setAutoControlPortVC($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connecter VectorCraft automatiquement").font(.title3)
                    Text("VectorCraft ouvert depuis le Dock ou le Finder ouvre son port de contrôle (\(String(Ports.vectorCraft))). Prend effet au prochain lancement de VectorCraft.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Toggle(isOn: Binding(get: { engine.autoControlPortFC }, set: { engine.setAutoControlPortFC($0) })) {
                Text("Connecter FigCraft automatiquement (port \(String(Ports.figCraft)))").font(.title3)
            }
            Toggle(isOn: Binding(get: { engine.autoControlPortDC }, set: { engine.setAutoControlPortDC($0) })) {
                Text("Connecter DesignCraft automatiquement (port \(String(Ports.designCraft)))").font(.title3)
            }
            Toggle(isOn: Binding(get: { engine.autoControlPortPC }, set: { engine.setAutoControlPortPC($0) })) {
                Text("Connecter PhotoCraft automatiquement (port \(String(Ports.photoCraft)), avec jeton)").font(.title3)
            }
            Toggle(isOn: Binding(get: { engine.autoControlPort }, set: { engine.setAutoControlPort($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connecter EffectCraft automatiquement").font(.title3)
                    Text("EffectCraft ouvert depuis le Dock ou le Finder ouvre son port de contrôle (\(String(Ports.effectCraft))). Prend effet au prochain lancement d'EffectCraft.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .toggleStyle(.checkbox)
        .padding(28)
    }

    /// One card for VectorCraft: its panel (symbol library) and its plug-in (menu commands).
    private var vectorCraft: some View {
        HStack(alignment: .top, spacing: 18) {
            AppBadge(app: "VectorCraft", size: 56)
            VStack(alignment: .leading, spacing: 10) {
                Text("VectorCraft").font(.title)
                Text("Fenêtre › Bibliothèques de symboles › Overcraft").foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 14) {
                    part(installed: engine.vcLibrary, label: "Panneau", what: "Onglet ancrable à côté de Propriétés ; le nom de chaque bouton apparaît au survol.",
                         install: engine.installLibrary, uninstall: engine.uninstallLibrary)
                    Divider()
                    part(installed: engine.vcPlugin, label: "Plug-in", what: "Objet › Plug-ins › Overcraft : Envoyer, Calques séparés, Afficher le panneau. VectorCraft demande de confirmer l'installation.",
                         install: engine.installPlugin, uninstall: engine.vcPort ? engine.uninstallPlugin : nil)
                    Button("Ouvrir VectorCraft", action: engine.openVectorCraft)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.25)))
            }
        }
        .padding(28)
    }

    private func part(installed: Bool, label: String, what: String, install: @escaping () -> Void, uninstall: (() -> Void)?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(label) \(installed ? "installé" : "non installé")").font(.title3)
            HStack {
                Button(installed ? "Réinstaller" : "Installer", action: install)
                if installed, let uninstall { Button("Désinstaller", action: uninstall) }
            }
            Text(what).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var photoCraft: some View {
        HostSection(
            badge: "Pc", color: Color(red: 0.3, green: 0.7, blue: 1.0), icon: AppIcon.load("PhotoCraft"),
            title: "Actions PhotoCraft",
            subtitle: "Fenêtre › Actions › Overcraft (mode Boutons)",
            installed: engine.pcActions,
            installedText: "Les actions sont installées",
            missingText: "Les actions ne sont pas installées",
            note: "Un jeu d'actions « Overcraft » : passe le panneau Actions en mode Boutons. PhotoCraft envoie des pixels : calques, sélection rastérisée, séquence d'images, document en PSD.",
            install: engine.installPhotoCraftActions,
            uninstall: engine.uninstallPhotoCraftActions,
            open: ("Ouvrir PhotoCraft", engine.openPhotoCraft))
    }

    private var figCraft: some View {
        HostSection(
            badge: "Fc", color: Color(red: 0.3, green: 0.6, blue: 1.0), icon: AppIcon.load("FigCraft"),
            title: "Plug-in FigCraft",
            subtitle: "Plug-ins › Overcraft",
            installed: engine.fcPlugin,
            installedText: "Le plug-in est installé",
            missingText: "Le plug-in n'est pas installé",
            note: "Un panneau Overcraft avec les 10 boutons et une ligne d'état. FigCraft ne permet ni icônes ni infobulles sur les boutons de plug-in, et son panneau flotte à côté de Propriétés.",
            install: engine.installFigCraftPlugin,
            uninstall: engine.uninstallFigCraftPlugin,
            open: ("Ouvrir FigCraft", engine.openFigCraft))
    }

    private var designCraft: some View {
        HostSection(
            badge: "Dc", color: Color(red: 0.95, green: 0.3, blue: 0.4), icon: AppIcon.load("DesignCraft"),
            title: "Bibliothèque DesignCraft",
            subtitle: "Panneau Bibliothèque › Overcraft",
            installed: engine.dcLibrary,
            installedText: "La bibliothèque est installée",
            missingText: "La bibliothèque n'est pas installée",
            note: "Un onglet ancrable à côté de Propriétés. Le bouton « Place » d'une ligne lance l'action. DesignCraft n'exporte pas de SVG : Overcraft relit les tracés du document (le texte et les images ne passent pas).",
            install: engine.installDesignCraftLibrary,
            uninstall: engine.uninstallDesignCraftLibrary,
            open: ("Ouvrir DesignCraft", engine.openDesignCraft))
    }

    private var effectCraft: some View {
        HostSection(
            badge: "Ec", color: Color(red: 0.45, green: 0.35, blue: 0.95), icon: AppIcon.effectCraft,
            title: "Panneau EffectCraft",
            subtitle: "Fenêtre › Overcraft › Overcraft.jsx (panneau ancrable)",
            installed: engine.ecPanel,
            installedText: "Le panneau est installé",
            missingText: "Le panneau n'est pas installé",
            note: "Le bouton « Importer depuis VectorCraft » du panneau ramène la sélection de VectorCraft dans la composition active.",
            install: engine.installPanel,
            uninstall: engine.uninstallPanel,
            open: ("Ouvrir EffectCraft", engine.openEffectCraft))
    }

    private var blender: some View {
        HostSection(
            badge: "Bl", color: Color(red: 0.95, green: 0.5, blue: 0.1), icon: AppIcon.load("Blender"),
            title: "Plug-in Blender",
            subtitle: "Vue 3D › barre latérale (N) › Overcraft",
            installed: engine.blInstalled,
            installedText: engine.blPort ? "Le plug-in est installé · Blender connecté" : "Le plug-in est installé",
            missingText: "Le plug-in n'est pas installé",
            note: "Les formes de VectorCraft arrivent en courbes ou en maillage propre : vraie échelle, trous respectés, contours et texte vectorisés, une matière par couleur, mise à jour sur place. Ferme Blender avant d'installer, pour qu'il garde le plug-in activé.",
            install: engine.installBlender,
            uninstall: engine.uninstallBlender,
            open: ("Ouvrir Blender", engine.openBlender))
    }

    private var summary: some View {
        VStack(spacing: 0) {
            VStack(spacing: 16) {
                Spacer()
                RoundedRectangle(cornerRadius: 22)
                    .fill(Color(white: 0.1))
                    .frame(width: 96, height: 96)
                    .overlay(Image(systemName: "arrow.triangle.swap").font(.system(size: 44, weight: .semibold))
                        .foregroundStyle(.white))
                Text("Overcraft setup").font(.largeTitle.weight(.semibold))
                Text("Installe les extensions de tes apps de dessin et le panneau EffectCraft pour transférer des formes.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                Text("Garde Overcraft lancé dans la barre de menus : c'est lui qui relie les apps entre elles.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                Text(engine.lastMessage)
                    .font(.callout).foregroundStyle(engine.lastOK ? Color.secondary : Color.orange)
                    .multilineTextAlignment(.center).lineLimit(3)
                Spacer()
            }
            .padding(.horizontal, 32)
            VStack(spacing: 0) {
                Divider()
                CheckRow(ok: true, text: "App Overcraft")
                Divider()
                CheckRow(ok: engine.vcLibrary && engine.vcPlugin, text: "Extensions VectorCraft")
                Divider()
                CheckRow(ok: engine.ecPanel, text: "Panneau EffectCraft")
                Divider()
                CheckRow(ok: engine.fcPlugin, text: "Plug-in FigCraft", optional: true)
                Divider()
                CheckRow(ok: engine.dcLibrary, text: "Bibliothèque DesignCraft", optional: true)
                Divider()
                CheckRow(ok: engine.pcActions, text: "Actions PhotoCraft", optional: true)
                Divider()
                CheckRow(ok: engine.blInstalled, text: engine.blPort ? "Plug-in Blender · connecté" : "Plug-in Blender", optional: true)
                Divider()
                CheckRow(ok: engine.ecPort, text: engine.ecRunning ? "EffectCraft connecté" : "EffectCraft (fermé)")
                Divider()
                CheckRow(ok: engine.vcPort, text: engine.vcRunning ? "VectorCraft connecté" : "VectorCraft (fermé)",
                         optional: true)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// The hosts' own icons, read from the installed apps.
enum AppIcon {
    static let vectorCraft = load("VectorCraft")
    static let effectCraft = load("EffectCraft")

    static func load(_ app: String) -> NSImage? {
        if let img = NSImage(contentsOfFile: "/Applications/\(app).app/Contents/Resources/\(app).icns") { return img }
        let path = "/Applications/\(app).app"
        return FileManager.default.fileExists(atPath: path) ? NSWorkspace.shared.icon(forFile: path) : nil
    }

    static func small(_ image: NSImage?) -> NSImage? {
        guard let image else { return nil }
        let copy = image.copy() as! NSImage
        copy.size = NSSize(width: 16, height: 16)
        return copy
    }
}

struct HostSection: View {
    let badge: String
    let color: Color
    let icon: NSImage?
    let title: String
    let subtitle: String
    let installed: Bool
    let installedText: String
    let missingText: String
    let note: String
    let install: () -> Void
    let uninstall: (() -> Void)?
    let open: (String, () -> Void)

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            Group {
                if let icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.12))
                        .overlay(Text(badge).font(.system(size: 20, weight: .bold)).foregroundStyle(color))
                }
            }
            .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.title)
                Text(subtitle).foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 12) {
                    Text(installed ? installedText : missingText).font(.title3)
                    HStack {
                        Button(installed ? "Réinstaller" : "Installer", action: install)
                        if installed, let uninstall { Button("Désinstaller", action: uninstall) }
                        Button(open.0, action: open.1)
                    }
                    Text(note).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.25)))
            }
        }
        .padding(28)
    }
}

struct CheckRow: View {
    let ok: Bool
    let text: String
    var optional = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: ok ? "checkmark.circle" : (optional ? "circle" : "exclamationmark.circle"))
                .foregroundStyle(ok ? Color.green : (optional ? Color.secondary : Color.orange))
            Text(text)
            Spacer()
        }
        .font(.title3)
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
    }
}
