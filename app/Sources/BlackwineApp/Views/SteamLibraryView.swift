// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import BlackwineCore
import ImageIO
import SwiftUI

private enum SteamFilter { case library, installed, external }

@MainActor
private final class SteamShelf: ObservableObject {
    @Published var filter = SteamFilter.library { didSet { applyFilter() } }
    @Published var query = "" { didSet { applyFilter() } }
    @Published private(set) var visible: [SteamLibrary.Game] = []
    @Published private(set) var refreshing = false
    @Published private(set) var unavailable = false
    private(set) var source: SteamLibrary?
    private(set) var snapshot: SteamLibrary.Snapshot?
    private(set) var library: [SteamLibrary.Game] = []
    private(set) var hasDownload = false
    private(set) var owned: [UInt32: String] = [:]
    private var refreshID = UUID()

    private func file(_ id: UUID) -> JSONFileStore<[UInt32: String]> {
        JSONFileStore(fileURL: AppSettings.supportDirectory
            .appendingPathComponent("SteamLibrary/\(id.uuidString).json"))
    }

    func sync(client: WindowsApp, prefix: WinePrefix) async {
        let id = UUID()
        refreshID = id
        refreshing = true
        let stored = file(client.id)
        let firstLoad = source == nil
        let work = Task.detached(priority: .userInitiated) { () -> (SteamLibrary, SteamLibrary.Snapshot, [UInt32: String])? in
            guard let source = SteamLibrary(client: client, prefix: prefix, storageRoot: AppSettings.supportDirectory),
                  let snapshot = try? source.scan() else { return nil }
            return (source, snapshot, firstLoad ? stored.load(default: [:]) : [:])
        }
        let output = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard refreshID == id else { return }
        refreshing = false
        guard !Task.isCancelled else { return }
        guard let (newSource, fresh, saved) = output else { unavailable = true; return }
        unavailable = false
        source = newSource
        if firstLoad { owned = saved }
        update(fresh)
    }

    func save(_ games: [UInt32: String], for client: WindowsApp) throws {
        try file(client.id).save(games)
        owned = games
        if let snapshot { update(snapshot) }
        filter = .library
        query = ""
    }

    func refreshInstalls() async {
        guard !refreshing, let source, let snapshot else { return }
        let id = refreshID
        let fresh = await Task.detached(priority: .utility) { source.updatingInstalls(in: snapshot) }.value
        if id == refreshID, !Task.isCancelled, snapshot != fresh { update(fresh) }
    }

    private func update(_ fresh: SteamLibrary.Snapshot) {
        snapshot = fresh
        library = fresh.library(owned: owned)
        hasDownload = library.contains { if case .downloading = $0.status { return true }; return false }
        applyFilter()
    }

    private func applyFilter() {
        let collection: [SteamLibrary.Game]
        switch filter {
        case .library: collection = library
        case .installed: collection = library.filter { $0.status == .installed }
        case .external: collection = library.filter { $0.shortcut != nil }
        }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        visible = term.isEmpty ? collection : collection.filter { $0.name.localizedStandardContains(term) }
    }
}

struct SteamLibraryView: View {
    let client: WindowsApp
    let prefix: WinePrefix
    @EnvironmentObject private var model: AppModel
    @StateObject private var shelf = SteamShelf()
    @FocusState private var focused: Bool
    @State private var web = false
    @State private var refreshID = UUID()
    @State private var requestedInstall: UUID?
    @Environment(\.scenePhase) private var scenePhase

