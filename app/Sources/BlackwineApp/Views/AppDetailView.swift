// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import BlackwineCore
import SwiftUI

struct AppDetailView: View {
    let app: WindowsApp
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showAdvanced = false
    @State private var showLogs = false
    @State private var confirmUninstall = false

    private var state: LaunchState { model.launchStates[app.id] ?? .idle }
    private var logs: [LogLine] { model.logsByApp[app.id] ?? [] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                showcaseHeader
                Divider().overlay(Color.white.opacity(0.08))

                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Categoría")
                            .font(BWTypography.caption)
                            .foregroundStyle(Color.white.opacity(0.60))
                        Picker("Categoría", selection: kindBinding) {
                            Text("App").tag(AppKind.application)
                            Text("Juego").tag(AppKind.game)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }

                    DisclosureGroup("Opciones avanzadas", isExpanded: $showAdvanced) {
                        VStack(alignment: .leading, spacing: 12) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Energía y fluidez")
                                    .font(BWTypography.caption)
                                    .foregroundStyle(Color.white.opacity(0.60))
                                Picker("Energía y fluidez", selection: profileBinding) {
                                    ForEach(PerformanceProfile.allCases) { profile in
                                        Text(profile.displayName).tag(profile)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                Text(humanProfileSubtitle(app.graphics.profile))
                                    .font(BWTypography.caption)
                                    .foregroundStyle(Color.white.opacity(0.55))
                            }

                            if app.kind == .game {
                                Divider().overlay(Color.white.opacity(0.08))
                                advancedToggle(
                                    title: "Ganar fluidez en juegos pesados",
                                    helper: "Sube los FPS en pantallas grandes. Si notás texto borroso, dejalo apagado.",
                                    isOn: metalFXBinding
                                )
                                advancedToggle(
                                    title: "Modo compatibilidad",
                                    helper: "Activalo solo si un juego antiguo tiene errores de imagen o se cierra.",
                                    isOn: legacyCompatibilityBinding
                                )
                                advancedToggle(
                                    title: "Mostrar medidor de FPS",
                                    helper: "Muestra la velocidad en pantalla mientras jugás.",
                                    isOn: hudBinding
                                )
                            }

                            Divider().overlay(Color.white.opacity(0.08))

                            Button("Volver a crear acceso en Aplicaciones") {
                                model.regenerateShortcut(for: app)
                            }
                            .buttonStyle(BWPressButtonStyle(variant: .secondary))

                            DisclosureGroup("Registro de diagnóstico (\(logs.count))", isExpanded: $showLogs) {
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
                            }
                            .font(BWTypography.subheadline)
                        }
                        .font(BWTypography.subheadline)
                        .padding(.top, 10)
                    }
                    .font(BWTypography.headline)
                    .foregroundStyle(.white)

                    Divider().overlay(Color.white.opacity(0.08))

                    Button("Desinstalar…") {
                        confirmUninstall = true
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .destructive, fillsWidth: true, minHeight: 34))
                }
                .padding(18)
            }
        }
        .scrollContentBackground(.hidden)
        .background(BWTheme.obsidianSidebar.opacity(0.88))
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(width: 0.75)
        }
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: showAdvanced)
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: showLogs)
        .confirmationDialog(
            "¿Desinstalar \(app.name)?",
            isPresented: $confirmUninstall,
            titleVisibility: .visible
        ) {
            Button("Mover a la Papelera", role: .destructive) {
                model.uninstall(app)
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("\(app.name) y sus archivos se moverán a la Papelera.")
        }
    }

    private var showcaseHeader: some View {
        VStack(spacing: 14) {
            ZStack {
                if let pngPath = app.iconPNGPath, let img = NSImage(contentsOf: pngPath) {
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
                        text: "En ejecución",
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
                        Label(app.kind == .game ? "Cerrar juego" : "Cerrar app", systemImage: "stop.fill")
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .destructive, fillsWidth: true, minHeight: 36))
                } else {
                    Button {
                        model.launch(app)
                    } label: {
                        Label(app.kind == .game ? "Jugar" : "Abrir", systemImage: "play.fill")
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
                    .help("Mostrar en Aplicaciones")
                    .accessibilityLabel("Mostrar en Aplicaciones")
                } else {
                    Button {
                        model.regenerateShortcut(for: app)
                    } label: {
                        Image(systemName: "plus.app")
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .secondary, minHeight: 36))
                    .help("Sumar a Aplicaciones")
                    .accessibilityLabel("Sumar a Aplicaciones")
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

    private func humanProfileSubtitle(_ profile: PerformanceProfile) -> String {
        switch profile {
        case .powerSaver: return "Ahorra batería y mantiene la Mac más fresca."
        case .balanced: return "Equilibrio entre fluidez y batería."
        case .maximum: return "Máxima fluidez por defecto para juegos exigentes."
        }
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
