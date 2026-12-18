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
                                Text(model.t(en: "Performance", es: "Rendimiento"))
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

                            Button(model.t(en: "Recreate Applications shortcut", es: "Recrear acceso en Aplicaciones")) {
                                model.regenerateShortcut(for: app)
                            }
                            .buttonStyle(BWPressButtonStyle(variant: .secondary))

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
                            .font(BWTypography.subheadline)
                        }
                        .font(BWTypography.subheadline)
                        .padding(.top, 10)
                    }
                    .font(BWTypography.headline)
                    .foregroundStyle(.white)

                    Divider().overlay(Color.white.opacity(0.08))

                    Button(model.t(en: "Uninstall…", es: "Desinstalar…")) {
                        confirmUninstall = true
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .destructive, fillsWidth: true, minHeight: 34))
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
        .confirmationDialog(
            model.t(en: "Uninstall \(app.name)?", es: "¿Desinstalar \(app.name)?"),
            isPresented: $confirmUninstall,
            titleVisibility: .visible
        ) {
            Button(model.t(en: "Move to Trash", es: "Mover a la Papelera"), role: .destructive) {
                model.uninstall(app)
            }
            Button(model.t(en: "Cancel", es: "Cancelar"), role: .cancel) {}
        } message: {
            Text(model.t(
                en: "\(app.name) and its container will be moved to the Trash.",
                es: "\(app.name) y sus archivos de entorno se moverán a la Papelera."
            ))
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
            }
            .padding(10)
        }
    }

    private var showcaseHeader: some View {
        VStack(spacing: 14) {
            ZStack {
                if !reduceTransparency, let img = BWIconImageCache.image(for: app.iconPNGPath) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 120, height: 120)
                        .blur(radius: 30)
                        .opacity(0.32)
                }
                AppIconThumbnail(pngPath: app.iconPNGPath, size: 84)
                    .shadow(color: .black.opacity(0.55), radius: 14, y: 6)
            }

            VStack(spacing: 6) {
                Text(app.name)
                    .font(BWTypography.title)
                    .tracking(BWTypography.titleTracking)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                if state.isRunning {
                    BWStatusPill(
                        text: model.t(en: "Running", es: "En ejecución"),
                        tint: BWTheme.liveGreen,
                        icon: "circle.fill",
                        isPulsing: true
                    )
                }
            }

            HStack(spacing: 10) {
                if state.isRunning {
                    Button {
                        model.stop(app)
                    } label: {
                        Label(
                            app.kind == .game
                                ? model.t(en: "Quit Game", es: "Cerrar juego")
                                : model.t(en: "Quit App", es: "Cerrar app"),
                            systemImage: "stop.fill"
                        )
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .destructive, fillsWidth: true, minHeight: 36))
                } else {
                    Button {
                        model.launch(app)
                    } label: {
                        Label(
                            app.kind == .game
                                ? model.t(en: "Play", es: "Jugar")
                                : model.t(en: "Open", es: "Abrir"),
                            systemImage: "play.fill"
                        )
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .primary, fillsWidth: true, minHeight: 36))
                }

                if let shortcut = app.shortcutAppPath {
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
            }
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