    private var request: SteamLibrary.Action? { model.steamRequests[client.id] }
    private var opening: SteamOpening? { model.steamOpenings[client.id] }
    private var busy: Bool { request != nil || (opening != nil && opening != .unconfirmed) }
    private struct Monitor: Equatable {
        let active: Bool
        let request: UUID?
        let downloading: Bool
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let opening {
                HStack(spacing: 8) {
                    if opening == .unconfirmed {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(BWTheme.warnAmber)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Text(openingText(opening)).font(.callout)
                    Spacer()
                }.padding(.horizontal, 26).padding(.bottom, 12)
            }
            Divider()
            if let issue = shelf.snapshot?.shortcuts.issue, shelf.filter == .library || shelf.filter == .external {
                Label(issue.localizedDescription, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 26).padding(.top, 14)
            }
            if shelf.unavailable {
                ContentUnavailableView(model.t(en: "Steam installation not found", es: "No se encontró la instalación de Steam"),
                                       systemImage: "externaldrive.badge.questionmark")
            } else if shelf.snapshot == nil {
                ProgressView(model.t(en: "Reading library…", es: "Leyendo biblioteca…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if shelf.filter == .library && shelf.library.isEmpty {
                ScrollView {
                    connectView.padding(.vertical, 36)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                games
            }
        }
        .task(id: refreshID) { await shelf.sync(client: client, prefix: prefix) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && !web && !shelf.refreshing { refreshID = UUID() }
        }
        .task(id: Monitor(active: scenePhase == .active && !web, request: requestedInstall, downloading: shelf.hasDownload)) {
            guard scenePhase == .active, !web, requestedInstall != nil || shelf.hasDownload else { return }
            // No permanent polling after a cancelled installation or a paused download.
            let limit = shelf.hasDownload ? 150 : 15
            for _ in 0..<limit {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                await shelf.refreshInstalls()
                guard !Task.isCancelled else { return }
                if shelf.hasDownload { requestedInstall = nil }
            }
            requestedInstall = nil
        }
        .sheet(isPresented: $web) {
            SteamCommunitySheet(previous: shelf.owned) { games in
                do { try shelf.save(games, for: client) }
                catch {
                    model.alert = UserAlert(title: model.t(en: "Could not save games", es: "No se pudieron guardar los juegos"),
                                            message: error.localizedDescription)
                }
            }.environmentObject(model)
        }
    }

    private func openingText(_ phase: SteamOpening) -> String {
        switch phase {
        case .preparing, .waiting: model.t(en: "Opening Steam…", es: "Abriendo Steam…")
        case .delayed: model.t(en: "Waiting for Steam. It may be updating.", es: "Esperando a Steam. Puede estar actualizándose.")
        case .unconfirmed: model.t(en: "Steam window not detected. Try Show Steam.", es: "No se detectó la ventana. Probá Mostrar Steam.")
        }
    }

    private var header: some View {
        VStack(spacing: 18) {
            HStack(spacing: 12) {
                AppIconThumbnail(pngPath: client.iconPNGPath, size: 36, name: client.name).accessibilityHidden(true)
                Text("Steam").font(BWTypography.display).tracking(BWTypography.displayTracking)
                if !shelf.visible.isEmpty {
                    Text(shelf.visible.count.formatted()).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                if request == .shutdown {
                    Text(model.t(en: "Closing Steam…", es: "Cerrando Steam…")).foregroundStyle(.secondary)
                }
                LibraryActions()
                Menu {
                    Button(model.t(en: "Refresh local data", es: "Actualizar datos locales")) { refreshID = UUID() }
                        .disabled(shelf.refreshing)
                    if !shelf.library.isEmpty {
                        Button(model.t(en: "Sync games…", es: "Sincronizar juegos…")) { web = true }
                    }
                    Divider()
                    Button(model.t(en: "Show Steam client", es: "Mostrar cliente de Steam")) {
                        model.steamRequest(.showClient, client: client)
                    }.disabled(busy || model.runtime == nil)
                    Button(model.t(en: "Quit Steam", es: "Cerrar Steam")) {
                        model.steamRequest(.shutdown, client: client)
                    }.disabled(model.hasDelegatedGame(client.id) || model.runtime == nil)
                } label: {
                    Label(model.t(en: "Steam options", es: "Opciones de Steam"), systemImage: "ellipsis.circle")
                        .labelStyle(.iconOnly)
                }.menuStyle(.borderlessButton).fixedSize()
            }
            HStack(spacing: 18) {
                Picker("Steam", selection: $shelf.filter) {
                    Text(model.t(en: "My games", es: "Mis juegos")).tag(SteamFilter.library)
                    Text(model.t(en: "Installed", es: "Instalados")).tag(SteamFilter.installed)
                    Text(model.t(en: "Non-Steam", es: "Externos")).tag(SteamFilter.external)
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 404)
                Spacer(minLength: 0)
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(model.t(en: "Search games", es: "Buscar juegos"), text: $shelf.query)
                        .focused($focused)
                        .onChange(of: model.focusSearch) { focused = true }
                        .textFieldStyle(.plain)
                    if !shelf.query.isEmpty {
                        Button { shelf.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel(model.t(en: "Clear", es: "Limpiar"))
                    }
                }.padding(.horizontal, 10).frame(minWidth: 142, maxWidth: 230, minHeight: 30)
                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            }
        }.padding(.horizontal, 26).padding(.top, 24).padding(.bottom, 18)
    }

    private var connectView: some View {
        VStack(spacing: 14) {
            Image(systemName: "rectangle.stack.fill").font(.system(size: 40, weight: .medium))
                .symbolRenderingMode(.hierarchical).foregroundStyle(BWTheme.emberBright)
            Text(model.t(en: "Your Steam games", es: "Tus juegos de Steam"))
                .font(BWTypography.heroTitle)
            Text(model.t(en: "Bring your game list here to browse, install and play. Installed games also appear automatically.",
                         es: "Traé tu lista para buscar, instalar y jugar desde BlackWine. Los juegos instalados aparecen automáticamente."))
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 375).fixedSize(horizontal: false, vertical: true)
            Button { web = true } label: {
                Label(model.t(en: "Get my games", es: "Traer mis juegos"), systemImage: "arrow.down.circle")
            }.buttonStyle(BWPressButtonStyle(variant: .primary, minHeight: 38)).padding(.top, 6)
            Text(model.t(en: "Sign in on steamcommunity.com", es: "Iniciá sesión en steamcommunity.com"))
                .font(BWTypography.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var games: some View {
        if shelf.filter == .external && shelf.visible.isEmpty && shelf.query.isEmpty {
            ContentUnavailableView {
                Label(model.t(en: "Non-Steam games", es: "Juegos externos"), systemImage: "gamecontroller")
            } description: {
                Text(model.t(en: "Steam shortcuts appear here. Use Add game to put a local game in BlackWine.",
                             es: "Acá aparecen los accesos de Steam. Usá Agregar juego para sumar un juego del disco a BlackWine."))
                    .frame(maxWidth: 390)
            } actions: {
                Button(model.t(en: "Refresh", es: "Actualizar")) { refreshID = UUID() }.disabled(shelf.refreshing)
            }
        } else if shelf.visible.isEmpty {
            ContentUnavailableView(shelf.query.isEmpty ? model.t(en: "No games here yet", es: "Todavía no hay juegos acá")
                                   : model.t(en: "No matches", es: "Sin resultados"), systemImage: "magnifyingglass")
        } else if let source = shelf.source {
            ScrollView {
                LazyVGrid(columns: [.init(.adaptive(minimum: 148, maximum: 205), spacing: 18)], spacing: 22) {
                    ForEach(shelf.visible, id: \.gridID) { game in
                        let play = AppModel.SteamPlay(clientID: client.id, action: game.action)
                        SteamGameTile(game: game, source: source, play: play, language: model.resolvedLanguage,
                                      onlineCover: game.shortcut == nil && shelf.owned[game.id] != nil,
                                      sending: request == game.action) {
                            if case .install = game.action { requestedInstall = UUID() }
                            model.steamRequest(game.action, client: client)
                        }.disabled(model.steamGames[play] == nil && (busy || model.runtime == nil))
                    }
                }.padding(.horizontal, 26).padding(.vertical, 20)
            }.id(shelf.filter)
        }
    }
}

private struct SteamExternalCover: View {
    let shortcut: SteamShortcut
    let label: String

    private var tint: Color {
        let colors = [BWTheme.emberBright, BWTheme.metalCyan, Color.indigo, Color.teal, Color.purple]
        return colors[Int(shortcut.id) % colors.count]
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [tint.opacity(0.36), BWTheme.obsidianCard],
                           startPoint: .topTrailing, endPoint: .bottomLeading)
            Image(systemName: "gamecontroller.fill")
                .resizable().scaledToFit().foregroundStyle(.white.opacity(0.07))
                .rotationEffect(.degrees(-18)).scaleEffect(1.25).offset(x: 28, y: 42)
            VStack(alignment: .leading, spacing: 5) {
                Label(label, systemImage: "arrow.up.forward.app").font(.caption.weight(.medium))
                Spacer()
                Text(shortcut.name).font(.title3.weight(.semibold)).lineLimit(4)
            }.padding(14)
        }
    }
}

private struct SteamGameTile: View {
    let game: SteamLibrary.Game
    let source: SteamLibrary
    let play: AppModel.SteamPlay
    @EnvironmentObject private var model: AppModel
    let language: ResolvedLanguage
    let onlineCover: Bool
    let sending: Bool
    let action: () -> Void
    @State private var cover: CGImage?
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Rectangle().fill(BWTheme.obsidianCard).aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay {
                    if let shortcut = game.shortcut {
                        SteamExternalCover(shortcut: shortcut, label: t("Non-Steam", "Externo"))
                    } else if let cover {
                        Image(decorative: cover, scale: 1)
                            .resizable().aspectRatio(contentMode: cover.width > cover.height ? .fit : .fill)
                    } else {
                        VStack(spacing: 14) {
                            Image(systemName: "gamecontroller.fill").font(.title2).foregroundStyle(.secondary)
                            Text(game.name).lineLimit(4).multilineTextAlignment(.center).font(.headline)
                        }.padding(14)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(hovered ? 0.45 : 0.10)) }
                .accessibilityHidden(true)
                .task(id: onlineCover) {
                    guard game.shortcut == nil else { return }
                    let image = await SteamCovers.shared.load(game, from: source, online: onlineCover)
                    if !Task.isCancelled { cover = image }
                }
            if let shortcut = game.shortcut {
                Text(shortcut.executableName).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(game.name)
                    .accessibilityLabel(game.name)
            } else {
                Text(game.name).font(.headline).lineLimit(2, reservesSpace: true).help(game.name)
            }
            if let phase = model.steamGames[play] {
                SteamGameControl(play: play, phase: phase)
            } else {
                Button(action: action) {
                    if sending {
                        ProgressView().controlSize(.small)
                    } else {
                        switch game.status {
                        case .external:
                            Label(t("Play via Steam", "Jugar con Steam"), systemImage: "play.fill")
                                .lineLimit(1).minimumScaleFactor(0.85)
                        case .installed: Label(t("Play", "Jugar"), systemImage: "play.fill")
                        case .available: Label(t("Install", "Instalar"), systemImage: "arrow.down.circle")
                        case .downloading(let amount):
                            Label(amount?.formatted(.percent.precision(.fractionLength(0))) ?? t("Downloads", "Descargas"),
                                  systemImage: "arrow.down.to.line")
                        }
                    }
                }
                .buttonStyle(BWPressButtonStyle(variant: game.status == .installed || game.shortcut != nil ? .primary : .secondary,
                                                fillsWidth: true, minHeight: 32))
                .accessibilityHint(game.name)
            }
        }
        .onHover { hovered = $0 }
    }

    private func t(_ en: String, _ es: String) -> String { L10n.t(en: en, es: es, language: language) }
}

/// Decode only visible artwork at display size. Keep an evictable memory budget.
/// Web covers for explicitly imported games use a cookie-free Steam CDN session.
private actor SteamCovers {
    static let shared = SteamCovers()
    private let images = NSCache<NSString, CGImage>()
    private let network: URLSession

    init() {
        images.totalCostLimit = 48 * 1024 * 1024
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 8
        network = URLSession(configuration: config)
    }

    func load(_ game: SteamLibrary.Game, from source: SteamLibrary, online: Bool) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let key = "\(game.artwork?.path ?? "web")/\(game.id)" as NSString
        if let image = images.object(forKey: key) { return image }
        var image = source.cover(for: game).flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }.flatMap(thumbnail)
        if image == nil && online, !Task.isCancelled {
            for name in ["library_600x900", "header"] {
                guard !Task.isCancelled, let url = URL(string: "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/\(game.id)/\(name).jpg"),
                      let (bytes, response) = try? await network.data(from: url),
                      (response as? HTTPURLResponse)?.statusCode == 200, bytes.count <= 5_000_000,
                      let data = CGImageSourceCreateWithData(bytes as CFData, nil) else { continue }
                if let decoded = thumbnail(data) { image = decoded; break }
            }
        }
        if let image { images.setObject(image, forKey: key, cost: image.bytesPerRow * image.height) }
        return image
    }

