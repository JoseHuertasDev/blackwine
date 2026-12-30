// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import BlackwineCore
import SwiftUI

struct AppDetailView: View {
    let app: WindowsApp
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var showAdvanced = false
    @State private var showLogs = false
    @State private var confirmUninstall = false
    @State private var includeEnvironment = false

    private var sendingShortcut: Bool { model.sendingSteamShortcut(for: app) }

    private var state: LaunchState { model.launchStates[app.id] ?? .idle }
    private var logs: [LogLine] { model.logsByApp[app.id] ?? [] }
    private var crashAnalysis: CrashAnalysis? { model.lastCrashByApp[app.id] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                showcaseHeader
                Divider().overlay(Color.white.opacity(0.08))

                VStack(alignment: .leading, spacing: 18) {
                    if !model.macConditions.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(model.macConditions) { notice in
                                macConditionBanner(notice)
                            }
                        }
                    }

                    if let crash = crashAnalysis {
                        crashBanner(crash)
                    }

                    if let store = app.detectedStore {
                        Label(model.t(en: "Managed by \(store.displayName)", es: "Gestionado por \(store.displayName)"),
                              systemImage: "storefront")
                        Text(model.t(en: "Manage installation and removal in the store.",
                                     es: "Administrá la instalación y la desinstalación desde esa tienda."))
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(model.t(en: "Category", es: "Categoría"))
                                .font(BWTypography.caption)
                                .foregroundStyle(Color.white.opacity(0.60))
                            Picker(model.t(en: "Category", es: "Categoría"), selection: kindBinding) {
                                Text(model.t(en: "App", es: "App")).tag(AppKind.application)
                                Text(model.t(en: "Game", es: "Juego")).tag(AppKind.game)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }

                        DisclosureGroup(model.t(en: "Advanced options", es: "Opciones avanzadas"), isExpanded: $showAdvanced) {
                            VStack(alignment: .leading, spacing: 12) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(model.t(en: "Performance", es: "Rendimiento de esta app"))
                                        .font(BWTypography.caption)
                                        .foregroundStyle(Color.white.opacity(0.60))
                                    Picker(model.t(en: "Performance", es: "Rendimiento"), selection: profileBinding) {
                                        ForEach(PerformanceProfile.allCases) { profile in
                                            Text(profile.localizedDisplayName(language: model.resolvedLanguage)).tag(profile)
                                        }
                                    }
                                    .pickerStyle(.segmented)
                                    .labelsHidden()
                                    Text(app.graphics.profile.localizedSubtitle(language: model.resolvedLanguage))
                                        .font(BWTypography.caption)
                                        .lineSpacing(BWTypography.captionLineSpacing)
                                        .foregroundStyle(Color.white.opacity(0.55))
                                }

                                if app.kind == .game {
                                    Divider().overlay(Color.white.opacity(0.08))
                                    advancedToggle(
                                        title: model.t(en: "MetalFX Upscaling", es: "Escalado MetalFX"),
                                        helper: model.t(
                                            en: "Better FPS on big displays. Turn off if text looks blurry.",
                                            es: "Más FPS en pantallas grandes. Apagalo si el texto se ve borroso."
                                        ),
                                        isOn: metalFXBinding
                                    )
                                    advancedToggle(
                                        title: model.t(en: "Compatibility mode", es: "Modo compatibilidad"),
                                        helper: model.t(
                                            en: "Use if an older game glitches or crashes.",
                                            es: "Activalo si un juego viejo tiene fallos gráficos o se cierra."
                                        ),
                                        isOn: legacyCompatibilityBinding
                                    )
                                    advancedToggle(
                                        title: model.t(en: "Show FPS counter", es: "Mostrar medidor de FPS"),
                                        helper: model.t(
                                            en: "Show live FPS while playing.",
                                            es: "Muestra los FPS mientras jugás."
                                        ),
                                        isOn: hudBinding
                                    )
                                }

                                Divider().overlay(Color.white.opacity(0.08))

                                Button {
                                    model.showGraphicsGuide = true
                                } label: {
                                    Label(
                                        model.t(en: "Graphics Guide", es: "Guía gráfica"),
                                        systemImage: "sparkles.tv"
                                    )
                                }
                                .buttonStyle(BWPressButtonStyle(variant: .secondary))

                                #if !STEAM_LAB
                                Button(model.t(en: "Recreate Applications shortcut", es: "Recrear acceso en Aplicaciones")) {
                                    model.regenerateShortcut(for: app)
                                }
                                .buttonStyle(BWPressButtonStyle(variant: .secondary))

                                #endif
                                DisclosureGroup(isExpanded: $showLogs) {
                                    ScrollView {
                                        LazyVStack(alignment: .leading, spacing: 2) {
                                            ForEach(logs.suffix(120)) { line in
                                                Text(line.text)
                                                    .font(BWTypography.mono)
                                                    .foregroundStyle(line.stream == .stderr ? BWTheme.warnAmber : Color.white.opacity(0.65))
                                                    .textSelection(.enabled)
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .frame(height: 140)
                                    .padding(8)
                                    .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75))
                                    .padding(.top, 4)
                                } label: {
                                    Text(model.t(
                                        en: "Diagnostic log (\(logs.count))",
                                        es: "Registro de diagnóstico (\(logs.count))"
                                    ))
                                    .monospacedDigit()
                                }
                                .disclosureGroupStyle(DetailDisclosureStyle())
                                .font(BWTypography.subheadline)
                            }
                            .font(BWTypography.subheadline)
                            .padding(.top, 10)
                        }
                        .disclosureGroupStyle(DetailDisclosureStyle())
                        .font(BWTypography.headline)
                        .foregroundStyle(.white)

