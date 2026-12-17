// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import BlackwineCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showDeveloperDetails = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Ajustes")
                    .font(BWTypography.display)
                    .tracking(BWTypography.displayTracking)
                    .foregroundStyle(.white)

                // Calm, plain-language consumer preferences
                BWSurfaceCard {
                    VStack(alignment: .leading, spacing: 18) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Rendimiento predeterminado")
                                .font(BWTypography.headline)
                            Picker(
                                "Rendimiento predeterminado",
                                selection: Binding(
                                    get: { model.settings.defaultProfile },
                                    set: { model.settings.defaultProfile = $0; model.saveSettings() }
                                )
                            ) {
                                ForEach(PerformanceProfile.allCases) { p in
                                    Text(p.displayName).tag(p)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            Text(profileDescription(model.settings.defaultProfile))
                                .font(BWTypography.subheadline)
                                .foregroundStyle(.secondary)
                        }

                        Divider().overlay(Color.white.opacity(0.08))

                        settingToggle(
                            title: "Agregar apps instaladas a Aplicaciones",
                            subtitle: "Te permite abrirlas desde Spotlight, Launchpad o el Dock como cualquier app de Mac.",
                            isOn: Binding(
                                get: { model.settings.createMacShortcutsByDefault },
                                set: { model.settings.createMacShortcutsByDefault = $0; model.saveSettings() }
                            )
                        )

                        Divider().overlay(Color.white.opacity(0.08))

                        settingToggle(
                            title: "Acelerar el inicio de las apps automáticamente",
                            subtitle: "Optimiza tus apps en segundo plano al cerrarlas para que la próxima vez abran más rápido.",
                            isOn: Binding(
                                get: { model.settings.enableFEXAOT },
                                set: { model.settings.enableFEXAOT = $0; model.saveSettings() }
                            )
                        )

                        Divider().overlay(Color.white.opacity(0.08))

                        HStack(alignment: .center, spacing: 16) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Abrir archivos .exe y .msi con blackwine")
                                    .font(BWTypography.headline)
                                Text("Evita que Finder los abra con otras apps (como Parallels Desktop).")
                                    .font(BWTypography.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Fijar predeterminada") {
                                model.setAsDefaultWindowsHandler()
                            }
                            .buttonStyle(BWPressButtonStyle(variant: .secondary))
                        }
                    }
                    .padding(20)
                }

                // Single-line calm status card (only expands guidance if action is actually needed)
                BWSurfaceCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            Image(systemName: model.isSystemReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 18))
                                .foregroundStyle(model.isSystemReady ? BWTheme.liveGreen : BWTheme.warnAmber)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.isSystemReady ? "Todo listo en tu Mac" : "Falta habilitar un permiso en macOS")
                                    .font(BWTypography.headline)
                                Text(model.isSystemReady
                                    ? "Las aplicaciones de Windows se ejecutan de forma nativa en tu Apple Silicon."
                                    : (model.entitlementProbe?.summary ?? "No se encontró el motor de ejecución de blackwine."))
                                    .font(BWTypography.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !model.isSystemReady {
                                Button("Reintentar") {
                                    model.refreshRuntime()
                                }
                                .buttonStyle(BWPressButtonStyle(variant: .secondary))
                            }
                        }

                        if case .blockedByAMFI = model.entitlementProbe {
                            HStack {
                                Text("csrutil enable --without debug")
                                    .font(BWTypography.mono)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                                Button("Copiar comando") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString("csrutil enable --without debug", forType: .string)
                                    model.showToast("Comando copiado")
                                }
                                .buttonStyle(BWPressButtonStyle(variant: .secondary))
                            }
                        }
                    }
                    .padding(20)
                }

                // Technical & developer details: collapsed by default so normal users never see Wine/FEX/DXMT jargon.
                BWSurfaceCard {
                    DisclosureGroup("Información técnica y para desarrolladores", isExpanded: $showDeveloperDetails) {
                        VStack(alignment: .leading, spacing: 14) {
                            Divider().overlay(Color.white.opacity(0.08))
                                .padding(.top, 6)

                            techRow(
                                label: "Motor Wine ARM64",
                                value: model.runtime.map { "\($0.version ?? "12.0") · \($0.source.displayName)" } ?? "No encontrado"
                            )
                            techRow(label: "CPU FEX", value: fexSummary)
                            techRow(label: "Gráficos", value: graphicsSummary)
                            techRow(
                                label: "Caché AOT",
                                value: "\(model.fexCacheStats.compiledCaches) módulos · \(ByteCountFormatter.string(fromByteCount: model.fexCacheStats.totalBytes, countStyle: .file))"
                            )

                            HStack(spacing: 10) {
                                Button("Optimizar caché ahora") {
                                    model.triggerAOTNow()
                                }
                                .buttonStyle(BWPressButtonStyle(variant: .secondary))

                                Button("Cambiar carpeta de runtime…") {
                                    let panel = NSOpenPanel()
                                    panel.canChooseDirectories = true
                                    panel.canChooseFiles = false
                                    if panel.runModal() == .OK, let url = panel.url {
                                        model.settings.customRuntimePath = url
                                        model.saveSettings()
                                    }
                                }
                                .buttonStyle(BWPressButtonStyle(variant: .secondary))

                                if model.settings.customRuntimePath != nil {
                                    Button("Restablecer") {
                                        model.settings.customRuntimePath = nil
                                        model.saveSettings()
                                    }
                                    .buttonStyle(BWPressButtonStyle(variant: .subtle))
                                }
                            }

                            Divider().overlay(Color.white.opacity(0.08))

                            Text("Software libre bajo GNU GPL-3.0 (integrando Wine 12 LGPL-2.1+, FEX MIT, Mullion/DXMT LGPL-2.1+ y WineMetalGL LGPL-3.0). Sin telemetría ni componentes propietarios.")
                                .font(BWTypography.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(BWTypography.headline)
                    .padding(20)
                }
            }
            .padding(24)
            .frame(maxWidth: 660, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: showDeveloperDetails)
    }

    private func settingToggle(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(BWTypography.headline)
                Text(subtitle)
                    .font(BWTypography.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(BWTheme.ember)
        }
    }

    private func profileDescription(_ profile: PerformanceProfile) -> String {
        switch profile {
        case .powerSaver: return "Consume menos batería y mantiene la Mac más fresca."
        case .balanced: return "Buen equilibrio entre fluidez y consumo. Recomendado."
        case .maximum: return "Prioriza la máxima fluidez en juegos exigentes."
        }
    }

    private func techRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(BWTypography.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(BWTypography.mono)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        }
    }

    private var fexSummary: String {
        guard let rt = model.runtime else { return "—" }
        var items: [String] = []
        if rt.hasFEXArm64EC { items.append("ARM64EC") }
        if rt.hasFEXWoW64 { items.append("WoW64") }
        if rt.hasFEXOfflineCompiler { items.append("AOT") }
        return items.isEmpty ? "No detectado" : items.joined(separator: " · ")
    }

    private var graphicsSummary: String {
        guard let rt = model.runtime else { return "—" }
        var items: [String] = []
        if rt.hasDXMT { items.append(rt.hasMetal4 ? "DXMT Metal 4" : "DXMT") }
        if rt.hasDXMTD3D12 { items.append("D3D12") }
        if rt.hasWineMetalGL { items.append("WineMetalGL") }
        return items.isEmpty ? "WineD3D" : items.joined(separator: " · ")
    }
}