    private func thumbnail(_ source: CGImageSource) -> CGImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 540,
                                        kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// Same action on the Steam shelf, the library card and the inspector.
struct SteamGameControl: View {
    @EnvironmentObject private var model: AppModel
    let play: AppModel.SteamPlay
    let phase: SteamGameSession.Phase
    var detailed = false

    private var busy: Bool { phase == .opening || phase == .stopping }
    private var canQuit: Bool { if case .running = phase { return true }; return false }

    private var title: String {
        switch phase {
        case .opening:
            detailed ? model.t(en: "Opening in Steam…", es: "Abriendo en Steam…") : model.t(en: "Opening…", es: "Abriendo…")
        case .running: model.t(en: "Quit Game", es: "Cerrar juego")
        case .stopping: model.t(en: "Closing…", es: "Cerrando…")
        case .unconfirmed, .ambiguous, .ended: model.t(en: "Check Steam", es: "Revisar Steam")
        }
    }

    var body: some View {
        if busy {
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text(title).font(BWTypography.headline).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: detailed ? 36 : 32)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityElement(children: .combine)
        } else {
            Button { model.reviewGame(play) } label: {
                Label(title, systemImage: canQuit ? "stop.fill" : "questionmark.circle")
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .buttonStyle(BWPressButtonStyle(variant: canQuit ? .destructive : .secondary, fillsWidth: true, minHeight: detailed ? 36 : 32))
            .focusable()
        }
    }
}
