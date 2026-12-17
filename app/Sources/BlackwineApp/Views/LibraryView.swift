// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import BlackwineCore
import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let columns = [
        GridItem(.adaptive(minimum: 158, maximum: 184), spacing: 24)
    ]

    var body: some View {
        HSplitView {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(alignment: .center, spacing: 16) {
                        Text(model.section.pageTitle)
                            .font(BWTypography.display)
                            .tracking(BWTypography.displayTracking)
                            .foregroundStyle(.white)
                        Spacer()
                        if model.apps.count > 1 {
                            librarySearchField
                        }
                    }

                    if !model.isSystemReady, model.entitlementProbe != nil {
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
        BWSurfaceCard(glowTint: BWTheme.warnAmber) {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(BWTheme.warnAmber)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Falta completar un paso en tu Mac")
                        .font(BWTypography.headline)
                    Text("Abrí Ajustes para ver cómo habilitarlo en un momento.")
                        .font(BWTypography.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Ver en Ajustes") {
                    model.section = .settings
                }
                .buttonStyle(BWPressButtonStyle(variant: .secondary))
            }
            .padding(14)
        }
    }

    private var emptyState: some View {
        BWSurfaceCard(emphasis: .elevated) {
            VStack(spacing: 16) {
                BWBrandMark(size: 48)
                    .shadow(color: BWTheme.wine.opacity(0.35), radius: 14, y: 4)
                VStack(spacing: 6) {
                    Text("Tu biblioteca está vacía")
                        .font(BWTypography.title)
                        .tracking(BWTypography.titleTracking)
                        .foregroundStyle(.white)
                    Text("Abrí cualquier programa o juego de Windows con doble clic desde Finder, o arrastrá el archivo acá.")
                        .font(BWTypography.body)
                        .foregroundStyle(Color.white.opacity(0.65))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
                Button {
                    model.openFilePicker()
                } label: {
                    Label("Instalar programa…", systemImage: "plus")
                }
                .buttonStyle(BWPressButtonStyle(variant: .primary))
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
            .padding(.horizontal, 24)
        }
        .padding(.top, 8)
    }

    private var librarySearchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.48))
            TextField("Buscar", text: $model.searchQuery)
                .textFieldStyle(.plain)
                .font(BWTypography.body)
                .foregroundStyle(.white)
            if !model.searchQuery.isEmpty {
                Button {
                    model.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.45))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(width: 200)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
        )
    }

    private var noSearchResults: some View {
        BWSurfaceCard {
            VStack(spacing: 10) {
                Text("No encontramos «\(model.searchQuery)»")
                    .font(BWTypography.headline)
                    .foregroundStyle(.white)
                Button("Mostrar todas") {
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
    let isSelected: Bool
    let isRunning: Bool
    let onSelect: () -> Void
    let onOpen: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var isPressed = false
    @State private var isHovered = false

    private var aura: BWIconAura {
        BWIconPaletteCache.aura(for: app.iconPNGPath, kind: app.kind)
    }

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                BWTheme.obsidianElevated

                if !reduceTransparency, let pngPath = app.iconPNGPath, let img = NSImage(contentsOf: pngPath) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .scaleEffect(1.45)
                        .blur(radius: 34)
                        .opacity(isHovered ? 0.52 : 0.36)
                } else {
                    RadialGradient(
                        colors: [aura.primary.opacity(0.32), .clear],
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
                            ? Color.white.opacity(0.75)
                            : Color.white.opacity(isHovered ? 0.26 : 0.10),
                        lineWidth: isSelected ? 2.0 : 0.75
                    )
            }
            .overlay(alignment: .topTrailing) {
                if isRunning {
                    BWStatusPill(text: "Abierta", tint: BWTheme.liveGreen, icon: "circle.fill", isPulsing: true)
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
                            .frame(width: 32, height: 32)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.75))
                            .shadow(color: .black.opacity(0.4), radius: 8, y: 3)
                    }
                    .buttonStyle(.plain)
                    .padding(10)
                    .opacity(isHovered ? 1.0 : 0.0)
                    .scaleEffect(reduceMotion ? 1.0 : (isHovered ? 1.0 : 0.85))
                    .help("Abrir \(app.name)")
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
                .onChanged { _ in isPressed = true }
                .onEnded { _ in isPressed = false }
        )
    }
}

struct AppIconThumbnail: View {
    let pngPath: URL?
    let size: CGFloat

    var body: some View {
        Group {
            if let pngPath, let img = NSImage(contentsOf: pngPath) {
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
