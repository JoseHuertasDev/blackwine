// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import BlackwineCore
import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var isSearchFocused: Bool

    private let columns = [
        GridItem(.adaptive(minimum: 158, maximum: 184), spacing: 24)
    ]

    private var shouldShowAttentionBanner: Bool {
        model.hasCompletedInitialRuntimeCheck && !model.isSystemReady && !model.isDownloadingRuntime
    }

    private func statusLabel(for app: WindowsApp) -> String {
        if model.preparingApps.contains(app.id) { return model.t(en: "Preparing…", es: "Preparando…") }
        if let play = model.steamPlay(for: app), let phase = model.steamGames[play] {
            switch phase {
            case .running: return model.t(en: "Running", es: "En ejecución")
            case .ambiguous, .unconfirmed: return model.t(en: "Check Steam", es: "Revisar Steam")
            case .stopping: return model.t(en: "Closing…", es: "Cerrando…")
            default: break
            }
        }
        if model.sendingSteamShortcut(for: app) { return model.t(en: "Opening…", es: "Abriendo…") }
        return switch model.steamOpenings[app.id] {
        case .preparing, .waiting: model.t(en: "Opening…", es: "Abriendo…")
        case .delayed: model.t(en: "Waiting…", es: "Esperando…")
        case .unconfirmed: model.t(en: "No window", es: "Sin ventana")
        case nil: model.t(en: "Running", es: "En ejecución")
        }
    }

    var body: some View {
        HSplitView {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(model.section.pageTitle(language: model.resolvedLanguage))
                            .font(BWTypography.display)
                            .tracking(BWTypography.displayTracking)
                            .foregroundStyle(.white)
                            .accessibilityAddTraits(.isHeader)
                            .contentTransition(.opacity)
                            .animation(BWMotion.hover(reduceMotion: reduceMotion), value: model.section)
                        let canSearch = !model.allVisibleApps.isEmpty || !model.searchQuery.isEmpty
                        if canSearch || model.section != .allApps {
                            HStack(spacing: 12) {
                                if canSearch { librarySearchField }
                                Spacer(minLength: 0)
                                LibraryActions()
                            }
                        }
                    }

                    if shouldShowAttentionBanner {
                        attentionBanner
                    }

                    if model.isInstalling {
                        Button { model.showInstallationDetails.toggle() } label: {
                            BWSurfaceCard {
                                HStack(spacing: 12) {
                                    ProgressView().controlSize(.small)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(model.installationName).font(.headline).lineLimit(1)
                                        Text(model.installProgressText ?? "").font(.callout).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: model.showInstallationDetails ? "chevron.down" : "chevron.up")
                                }.padding(16).contentShape(Rectangle())
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(model.t(en: "Toggle details below", es: "Mostrar u ocultar detalles al pie"))
                    }
                    if model.filteredApps.isEmpty && !model.isInstalling {
                        if model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            emptyState.disabled(model.isInstalling)
                        } else {
                            noSearchResults
                        }
                    } else {
                        let recent = model.filteredApps.count > 3 ? model.recentApps : []
                        let others = model.filteredApps.filter { app in !recent.contains(where: { $0.id == app.id }) }
                        if !recent.isEmpty {
                            grid(recent, title: model.t(en: "Recently opened", es: "Recientes"))
                        }
                        if !others.isEmpty {
                            grid(others.sorted { ($0.lastOpened ?? $0.dateAdded) > ($1.lastOpened ?? $1.dateAdded) },
                                 title: recent.isEmpty ? nil : model.t(en: "More in Library", es: "Más en Biblioteca"))
                        }
                    }
                }
                .padding(20)
            }
            .scrollContentBackground(.hidden)
            .frame(minWidth: 410, maxWidth: .infinity, maxHeight: .infinity)

            if let selected = model.selectedApp {
                ZStack {
                    AppDetailView(app: selected)
                        .id(selected.id)
                        .transition(.opacity)
                }
                .animation(BWMotion.hover(reduceMotion: reduceMotion), value: selected.id)
                .frame(minWidth: 280, idealWidth: 310, maxWidth: 370)
                .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: model.selectedAppID)
    }

    private func grid(_ items: [WindowsApp], title: String?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let title { Text(title).font(.headline).foregroundStyle(.secondary) }
            LazyVGrid(columns: columns, spacing: 24) {
                ForEach(items) { app in
                    let preparing = model.preparingApps.contains(app.id) || model.sendingSteamShortcut(for: app)
                    AppTile(app: app, opening: preparing ? .preparing : model.steamOpenings[app.id],
                            runningLabel: statusLabel(for: app),
                            openHelpText: app.isSteamClient ? model.t(en: "View games", es: "Ver juegos")
                                : app.steamShortcut != nil ? model.t(en: "Play via Steam", es: "Jugar con Steam")
                                : app.kind == .game ? model.t(en: "Play", es: "Jugar") : model.t(en: "Open", es: "Abrir"),
                            isSelected: model.selectedAppID == app.id,
                            isRunning: model.launchStates[app.id]?.isRunning == true,
                            onSelect: { model.selectedAppID = app.id },
                            onOpen: { model.openFromLibrary(app) })
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.96).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : BWMotion.uiSpring, value: model.section)
            .animation(reduceMotion ? nil : BWMotion.hoverSpring, value: model.searchQuery)
        }
    }

    private var attentionBanner: some View {
        let blockedItem = model.systemReport.items.first { $0.status == .blocked }
        let title: String
        let subtitle: String
        if let blockedItem {
            title = blockedItem.title
            subtitle = blockedItem.detail
        } else if model.runtime == nil {
            title = model.t(en: "Engine not installed", es: "Falta el motor")
            subtitle = model.t(en: "Check the engine in Settings.", es: "Revisá el motor en Ajustes.")
        } else {
            title = model.t(en: "Needs setup", es: "Falta configurar")
            subtitle = model.t(en: "Check engine status in Settings.", es: "Revisá el motor en Ajustes.")
        }

        return BWSurfaceCard(glowTint: BWTheme.warnAmber) {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(BWTheme.warnAmber)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(BWTypography.headline)
                    Text(subtitle)
                        .font(BWTypography.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(model.t(en: "Open Settings", es: "Ver en Ajustes")) {
                    model.section = .settings
                }
                .buttonStyle(BWPressButtonStyle(variant: .secondary))
            }
            .padding(14)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 20) {
            VStack(spacing: 8) {
                Text(model.section == .productivity ? model.t(en: "Add your first app", es: "Agregá tu primera app")
                     : model.section == .games ? model.t(en: "Add your first game", es: "Agregá tu primer juego")
                     : model.t(en: "Add a Windows game or app", es: "Agregá un juego o una app de Windows"))
                    .font(BWTypography.title)
                    .tracking(BWTypography.titleTracking)
                    .foregroundStyle(.white)
                Text(model.t(
                    en: "You can also drag a folder, .exe or .msi here.",
                    es: "También podés arrastrar una carpeta, un .exe o un .msi acá."
                ))
                .font(BWTypography.body)
                .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)

            BWSurfaceCard {
                VStack(alignment: .leading, spacing: 18) {
                    entryOption(
                        symbol: "doc",
                        title: model.t(en: "Open a Windows file", es: "Abrí tu archivo de Windows"),
                        subtitle: model.t(en: "Choose a folder, .exe or .msi.", es: "Elegí una carpeta, un .exe o un .msi."),
                        buttonTitle: model.t(en: "Choose file…", es: "Elegir archivo…"),
                        variant: .primary,
                        action: { model.openFilePicker() }
                    )
                    Divider()
                    entryOption(
                        symbol: "bubble.left.and.bubble.right",
                        title: model.t(en: "Use BlackWine from your chat", es: "Usá BlackWine desde tu chat"),
                        subtitle: model.t(en: "Connect Claude, Codex or Cursor.", es: "Conectá Claude, Codex o Cursor."),
                        buttonTitle: model.t(en: "Connect assistant…", es: "Conectar asistente…"),
                        variant: .secondary,
                        action: {
                            model.section = .assistants
                        }
                    )
                }
                .padding(20)
            }
            if model.section == .allApps && model.steamClients.isEmpty {
                Button {
                    if let url = URL(string: "https://store.steampowered.com/about/") { NSWorkspace.shared.open(url) }
                } label: {
                    Label(model.t(en: "Get Steam for Windows", es: "Descargar Steam para Windows"),
                          systemImage: "arrow.up.right")
                }.buttonStyle(.link)
            }
            if let steam = model.steamClients.first, model.section == .games {
                Button { model.section = .steam(steam.id) } label: {
                    Label(model.t(en: "View Steam games", es: "Ver juegos de Steam"), systemImage: "gamecontroller")
                }.buttonStyle(BWPressButtonStyle(variant: .secondary))
            }
        }
        .frame(maxWidth: 570)
        .frame(maxWidth: .infinity)
        .padding(.top, 30)
    }

    private func entryOption(
        symbol: String,
        title: String,
        subtitle: String,
        buttonTitle: String,
        variant: BWPressButtonStyle.Variant,
        action: @escaping () -> Void
    ) -> some View {
        let description = HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(BWTypography.headline)
                Text(subtitle)
                    .font(BWTypography.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                description.fixedSize()
                Spacer(minLength: 0)
                Button(buttonTitle, action: action)
                    .buttonStyle(BWPressButtonStyle(variant: variant, fillsWidth: true))
                    .frame(width: 196)
            }
            VStack(alignment: .leading, spacing: 12) {
                description
                Button(buttonTitle, action: action)
                    .buttonStyle(BWPressButtonStyle(variant: variant, fillsWidth: true))
            }
        }
    }

    private var librarySearchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isSearchFocused ? Color.white.opacity(0.75) : Color.white.opacity(0.48))
            TextField(model.t(en: "Search", es: "Buscar"), text: $model.searchQuery)
                .textFieldStyle(.plain)
                .font(BWTypography.body)
                .foregroundStyle(.white)
                .focused($isSearchFocused)
                .onExitCommand {
                    if model.searchQuery.isEmpty { isSearchFocused = false }
                    else { model.searchQuery = "" }
                }
                .onChange(of: model.focusSearch) { isSearchFocused = true }
            if !model.searchQuery.isEmpty {
                Button {
                    model.searchQuery = ""
                    isSearchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.55))
                }
                .buttonStyle(BWIconCircleButtonStyle(size: 18, subtle: true))
                .accessibilityLabel(model.t(en: "Clear search", es: "Limpiar búsqueda"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: 320, minHeight: 22)
        .background(Color.white.opacity(isSearchFocused ? 0.09 : 0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    isSearchFocused
                        ? BWTheme.crimson.opacity(contrast == .increased ? 0.95 : 0.75)
                        : Color.white.opacity(contrast == .increased ? 0.28 : 0.10),
                    lineWidth: (isSearchFocused || contrast == .increased) ? 1.25 : 0.75
                )
        )
        .animation(BWMotion.hover(reduceMotion: reduceMotion), value: isSearchFocused)
    }

    private var noSearchResults: some View {
        BWSurfaceCard {
            VStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(model.t(
                    en: "No matches for \"\(model.searchQuery)\"",
                    es: "No encontramos «\(model.searchQuery)»"
                ))
                .font(BWTypography.headline)
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                Button(model.t(en: "Clear search", es: "Limpiar búsqueda")) {
                    model.searchQuery = ""
                    isSearchFocused = true
                }
                .buttonStyle(BWPressButtonStyle(variant: .secondary))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
        }
    }
}

