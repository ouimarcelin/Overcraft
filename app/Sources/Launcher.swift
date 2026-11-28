// Launcher.swift: Overcraft's window. A sidebar (Setup, Hôtes, Mises à jour, Système,
// Aide) and one page per item.
import AppKit
import SwiftUI

enum LauncherPage: String, CaseIterable, Identifiable {
    case setup, hosts, updates, system
    var id: String { rawValue }
    var title: String {
        switch self {
        case .setup: return "Setup"
        case .hosts: return "Hôtes"
        case .updates: return "Mises à jour"
        case .system: return "Système"
        }
    }
    var symbol: String {
        switch self {
        case .setup: return "wrench.and.screwdriver"
        case .hosts: return "point.3.connected.trianglepath.dotted"
        case .updates: return "arrow.down.to.line"
        case .system: return "gearshape"
        }
    }
}

struct LauncherView: View {
    @EnvironmentObject var engine: Engine
    private var page: LauncherPage { engine.launcherPage }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 8) {
                ForEach(LauncherPage.allCases) { p in
                    Button { engine.launcherPage = p } label: {
                        VStack(spacing: 6) {
                            Image(systemName: p.symbol).font(.system(size: 20))
                                .frame(width: 30, height: 26)   // same box for every icon: even spacing
                            Text(p.title).font(.system(size: 13)).lineLimit(1)
                        }
                        .frame(width: 104, height: 78)
                        .background(RoundedRectangle(cornerRadius: 12)
                            .fill(page == p ? Color.primary.opacity(0.1) : Color.clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(page == p ? Color.primary : Color.secondary)
                }
                Spacer()
                Button("Aide") { engine.openHelp() }
                    .buttonStyle(.bordered).controlSize(.large).frame(width: 96)
            }
            .padding(.vertical, 14)
            .frame(width: 128)
            .background(Color.primary.opacity(0.04))
            Divider()
            Group {
                switch page {
                case .setup: SetupView()
                case .hosts: HostsView()
                case .updates: UpdatesView()
                case .system: SystemView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 1000, height: 700)
    }
}

// MARK: Hôtes

struct HostsView: View {
    @EnvironmentObject var engine: Engine
    @State private var draft: [String: Set<String>] = [:]

    private let pairs = ["VectorCraft", "FigCraft", "DesignCraft", "PhotoCraft"]

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible(), alignment: .top), GridItem(.flexible(), alignment: .top)],
                              alignment: .leading, spacing: 28) {
                        ForEach(pairs, id: \.self) { app in pairBlock(app) }
                    }
                    .padding(24)
                }
                HStack(spacing: 14) {
                    Button { draft = engine.hidden } label: { Text("Annuler").frame(maxWidth: .infinity) }
                        .controlSize(.large)
                    Button { engine.saveVisibility(draft) } label: { Text("Enregistrer").frame(maxWidth: .infinity) }
                        .controlSize(.large).buttonStyle(.borderedProminent)
                }
                .padding(.horizontal, 24).padding(.vertical, 14)
            }
            .frame(width: 560)
            Divider()
            VStack(alignment: .leading, spacing: 18) {
                Text("Actuellement connectés").font(.largeTitle.weight(.semibold))
                if engine.connectedApps.isEmpty {
                    Text("Aucune app connectée. Ouvre VectorCraft, FigCraft, DesignCraft ou EffectCraft.")
                        .foregroundStyle(.secondary)
                }
                ForEach(engine.connectedApps, id: \.name) { app in
                    HStack(spacing: 16) {
                        AppBadge(app: app.name, size: 52)
                        VStack(alignment: .leading) {
                            Text(app.name).font(.title3)
                            Text(app.version).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.25)))
                }
                Spacer()
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { draft = engine.hidden; engine.refreshHosts() }
    }

    private func pairBlock(_ app: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 0) {
                AppBadge(app: app, size: 46)
                Rectangle().fill(Color.secondary.opacity(0.6)).frame(width: 52, height: 1)
                AppBadge(app: "EffectCraft", size: 46)
            }
            .padding(.bottom, 6)
            ForEach(Actions.actionsFor(app), id: \.id) { action in
                Toggle(isOn: Binding(
                    get: { !(draft[app] ?? []).contains(action.id) },
                    set: { on in
                        var set = draft[app] ?? []
                        if on { set.remove(action.id) } else { set.insert(action.id) }
                        draft[app] = set
                    })) {
                    HStack(spacing: 10) {
                        PaletteIcon(id: action.id)
                            .font(.system(size: 15))
                            .frame(width: 32, height: 32)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.07)))
                        Text(label(action, app)).font(.system(size: 14))
                    }
                }
                .toggleStyle(.checkbox)
            }
        }
    }

    private func label(_ action: (id: String, name: String), _ app: String) -> String {
        switch action.id {
        case "newcomp": return app == "PhotoCraft" ? action.name : "Nouvelle compo depuis \(sourceFor(app).boardWord)"
        case "importdoc": return "Importer le document \(app)"
        default: return action.name
        }
    }
}