                        Divider().overlay(Color.white.opacity(0.08))
                        Button(model.t(en: "Remove from Library…", es: "Quitar de Biblioteca…")) {
                            includeEnvironment = false
                            confirmUninstall = true
                        }
                        .buttonStyle(BWPressButtonStyle(variant: .subtle))
                        .disabled(state.isRunning || sendingShortcut || model.isInstalling)
                    }
                }
                .padding(18)
            }
        }
        .scrollContentBackground(.hidden)
        .background {
            if reduceTransparency {
                BWTheme.obsidianSidebar
            } else {
                Rectangle()
                    .fill(.regularMaterial)
                    .overlay(BWTheme.obsidianSidebar.opacity(0.84))
            }
        }
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(Color.white.opacity(contrast == .increased ? 0.24 : 0.08))
                .frame(width: contrast == .increased ? 1.0 : 0.75)
        }
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: showAdvanced)
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: showLogs)
        .onAppear {
            model.refreshSystemChecks()
        }
        .sheet(isPresented: $confirmUninstall) {
            VStack(alignment: .leading, spacing: 16) {
                Text(model.t(en: "Remove \(app.name)?", es: "¿Quitar \(app.name)?")).font(.title2.bold())
                Text(model.t(en: "Removes this entry and its BlackWine shortcut. Files outside the Windows environment stay in place.",
                             es: "Se quitarán la ficha y su acceso de BlackWine. Los archivos fuera del entorno de Windows se conservan."))
                if model.canTrashEnvironment(app) {
                    Toggle(model.t(en: "Also move the Windows environment to Trash",
                                   es: "Mover también el entorno de Windows a la Papelera"), isOn: $includeEnvironment)
                    Text(model.t(en: "This can include installed games, settings and saved games.",
                                 es: "Puede contener juegos instalados, ajustes y partidas guardadas."))
                        .foregroundStyle(BWTheme.warnAmber)
                } else {
                    Text(model.t(en: "The environment will be kept.", es: "El entorno se conservará."))
                }
                HStack {
                    Spacer()
                    Button(model.t(en: "Cancel", es: "Cancelar")) { confirmUninstall = false }
                        .keyboardShortcut(.cancelAction)
                    Button(includeEnvironment ? model.t(en: "Remove and move to Trash", es: "Quitar y mover a la Papelera")
                                              : model.t(en: "Remove entry", es: "Quitar ficha"), role: .destructive) {
                        confirmUninstall = false
                        model.removeEntry(app, includingEnvironment: includeEnvironment)
                    }
                }
            }.padding(24).frame(width: 440)
        }
    }

    private func macConditionBanner(_ notice: MacConditions.ConditionNotice) -> some View {
        let tint: Color = notice.isWarning ? BWTheme.warnAmber : BWTheme.metalCyan
        return BWSurfaceCard(cornerRadius: 11, glowTint: notice.isWarning ? BWTheme.warnAmber : nil) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: notice.isWarning ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(notice.title)
                        .font(BWTypography.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                    Text(notice.detail)
                        .font(BWTypography.caption)
                        .fontWeight(.regular)
                        .lineSpacing(BWTypography.captionLineSpacing)
                        .foregroundStyle(Color.white.opacity(0.68))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
        }
    }

    private func crashBanner(_ crash: CrashAnalysis) -> some View {
        BWSurfaceCard(cornerRadius: 11, glowTint: BWTheme.ember) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.octagon.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(BWTheme.emberBright)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(crash.title)
                            .font(BWTypography.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(.white)
                        Text(crash.detail)
                            .font(BWTypography.caption)
                            .fontWeight(.regular)
                            .lineSpacing(BWTypography.captionLineSpacing)
                            .foregroundStyle(Color.white.opacity(0.75))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button {
                        model.lastCrashByApp[app.id] = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.65))
                    }
                    .buttonStyle(BWIconCircleButtonStyle(size: 24, subtle: true))
                    .frame(minWidth: 24, minHeight: 24)
                    .accessibilityLabel(model.t(en: "Dismiss", es: "Cerrar"))
                }

                if !crash.suggestion.isEmpty {
                    Text(crash.suggestion)
                        .font(BWTypography.caption)
                        .lineSpacing(BWTypography.captionLineSpacing)
                        .foregroundStyle(BWTheme.warnAmber)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 22)
                }

                Button(model.t(en: "Ask an assistant about this crash…", es: "Consultar con un asistente…")) {
                    model.assistantExampleApp = app.name
                    model.section = .assistants
                }
                .buttonStyle(.link)
                .padding(.leading, 22)

                Button(model.t(en: "Copy diagnosis", es: "Copiar diagnóstico")) {
                    NSPasteboard.general.clearContents()
                    if NSPasteboard.general.setString([crash.title, crash.detail, crash.suggestion].joined(separator: "\n"), forType: .string) {
                        model.showToast(model.t(en: "Diagnosis copied", es: "Diagnóstico copiado"))
                    }
                }
                .buttonStyle(.link)
                .padding(.leading, 22)
            }
            .padding(10)
        }
    }

    private func openingText(_ phase: SteamOpening) -> String {
        return switch phase {
        case .preparing: model.t(en: "Opening Steam…", es: "Abriendo Steam…")
        case .waiting: model.t(en: "Waiting for the Steam window…", es: "Esperando la ventana de Steam…")
        case .delayed: model.t(en: "Steam is still starting. It may be updating.",
                               es: "Steam sigue iniciando. Puede estar actualizándose.")
        case .unconfirmed: model.t(en: "Steam is running, but no window was detected. Double-click to check again.",
                                   es: "Steam sigue en ejecución. No detectamos su ventana. Hacé doble clic para volver a comprobarlo.")
        }
    }

    private var showcaseHeader: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                AppIconThumbnail(pngPath: app.iconPNGPath, size: 48, name: app.name)
                    .accessibilityHidden(true)
                Text(app.name)
                    .font(BWTypography.title)
                    .tracking(BWTypography.titleTracking)
                    .foregroundStyle(.white)
                    .lineLimit(3)
                    .help(app.name)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { model.selectedAppID = nil } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(BWIconCircleButtonStyle(size: 28))
                .help(model.t(en: "Close details", es: "Cerrar detalles"))
                .accessibilityLabel(model.t(en: "Close details", es: "Cerrar detalles"))
            }

            Group {
                if model.preparingApps.contains(app.id) {
                    ProgressView(model.t(en: "Preparing…", es: "Preparando…")).controlSize(.small)
                } else if let phase = model.steamOpenings[app.id] {
                    HStack(spacing: 8) {
                        if phase == .unconfirmed {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(BWTheme.warnAmber)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        Text(openingText(phase))
                            .font(BWTypography.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                } else if state.isRunning {
                    BWStatusPill(
                        text: model.t(en: "Running", es: "En ejecución"),
                        tint: BWTheme.liveGreen,
                        icon: "circle.fill",
                        isPulsing: true
                    )
                }
            }

            if app.isSteamClient, app.prefixID != nil {
                Button { model.section = .steam(app.id) } label: {
                    Label(model.t(en: "View library", es: "Ver biblioteca"), systemImage: "square.grid.2x2")
                }
                .buttonStyle(BWPressButtonStyle(variant: .primary, fillsWidth: true, minHeight: 36))
            }
            HStack(spacing: 10) {
                if let play = model.steamPlay(for: app), let phase = model.steamGames[play] {
                    SteamGameControl(play: play, phase: phase, detailed: true)
                } else if state.isRunning {
                    Button {
                        model.stop(app)
                    } label: {
                        Label(
                            app.isSteamClient ? model.t(en: "Quit Steam", es: "Cerrar Steam") :
                            app.kind == .game
                                ? model.t(en: "Quit Game", es: "Cerrar juego")
                                : model.t(en: "Quit App", es: "Cerrar app"),
                            systemImage: "stop.fill"
                        )
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .destructive, fillsWidth: true, minHeight: 36))
                    .disabled(model.preparingApps.contains(app.id) || model.hasDelegatedGame(app.id))
                } else {
                    Button {
                        model.launch(app)
                    } label: {
                        if sendingShortcut {
                            HStack(spacing: 7) {
                                ProgressView().controlSize(.small)
                                Text(model.t(en: "Opening in Steam…", es: "Abriendo en Steam…"))
                                    .lineLimit(1).minimumScaleFactor(0.8)
                            }.accessibilityElement(children: .combine)
                        } else {
                            Label(
                                app.steamShortcut != nil ? model.t(en: "Play via Steam", es: "Jugar con Steam") :
                                app.isSteamClient ? model.t(en: "Open Steam", es: "Abrir Steam") :
                                app.kind == .game
                                    ? model.t(en: "Play", es: "Jugar")
                                    : model.t(en: "Open", es: "Abrir"),
                                systemImage: "play.fill"
                            )
                        }
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .primary, fillsWidth: true, minHeight: 36))
                    .focusable()
                    .disabled(sendingShortcut || !model.isSystemReady)
                }

                #if !STEAM_LAB
                if app.detectedStore != nil { EmptyView() }
                else if let shortcut = app.shortcutAppPath {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([shortcut])
                    } label: {
                        Image(systemName: "folder")
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .secondary, minHeight: 36))
                    .help(model.t(en: "Show in Applications", es: "Mostrar en Aplicaciones"))
                    .accessibilityLabel(model.t(en: "Show in Applications", es: "Mostrar en Aplicaciones"))
                } else {
                    Button {
                        model.regenerateShortcut(for: app)
                    } label: {
                        Image(systemName: "plus.app")
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .secondary, minHeight: 36))
                    .help(model.t(en: "Add to Applications", es: "Sumar a Aplicaciones"))
                    .accessibilityLabel(model.t(en: "Add to Applications", es: "Sumar a Aplicaciones"))
                }
                #endif
            }
            if let play = model.steamPlay(for: app), let phase = model.steamGames[play] {
                switch phase {
                case .running:
                    Label(model.t(en: "Game process active", es: "Proceso del juego activo"), systemImage: "circle.fill")
                        .font(.callout).foregroundStyle(BWTheme.liveGreen)
                case .ambiguous, .unconfirmed:
                    Text(model.t(en: "Could not identify a single process. Check Steam before trying again.",
                                 es: "No se identificó un único proceso. Revisá Steam antes de reintentar."))
                        .font(.callout).foregroundStyle(.secondary)
                default: EmptyView()
                }
            }
            SteamLaunchChoice(app: app).disabled(state.isRunning || sendingShortcut)
            #if STEAM_LAB && !BLACKWINE_QA
            if app.isSteamClient {
                Picker("Steam Lab", selection: $model.steamLabMode) {
                    Text("Compatible").tag(SteamLabMode.compatible)
                    Text(model.t(en: "Direct scroll", es: "Scroll directo")).tag(SteamLabMode.direct)
                    Text("GPU · ANGLE").tag(SteamLabMode.angle)
                }
                .disabled(state.isRunning)
                Text(model.t(en: "Exit Steam from its menu before switching modes. GPU may show a blank or frozen window.",
                             es: "Salí de Steam desde su menú para cambiar de modo. Con GPU la ventana podría quedar en blanco o congelarse."))
                    .font(BWTypography.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            #endif
        }
        .padding(18)
        .frame(maxWidth: .infinity)
    }

    private func advancedToggle(title: String, helper: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(BWTypography.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(.white)
                Text(helper)
                    .font(BWTypography.caption)
                    .lineSpacing(BWTypography.captionLineSpacing)
                    .foregroundStyle(Color.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(BWTheme.crimson)
        }
        .padding(.vertical, 2)
    }

    private var profileBinding: Binding<PerformanceProfile> {
        Binding(
            get: { app.graphics.profile },
            set: { newVal in
                var copy = app
                copy.graphics.profile = newVal
                model.updateApp(copy)
            }
        )
    }

    private var kindBinding: Binding<AppKind> {
        Binding(
            get: { app.kind },
            set: { newVal in
                var copy = app
                copy.kind = newVal
                model.updateApp(copy)
            }
        )
    }

    private var legacyCompatibilityBinding: Binding<Bool> {
        Binding(
            get: { !app.graphics.preferMetal4 },
            set: { useLegacy in
                var copy = app
                copy.graphics.preferMetal4 = !useLegacy
                model.updateApp(copy)
            }
        )
    }

    private var metalFXBinding: Binding<Bool> {
        Binding(
            get: { app.graphics.metalFXUpscaling },
            set: { newVal in
                var copy = app
                copy.graphics.metalFXUpscaling = newVal
                model.updateApp(copy)
            }
        )
    }

    private var hudBinding: Binding<Bool> {
        Binding(
            get: { app.graphics.metalHUD },
            set: { newVal in
                var copy = app
                copy.graphics.metalHUD = newVal
                model.updateApp(copy)
            }
        )
    }
}

private struct DetailDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { configuration.isExpanded.toggle() } label: {
                HStack {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption).frame(width: 14).accessibilityHidden(true)
                    configuration.label
                    Spacer(minLength: 0)
                }.frame(minHeight: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable()
            .accessibilityValue(configuration.isExpanded
                ? L10n.t(en: "Expanded", es: "Expandido") : L10n.t(en: "Collapsed", es: "Contraído"))
            if configuration.isExpanded { configuration.content }
        }
    }
}