private struct AppTile: View {
    @EnvironmentObject private var model: AppModel
    let app: WindowsApp
    let opening: SteamOpening?
    let runningLabel: String
    let openHelpText: String
    let isSelected: Bool
    let isRunning: Bool
    let onSelect: () -> Void
    let onOpen: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isPressed = false
    @State private var isHovered = false

    private var aura: BWIconAura {
        BWIconPaletteCache.aura(for: app.iconPNGPath, kind: app.kind)
    }

    var body: some View {
        VStack(spacing: 6) {
            selectableTile
            if let play = model.steamPlay(for: app), let phase = model.steamGames[play] {
                SteamGameControl(play: play, phase: phase)
            } else {
                Button {
                    onSelect()
                    onOpen()
                } label: {
                    Label(isRunning && opening == nil && !app.isSteamClient ? model.t(en: "Show", es: "Mostrar") : openHelpText,
                          systemImage: isRunning ? "macwindow" : app.isSteamClient ? "square.grid.2x2" : "play.fill")
                        .lineLimit(1)
                }
                .buttonStyle(BWPressButtonStyle(variant: .secondary, fillsWidth: true, minHeight: 30))
                .disabled((opening != nil && opening != .unconfirmed) || (!app.isSteamClient && !model.isSystemReady && !isRunning))
                .focusable()
                .accessibilityHint(app.name)
            }
        }
    }

