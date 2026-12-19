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
        if model.systemReport.isBlocked {
            return true
        }
        if model.hasCompletedInitialRuntimeCheck && model.runtime == nil && !model.isDownloadingRuntime {
            return true
        }
        #if DEBUG
        if let probe = model.entitlementProbe, !probe.isOK {
            return true
        }
        #endif
        return false
    }

    var body: some View {
        HSplitView {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(alignment: .center, spacing: 16) {
                        Text(model.section.pageTitle(language: model.resolvedLanguage))
                            .font(BWTypography.display)
                            .tracking(BWTypography.displayTracking)
                            .foregroundStyle(.white)
                        Spacer()
                        if model.allVisibleApps.count > 1 {
                            librarySearchField
                        }
                    }

                    if shouldShowAttentionBanner {
                        attentionBanner
                    }

                    if model.filteredApps.isEmpty {
                        if model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            emptyState
                        } else {
                            noSearchResults
                        }
                    } else {
                        LazyVGrid(columns: columns, spacing: 24) {
                            ForEach(model.filteredApps) { app in
                                AppTile(
                                    app: app,
                                    runningLabel: model.t(en: "Running", es: "En ejecución"),
                                    openHelpText: model.t(en: "Open \(app.name)", es: "Abrir \(app.name)"),
                                    isSelected: model.selectedAppID == app.id,
                                    isRunning: model.launchStates[app.id]?.isRunning == true,
                                    onSelect: {
                                        withAnimation(BWMotion.ui(reduceMotion: reduceMotion)) {
                                            model.selectedAppID = app.id
                                        }
                                    },
                                    onOpen: { model.launch(app) }
                                )
                            }
                        }
                    }
                }
                .padding(28)
            }
            .scrollContentBackground(.hidden)
            .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)

            if let selected = model.selectedApp {
                AppDetailView(app: selected)
                    .frame(minWidth: 296, idealWidth: 320, maxWidth: 370)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: model.selectedAppID)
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
            subtitle = model.t(en: "Open Settings to install it.", es: "Abrí Ajustes para instalarlo.")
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
        VStack(spacing: 22) {
            VStack(spacing: 12) {
                BWBrandMark(size: 44)
                    .shadow(color: BWTheme.wine.opacity(0.35), radius: 14, y: 4)
                Text(model.t(en: "No games or apps yet", es: "Todavía no agregaste nada"))
                    .font(BWTypography.title)
                    .tracking(BWTypography.titleTracking)
                    .foregroundStyle(.white)
                Text(model.t(
                    en: "Drop a game folder or installer here, or choose one below.",
                    es: "Arrastrá una carpeta o un instalador acá, o elegí abajo."
                ))
                .font(BWTypography.body)
                .lineSpacing(BWTypography.bodyLineSpacing)
                .foregroundStyle(Color.white.opacity(0.66))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 480)
            }
            .padding(.top, 12)

            HStack(alignment: .top, spacing: 16) {
                emptyOptionCard(
                    symbol: "folder.badge.plus",
                    title: model.t(en: "Add installed game or app", es: "Agregar juego o app ya instalada"),
                    subtitle: model.t(
                        en: "Pick a folder or .exe you already have. Your files stay untouched.",
                        es: "Elegí una carpeta o .exe que ya tengas. Tus archivos no se mueven."
                    ),
                    buttonTitle: model.t(en: "Choose Folder or .exe…", es: "Elegir carpeta o .exe…"),
                    variant: .primary,
                    action: { model.openExistingGamePicker() }
                )

                emptyOptionCard(
                    symbol: "shippingbox.fill",
                    title: model.t(en: "Install from file", es: "Instalar desde archivo"),
                    subtitle: model.t(
                        en: "Run a .exe or .msi installer, or double-click it in Finder.",
                        es: "Corré un instalador .exe o .msi, o hacé doble clic desde Finder."
                    ),
                    buttonTitle: model.t(en: "Choose Installer…", es: "Elegir instalador…"),
                    variant: .secondary,
                    action: { model.openInstallerPicker() }
                )
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 8)
    }

    private func emptyOptionCard(
        symbol: String,
        title: String,
        subtitle: String,
        buttonTitle: String,
        variant: BWPressButtonStyle.Variant,
        action: @escaping () -> Void
    ) -> some View {
        BWSurfaceCard(emphasis: .elevated) {
            VStack(alignment: .leading, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(BWTheme.crimson.opacity(0.16))
                        .frame(width: 42, height: 42)
                    Image(systemName: symbol)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(BWTheme.emberBright)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(BWTypography.headline)
                        .foregroundStyle(.white)
                    Text(subtitle)
                        .font(BWTypography.subheadline)
                        .lineSpacing(BWTypography.subheadlineLineSpacing)
                        .foregroundStyle(Color.white.opacity(0.65))
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                Button(buttonTitle, action: action)
                    .buttonStyle(BWPressButtonStyle(variant: variant, fillsWidth: true))
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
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
            if !model.searchQuery.isEmpty {
                Button {
                    model.searchQuery = ""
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
        .frame(width: 200)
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
                Text(model.t(
                    en: "No matches for \"\(model.searchQuery)\"",
                    es: "No encontramos «\(model.searchQuery)»"
                ))
                .font(BWTypography.headline)
                .foregroundStyle(.white)
                Button(model.t(en: "Show All", es: "Mostrar todas")) {
                    model.searchQuery = ""
                }
                .buttonStyle(BWPressButtonStyle(variant: .secondary))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
        }
    }
}

/// Icon-first macOS game & app tile: big 92pt icon on an atmospheric squircle with title underneath and hover launch.
private struct AppTile: View {
    let app: WindowsApp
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
        VStack(spacing: 10) {
            ZStack {
                BWTheme.obsidianElevated

                if !reduceTransparency, let img = BWIconImageCache.image(for: app.iconPNGPath) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .scaleEffect(1.45)
                        .blur(radius: 34)
                        .opacity(isHovered ? 0.52 : 0.36)
                } else {
                    RadialGradient(
                        colors: [aura.primary.opacity(reduceTransparency ? 0.18 : 0.32), .clear],
                        center: .center,
                        startRadius: 8,
                        endRadius: 96
                    )
                }

                // Subtle top sheen
                LinearGradient(
                    colors: [Color.white.opacity(0.08), .clear],
                    startPoint: .top,
                    endPoint: .center
                )

                AppIconThumbnail(pngPath: app.iconPNGPath, size: 92)
                    .shadow(color: .black.opacity(0.55), radius: 16, y: 7)
                    .scaleEffect(reduceMotion ? 1.0 : (isHovered ? 1.05 : 1.0))
            }
            .frame(height: 148)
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
            .overlay(alignment: .topLeading) {
                if let store = app.detectedStore {
                    BWStatusPill(text: store.displayName, tint: Color.white.opacity(0.85))
                        .padding(10)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isRunning {
                    BWStatusPill(text: runningLabel, tint: BWTheme.liveGreen, icon: "circle.fill", isPulsing: true)
                        .padding(10)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !isRunning {
                    Button {
                        onSelect()
                        onOpen()
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(BWIconCircleButtonStyle())
                    .padding(10)
                    .opacity(isHovered ? 1.0 : 0.0)
                    .scaleEffect(reduceMotion ? 1.0 : (isHovered ? 1.0 : 0.85))
                    .allowsHitTesting(isHovered)
                    .help(openHelpText)
                }
            }
            .shadow(
                color: .black.opacity(isSelected ? 0.55 : (isHovered ? 0.45 : 0.30)),
                radius: isSelected || isHovered ? 18 : 10,
                y: isSelected || isHovered ? 8 : 4
            )
            .scaleEffect(reduceMotion ? 1.0 : (isPressed ? 0.97 : 1.0))

            Text(app.name)
                .font(BWTypography.headline)
                .foregroundStyle(isSelected ? .white : Color.white.opacity(0.88))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 4)
        }
        .contentShape(Rectangle())
        .animation(BWMotion.press(reduceMotion: reduceMotion), value: isPressed)
        .animation(BWMotion.hover(reduceMotion: reduceMotion), value: isHovered)
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture(count: 2) {
            onSelect()
            onOpen()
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
                        .fill(BWTheme.crimson.opacity(0.18))
                    Image(systemName: "app.dashed")
                        .font(.system(size: size * 0.46, weight: .medium))
                        .foregroundStyle(BWTheme.emberBright)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
    }
}