struct AppBadge: View {
    let app: String
    let size: CGFloat
    var body: some View {
        if let icon = AppIcon.load(app) {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.22).fill(Color(white: 0.15)).frame(width: size, height: size)
                .overlay(Text(String(app.prefix(2))).font(.system(size: size * 0.4, weight: .bold)).foregroundStyle(.white))
        }
    }
}

// MARK: Mises à jour

struct UpdatesView: View {
    @EnvironmentObject var engine: Engine
    @State private var checked = false

    static let features: [(String, String)] = [
        ("VectorCraft → EffectCraft", "Panneau Overcraft dans Fenêtre › Bibliothèques de symboles, ancrable, avec infobulles. Commandes Objet › Plug-ins › Overcraft."),
        ("FigCraft → EffectCraft", "Plug-ins › Overcraft : un panneau de boutons avec une ligne d'état."),
        ("DesignCraft → EffectCraft", "Panneau Bibliothèque › Overcraft : le bouton Place lance l'action. Les tracés sont relus dans le document."),
        ("Panneau EffectCraft", "Fenêtre › Overcraft : importer depuis la dernière app de dessin, centré ou à la position du plan de travail."),
        ("Diviser en calques", "Un calque par élément, les groupes deviennent des nulls parents."),
        ("Rastériser la sélection", "PNG à 2x importé à 50 %, rangé à côté du projet EffectCraft."),
        ("Mettre à jour les propriétés", "Tracé, taille, couleurs et épaisseur de contour depuis la première forme sélectionnée."),
        ("Connexion automatique", "Les ports de contrôle sont ouverts pour la session : les apps ouvertes depuis le Dock sont connectées."),
        ("Visibilité des boutons", "La page Hôtes choisit les boutons de chaque panneau."),
    ]

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 18) {
                Text(checked ? "Overcraft est à jour" : "Overcraft \(Engine.version)").font(.title.weight(.semibold))
                Button { checked = true } label: { Text("Vérifier les mises à jour").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    Text("Nouveau dans \(Engine.version)").font(.title2.italic()).foregroundStyle(.secondary)
                    ForEach(["Panneaux FigCraft et DesignCraft", "Page Hôtes : boutons visibles par app",
                             "Connexion automatique des quatre apps", "Rastérisation : le bon calque passe à 50 %",
                             "DesignCraft : Place lance la bonne action"], id: \.self) {
                        Text("•  \($0)")
                    }
                    if checked {
                        Text("Overcraft se met à jour en le reconstruisant (build.sh) : il n'y a pas de serveur de mises à jour.")
                            .font(.callout).foregroundStyle(.secondary).padding(.top, 8)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer()
            }
            .padding(28)
            .frame(width: 400)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Fonctionnalités").font(.largeTitle.weight(.semibold)).padding(.bottom, 18)
                    ForEach(Self.features, id: \.0) { f in
                        DisclosureGroup {
                            Text(f.1).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                        } label: {
                            Text(f.0).font(.title3)
                        }
                        .padding(.vertical, 10)
                        Divider()
                    }
                }
                .padding(28)
            }
        }
    }
}

// MARK: Système

struct SystemView: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        VStack {
            Spacer()
            HStack(spacing: 48) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 190, height: 190)
                VStack(alignment: .leading, spacing: 12) {
                    Text("Overcraft").font(.largeTitle)
                    Text("Version \(Engine.version)").font(.title2).foregroundStyle(.secondary)
                    Text("VectorCraft · FigCraft · DesignCraft → EffectCraft").font(.title3)
                    Text("Aucune licence ni compte : tout reste sur ce Mac.").font(.title3)
                    HStack {
                        Button("Afficher le dossier d'Overcraft") { engine.revealSupportFolder() }
                        Button("Réinitialiser les réglages") { engine.resetSettings() }
                    }
                    .controlSize(.large)
                }
            }
            Spacer()
            HStack(spacing: 24) {
                Spacer()
                Link("ArtCraft sur GitHub ↗", destination: URL(string: "https://github.com/storytold")!)
                Button("Lire le README ↗") { engine.openHelp() }.buttonStyle(.link)
            }
            .padding(24)
        }
    }
}