    private var runningPill: some View {
        BWStatusPill(text: runningLabel, tint: BWTheme.liveGreen, icon: "circle.fill", isPulsing: true)
    }

    private var selectableTile: some View {
        VStack(spacing: 10) {
            ZStack {
                BWTheme.obsidianElevated

                if !reduceTransparency {
                    RadialGradient(
                        colors: [aura.primary.opacity(isSelected ? 0.46 : (isHovered ? 0.36 : 0.24)), .clear],
                        center: .center,
                        startRadius: 12,
                        endRadius: 112
                    )
                }

                AppIconThumbnail(pngPath: app.iconPNGPath, size: 92, name: app.name)
                    .shadow(color: .black.opacity(0.55), radius: 16, y: 7)
                    .scaleEffect(reduceMotion ? 1.0 : (isHovered || isSelected ? 1.05 : 1.0))
                    .offset(y: isSelected && !reduceMotion ? -3 : 0)
            }
            .frame(height: 136)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? Color.white.opacity(contrast == .increased ? 0.92 : 0.75)
                            : Color.white.opacity(contrast == .increased ? (isHovered ? 0.44 : 0.28) : (isHovered ? 0.26 : 0.10)),
                        lineWidth: isSelected ? 2.0 : (contrast == .increased ? 1.15 : 0.75)
                    )
            }
            .overlay(alignment: .topTrailing) {
                // Show one label at a time, even on the narrowest tiles.
                Group {
                    if let play = model.steamPlay(for: app), case .running = model.steamGames[play] {
                        runningPill
                    } else if let opening {
                        BWStatusPill(text: runningLabel, tint: BWTheme.warnAmber,
                                     icon: opening == .unconfirmed ? "exclamationmark.triangle" : "clock")
                    } else if isRunning {
                        runningPill
                    } else if let store = app.detectedStore {
                        BWStatusPill(text: store.displayName, tint: .white)
                    }
                }
                .background(BWTheme.obsidianBase, in: Capsule())
                .padding(8)
                .animation(reduceMotion ? nil : BWMotion.hoverSpring, value: runningLabel)
                .animation(reduceMotion ? nil : BWMotion.hoverSpring, value: isRunning)
            }
            .scaleEffect(reduceMotion ? 1.0 : (isPressed ? 0.97 : 1.0))

            Text(app.name)
                .font(BWTypography.headline)
                .foregroundStyle(isSelected ? .white : Color.white.opacity(0.88))
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.center)
                .help(app.name)
                .truncationMode(.tail)
                .padding(.horizontal, 4)
        }
        .contentShape(Rectangle())
        .animation(BWMotion.press(reduceMotion: reduceMotion), value: isPressed)
        .animation(BWMotion.hover(reduceMotion: reduceMotion), value: isHovered)
        .onHover { hovering in
            isHovered = hovering
        }
        .focusable()
        .onKeyPress(.return) {
            onSelect()
            if opening == nil || opening == .unconfirmed { onOpen() }
            return .handled
        }
        .onKeyPress(.space) { onSelect(); return .handled }
        .accessibilityElement(children: .combine)
        .accessibilityAction { onSelect() }
        .accessibilityAction(named: Text(openHelpText)) {
            onSelect()
            if opening == nil || opening == .unconfirmed { onOpen() }
        }
        .onTapGesture(count: 2) {
            onSelect()
            if opening == nil || opening == .unconfirmed { onOpen() }
        }
        .onTapGesture(count: 1) {
            onSelect()
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    isPressed = hypot(value.translation.width, value.translation.height) <= 12
                }
                .onEnded { _ in isPressed = false }
        )
    }
}

struct AppIconThumbnail: View {
    let pngPath: URL?
    let size: CGFloat
    let name: String

    private var initials: String {
        let parts = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let letters = parts.count > 1 ? String(parts.prefix(2).compactMap(\.first)) : String(name.prefix(2))
        return letters.uppercased()
    }

    var body: some View {
        Group {
            if let img = BWIconImageCache.image(for: pngPath) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                        .fill(LinearGradient(colors: [BWTheme.crimson, BWTheme.wine, BWTheme.obsidianCard],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    Text(initials)
                        .font(.system(size: size * 0.4, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1).minimumScaleFactor(0.65)
                        .padding(3).accessibilityHidden(true)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
    }
}

struct LibraryActions: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            if model.section != .productivity {
                Button {
                    if let url = URL(string: "https://store.steampowered.com/") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label(model.t(en: "Store", es: "Tienda"), systemImage: "arrow.up.right")
                }
                .buttonStyle(BWPressButtonStyle(variant: .secondary))
                .help(model.t(en: "Open the Steam Store in your browser", es: "Abrir la tienda de Steam en tu navegador"))
            }
            Menu {
                Button(model.t(en: "Add an existing folder or .exe…", es: "Agregar carpeta o .exe existente…")) {
                    model.openExistingGamePicker()
                }
                Button(model.t(en: "Run an .exe or .msi installer…", es: "Ejecutar instalador .exe o .msi…")) {
                    model.openInstallerPicker()
                }
            } label: {
                Label(model.section == .games || model.section == .productivity || model.section == .allApps
                      ? model.t(en: "Add", es: "Agregar")
                      : model.t(en: "Add game", es: "Agregar juego"), systemImage: "plus")
            }
            .menuStyle(.button)
            .buttonStyle(BWPressButtonStyle(variant: .primary))
            .disabled(model.isInstalling || model.linkingSteam)
        }.fixedSize()
    }
}
