// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import BlackwineCore
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private enum AgentClient { case claude, terminal, other }
    private enum Destination { case engine, assistants, about }
    @State private var position = ScrollPosition(idType: Destination.self)
    @State private var agentClient: AgentClient = .claude
    @State private var showDeveloperDetails = false

    private var appVersionLabel: String {
        let ver = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanVer = (ver?.isEmpty == false) ? ver! : "dev"
        if let build, !build.isEmpty {
            return "\(cleanVer) (\(build))"
        }
        return cleanVer
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 16) {
                    Text(model.t(en: "Settings", es: "Ajustes"))
                        .font(BWTypography.display)
                        .tracking(BWTypography.displayTracking)
                        .foregroundStyle(.white)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    sectionLink(model.t(en: "Engine", es: "Motor"), .engine)
                    sectionLink(model.t(en: "AI assistants", es: "Asistentes de IA"), .assistants)
                    sectionLink(model.t(en: "About", es: "Acerca de"), .about)
                }

                if !model.isSystemReady { readiness.id(Destination.engine) }

                // Calm, plain-language consumer preferences
                BWSurfaceCard {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(alignment: .center, spacing: 16) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.t(en: "Language", es: "Idioma"))
                                    .font(BWTypography.headline)
                                Text(model.t(
                                    en: "Matches macOS or switches right away.",
                                    es: "Usa el idioma de macOS o cambia en el momento."
                                ))
                                .font(BWTypography.subheadline)
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Picker(
                                model.t(en: "Language", es: "Idioma"),
                                selection: Binding(
                                    get: { model.settings.language },
                                    set: { model.settings.language = $0; model.saveSettings() }
                                )
                            ) {
                                ForEach(AppLanguage.allCases) { lang in
                                    Text(model.languageDisplayName(lang)).tag(lang)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 190)
                        }

                        Divider().overlay(Color.white.opacity(0.08))

                        VStack(alignment: .leading, spacing: 8) {
                            Text(model.t(en: "Performance for new games and apps", es: "Rendimiento para juegos y apps nuevos"))
                                .font(BWTypography.headline)
                            Picker(
                                model.t(en: "Default performance", es: "Rendimiento predeterminado"),
                                selection: Binding(
                                    get: { model.settings.defaultProfile },
                                    set: { model.settings.defaultProfile = $0; model.saveSettings() }
                                )
                            ) {
                                ForEach(PerformanceProfile.allCases) { p in
                                    Text(p.localizedDisplayName(language: model.resolvedLanguage)).tag(p)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            Text(model.settings.defaultProfile.localizedSubtitle(language: model.resolvedLanguage))
                                .font(BWTypography.subheadline)
                                .contentTransition(.opacity)
                                .animation(reduceMotion ? nil : BWMotion.hoverSpring, value: model.settings.defaultProfile)
                            Text(model.t(en: "For existing titles, open Advanced options in the Library.",
                                         es: "Para los que ya tenés, abrí Opciones avanzadas en su ficha."))
                                .font(BWTypography.subheadline)
                                .foregroundStyle(.secondary)
                        }

                        Divider().overlay(Color.white.opacity(0.08))

                        settingToggle(
                            title: model.t(
                                en: "Add apps to Applications",
                                es: "Sumar apps a Aplicaciones"
                            ),
                            subtitle: model.t(
                                en: "Launch from Spotlight or the Dock.",
                                es: "Abrilas desde Spotlight o el Dock."
                            ),
                            isOn: Binding(
                                get: { model.settings.createMacShortcutsByDefault },
                                set: { model.settings.createMacShortcutsByDefault = $0; model.saveSettings() }
                            )
                        )

                        Divider().overlay(Color.white.opacity(0.08))

                        settingToggle(
                            title: model.t(
                                en: "Faster launches",
                                es: "Inicio más rápido"
                            ),
                            subtitle: model.t(
                                en: "Optimizes apps after you close them so they open quicker next time.",
                                es: "Optimiza las apps al cerrarlas para que abran más rápido la próxima vez."
                            ),
                            isOn: Binding(
                                get: { model.settings.enableFEXAOT },
                                set: { model.settings.enableFEXAOT = $0; model.saveSettings() }
                            )
                        )

                        #if !STEAM_LAB
                        Divider().overlay(Color.white.opacity(0.08))

                        HStack(alignment: .center, spacing: 16) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.t(
                                    en: "Open .exe and .msi with BlackWine",
                                    es: "Abrir .exe y .msi con BlackWine"
                                ))
                                .font(BWTypography.headline)
                                Text(model.t(
                                    en: "Double-click Windows files in Finder to open them here.",
                                    es: "Para que al hacer doble clic en Finder los abra BlackWine."
                                ))
                                .font(BWTypography.subheadline)
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(model.t(en: "Set as Default", es: "Fijar predeterminada")) {
                                model.setAsDefaultWindowsHandler()
                            }
                            .buttonStyle(BWPressButtonStyle(variant: .secondary))
                        }
                        #endif
                    }
                    .padding(20)
                }

                if model.isSystemReady { readiness.id(Destination.engine) }

                agentSettings.id(Destination.assistants)

                // About BlackWine, Support, Guides & Updates
                BWSurfaceCard {
                    VStack(alignment: .leading, spacing: 16) {
                        let primary = model.primarySupportPlatform
                        let secondary = model.secondarySupportPlatform
                        HStack(spacing: 12) {
                            BWBrandMark(size: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("BlackWine")
                                    .font(BWTypography.headline)
                                    .foregroundStyle(.white)
                                Text(model.t(
                                    en: "Version \(appVersionLabel) · Free & Open Source (GPL-3.0)",
                                    es: "Versión \(appVersionLabel) · Software libre (GPL-3.0)"
                                ))
                                .font(BWTypography.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            }
                            Spacer()
                            Button {
                                NSWorkspace.shared.open(primary.url)
                            } label: {
                                Label(
                                    primary.primaryLabel(language: model.resolvedLanguage),
                                    systemImage: primary.systemImage
                                )
                            }
                            .buttonStyle(BWPressButtonStyle(variant: .primary))

                            Button {
                                NSWorkspace.shared.open(secondary.url)
                            } label: {
                                Label(
                                    secondary.shortLabel(language: model.resolvedLanguage),
                                    systemImage: secondary.systemImage
                                )
                            }
                            .buttonStyle(BWPressButtonStyle(variant: .secondary))
                        }

                        Divider().overlay(Color.white.opacity(0.08))

                        HStack(spacing: 10) {
                            Button(model.t(en: "Graphics Guide", es: "Guía gráfica")) {
                                model.showGraphicsGuide = true
                            }
                            .buttonStyle(BWPressButtonStyle(variant: .secondary))

                            Button(model.t(en: "Credits & Licenses", es: "Créditos y licencias")) {
                                model.showOpenSourceNotices = true
                            }
                            .buttonStyle(BWPressButtonStyle(variant: .secondary))

                            Button(model.t(en: "Terms & Diagnostics", es: "Términos y diagnóstico")) {
                                model.showTermsSheet = true
                            }
                            .buttonStyle(BWPressButtonStyle(variant: .secondary))

                            #if !STEAM_LAB
                            Spacer()

                            Button(model.isCheckingUpdates
                                ? model.t(en: "Checking…", es: "Buscando…")
                                : model.t(en: "Check for Updates", es: "Buscar actualizaciones")
                            ) {
                                model.checkForAppUpdates()
                            }
                            .buttonStyle(BWPressButtonStyle(variant: .secondary))
                            .disabled(model.isCheckingUpdates)
                            #endif
                        }

                        if let updateMsg = model.appUpdateStatusMessage {
                            HStack(spacing: 10) {
                                Text(updateMsg)
                                    .font(BWTypography.caption)
                                    .foregroundStyle(Color.white.opacity(0.75))
                                if let release = model.availableAppUpdate {
                                    Button(model.t(en: "Download", es: "Descargar")) {
                                        NSWorkspace.shared.open(release.url)
                                    }
                                    .buttonStyle(BWPressButtonStyle(variant: .primary))
                                }
                            }
                        }
                    }
                    .padding(20)
                }
                .id(Destination.about)

                // Technical & developer details: collapsed by default so normal users never see Wine/FEX/DXMT jargon.
                BWSurfaceCard {
                    DisclosureGroup(
                        model.t(en: "Technical details", es: "Detalles técnicos"),
                        isExpanded: $showDeveloperDetails
                    ) {
                        VStack(alignment: .leading, spacing: 14) {
                            Divider().overlay(Color.white.opacity(0.08))
                                .padding(.top, 6)

                            techRow(
                                label: model.t(en: "Wine ARM64 Engine", es: "Motor Wine ARM64"),
                                value: model.runtime.map { "\($0.version ?? "12.0") · \($0.source.displayName)" }
                                    ?? model.t(en: "Not found", es: "No encontrado")
                            )
                            techRow(label: "FEX CPU", value: fexSummary)
                            techRow(label: model.t(en: "Graphics", es: "Gráficos"), value: graphicsSummary)
                            techRow(
                                label: model.t(en: "AOT Cache", es: "Caché AOT"),
                                value: model.t(
                                    en: "\(model.fexCacheStats.compiledCaches) modules · \(ByteCountFormatter.string(fromByteCount: model.fexCacheStats.totalBytes, countStyle: .file))",
                                    es: "\(model.fexCacheStats.compiledCaches) módulos · \(ByteCountFormatter.string(fromByteCount: model.fexCacheStats.totalBytes, countStyle: .file))"
                                )
                            )

                            HStack(spacing: 10) {
                                Button(model.t(en: "Optimize cache now", es: "Optimizar caché ahora")) {
                                    model.triggerAOTNow()
                                }
                                .buttonStyle(BWPressButtonStyle(variant: .secondary))

                                #if !STEAM_LAB
                                Button(model.t(en: "Change runtime folder…", es: "Cambiar carpeta de runtime…")) {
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
                                    Button(model.t(en: "Reset", es: "Restablecer")) {
                                        model.settings.customRuntimePath = nil
                                        model.saveSettings()
                                    }
                                    .buttonStyle(BWPressButtonStyle(variant: .subtle))
                                }
                                #endif
                            }

                            Divider().overlay(Color.white.opacity(0.08))

                            Text(model.t(
                                en: "Free software under GNU GPL-3.0-or-later (Wine 12 LGPL-2.1+, FEX MIT, Mullion/DXMT LGPL-2.1+, WineMetalGL LGPL-3.0). Official releases send anonymous crash, FPS, and hardware reports per the Terms of Use (off in source builds without BLACKWINE_TELEMETRY_URL).",
                                es: "Software libre bajo GNU GPL-3.0-or-later (Wine 12 LGPL-2.1+, FEX MIT, Mullion/DXMT LGPL-2.1+, WineMetalGL LGPL-3.0). Las versiones oficiales mandan reportes anónimos de fallos, FPS y hardware según los Términos de uso (apagado si compilás sin BLACKWINE_TELEMETRY_URL)."
                            ))
                            .font(BWTypography.caption)
                            .lineSpacing(BWTypography.captionLineSpacing)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .font(BWTypography.headline)
                    .padding(20)
                }
            }
            .scrollTargetLayout()
            .padding(24)
            .frame(maxWidth: 660, alignment: .leading)
        }
        .scrollPosition($position)
        .scrollContentBackground(.hidden)
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: showDeveloperDetails)
        .onAppear {
            model.refreshSystemChecks()
        }
    }

    private func sectionLink(_ title: String, _ destination: Destination) -> some View {
        Button(title) {
            withAnimation(reduceMotion ? nil : BWMotion.uiSpring) {
                position.scrollTo(id: destination, anchor: .top)
            }
        }
        .buttonStyle(.link)
    }

    private var readiness: some View {
        // System requirements & engine readiness card
        BWSurfaceCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: model.isSystemReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(model.isSystemReady ? BWTheme.liveGreen : BWTheme.warnAmber)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.isSystemReady
                            ? model.t(en: "Ready", es: "Todo listo")
                            : model.t(en: "Needs setup", es: "Falta configurar")
                        )
                        .font(BWTypography.headline)
                        Text(statusSummarySubtitle)
                            .font(BWTypography.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    #if STEAM_LAB
                    if !model.isSystemReady {
                        Button(model.t(en: "Retry", es: "Reintentar")) { model.refreshRuntime() }
                    }
                    #else
                    if model.runtime == nil && !model.isDownloadingRuntime && RuntimeDownloader.configuredComponentsURL() != nil {
                        Button(model.t(en: "Install Engine", es: "Instalar motor")) {
                            model.downloadRuntime()
                        }
                        .buttonStyle(BWPressButtonStyle(variant: .primary))
                    } else if model.runtime == nil && !model.isDownloadingRuntime {
                        Button(model.t(en: "Locate engine…", es: "Buscar motor…")) {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            if panel.runModal() == .OK, let folder = panel.url {
                                model.settings.customRuntimePath = folder
                                model.saveSettings()
                            }
                        }.buttonStyle(BWPressButtonStyle(variant: .secondary))
                    } else if !model.isSystemReady && !model.isDownloadingRuntime {
                        Button(model.t(en: "Retry", es: "Reintentar")) {
                            model.refreshSystemChecks()
                            model.refreshRuntime()
                        }
                        .buttonStyle(BWPressButtonStyle(variant: .secondary))
                    }
                    #endif
                }

                if model.isDownloadingRuntime {
                    VStack(alignment: .leading, spacing: 6) {
                        if let progress = model.runtimeDownloadProgress {
                            ProgressView(value: progress)
                                .tint(BWTheme.emberBright)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                        }
                        if let status = model.runtimeDownloadStatus {
                            Text(status)
                                .font(BWTypography.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }

                if let dlError = model.runtimeDownloadError {
                    Text(dlError)
                        .font(BWTypography.caption)
                        .foregroundStyle(Color(red: 0.98, green: 0.48, blue: 0.48))
                }

                Divider().overlay(Color.white.opacity(0.08))

                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.systemReport.items) { item in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: requirementSymbol(item.status))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(requirementColor(item.status))
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title)
                                    .font(BWTypography.subheadline)
                                    .fontWeight(.medium)
                                Text(item.detail)
                                    .font(BWTypography.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                    }
                }
            }
            .padding(20)
        }

    }

    private var statusSummarySubtitle: String {
        if model.isSystemReady {
            return model.t(
                en: "Running natively on Apple Silicon.",
                es: "Corriendo nativo en Apple Silicon."
            )
        }
        if let blocked = model.systemReport.items.first(where: { $0.status == .blocked }) {
            return blocked.detail
        }
        #if STEAM_LAB
        if model.runtime == nil {
            return model.t(en: "The lab needs its bundled engine.", es: "El laboratorio necesita el motor incluido en la app.")
        }
        #endif
        if model.runtime == nil {
            return model.t(
                en: "Engine not installed yet.",
                es: "Todavía falta instalar el motor."
            )
        }
        return model.t(
            en: "Check the engine folder and try again.",
            es: "Revisá la carpeta del motor y probá de nuevo."
        )
    }

    private var agentSettings: some View {
        BWSurfaceCard {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.t(en: "Connect an AI assistant", es: "Conectá tu asistente de IA"))
                        .font(BWTypography.title)
                    Text(model.t(
                        en: "Ask your assistant to review a game’s last session or check how BlackWine runs it.",
                        es: "Pedile que revise la última sesión de un juego o cómo lo ejecuta BlackWine."
                    ))
                    .font(.body)
                    .foregroundStyle(.secondary)
                }

                Picker(model.t(en: "Assistant client", es: "Cliente del asistente"), selection: $agentClient) {
                    Text("Claude Desktop").tag(AgentClient.claude)
                    Text("Terminal").tag(AgentClient.terminal)
                    Text(model.t(en: "Other MCP clients", es: "Otros clientes MCP")).tag(AgentClient.other)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Group {
                    if agentClient == .terminal {
                        terminalSetup
                    } else {
                        desktopSetup
                    }
                }
                .id(agentClient)
                .transition(.opacity)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(20)
        }
        .animation(reduceMotion ? nil : BWMotion.hoverSpring, value: agentClient)
        .onAppear { model.refreshAgentStatus() }
    }

    private var terminalSetup: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.cliStatus.isInstalledOnPath {
                Label(model.t(en: "Commands linked in ~/.local/bin", es: "Comandos enlazados en ~/.local/bin"),
                      systemImage: "checkmark.circle")
                    .font(.headline)
                Text(model.t(en: "Check the version in Terminal.", es: "Comprobá la versión en Terminal."))
                HStack {
                    let command = "blackwine --version"
                    Text(command).font(.body.monospaced()).textSelection(.enabled)
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        if NSPasteboard.general.setString(command, forType: .string) {
                            model.showToast(model.t(en: "Command copied", es: "Comando copiado"))
                        } else {
                            model.showToast(model.t(en: "Couldn’t copy the command", es: "No se pudo copiar el comando"))
                        }
                    } label: {
                        Label(model.t(en: "Copy", es: "Copiar"), systemImage: "doc.on.doc")
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .secondary))
                }
                Text(model.t(en: "If Terminal can’t find the command, add ~/.local/bin to your PATH.",
                             es: "Si Terminal no encuentra el comando, agregá ~/.local/bin a tu PATH."))
                    .textSelection(.enabled)
            } else {
                Text(model.t(
                    en: "Add blackwine and blackwinectl to ~/.local/bin without an administrator password.",
                    es: "Agregá blackwine y blackwinectl a ~/.local/bin sin contraseña de administrador."
                ))
                Button(model.t(en: "Install commands", es: "Instalar comandos")) {
                    model.installCLITool()
                }
                .buttonStyle(BWPressButtonStyle(variant: .primary))
            }
            Text(model.t(
                en: "Terminal agents use your shell permissions. The MCP settings only apply to desktop clients.",
                es: "Los agentes de terminal usan tus permisos de consola. Los ajustes de MCP solo se aplican a clientes de escritorio."
            ))
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    private var desktopSetup: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(
                model.settings.mcpAllowWrites
                    ? model.t(en: "Changes and execution allowed", es: "Cambios y ejecución permitidos")
                    : model.t(en: "Read only", es: "Solo lectura"),
                systemImage: model.settings.mcpAllowWrites ? "pencil" : "eye"
            )
            .font(.headline)
            .foregroundStyle(model.settings.mcpAllowWrites ? BWTheme.warnAmber : Color.primary)
            .contentTransition(.symbolEffect(.replace))
            .animation(reduceMotion ? nil : BWMotion.hoverSpring, value: model.settings.mcpAllowWrites)
            Text(model.t(
                en: "Connected clients can read your library, sessions, logs and shared notes.",
                es: "Los clientes conectados pueden leer tu biblioteca, sesiones, registros y notas compartidas."
            ))

            if agentClient == .claude {
                Button(model.t(en: "Open extension in Claude…", es: "Abrir extensión en Claude…")) {
                    model.openClaudeDesktopExtension()
                }
                .buttonStyle(BWPressButtonStyle(variant: .primary))
                Text(model.t(
                    en: "Confirm in Claude Desktop, then ask it to check which BlackWine runtime is installed.",
                    es: "Confirmá en Claude Desktop y pedile que consulte qué motor de BlackWine tenés instalado."
                ))
                .font(.callout)
                .foregroundStyle(.secondary)
            } else {
                Button(model.t(en: "Copy MCP configuration", es: "Copiar configuración MCP")) {
                    model.copyMCPConfigToClipboard()
                }
                .buttonStyle(BWPressButtonStyle(variant: .primary))
                Text(model.t(
                    en: "Paste the JSON into your client’s MCP settings, then ask it to check your BlackWine runtime.",
                    es: "Pegá el JSON en tu cliente MCP y pedile que consulte qué motor usa BlackWine."
                ))
                .font(.callout)
                .foregroundStyle(.secondary)
            }

            Divider()
            settingToggle(
                title: model.t(en: "Allow changes and execution", es: "Permitir cambios y ejecución"),
                subtitle: model.t(
                    en: "All MCP clients can run installers, start or stop games, edit settings and change or delete notes.",
                    es: "Todos los clientes MCP podrán ejecutar instaladores, abrir o cerrar juegos, cambiar ajustes y editar o borrar notas."
                ),
                isOn: agentPreference(\.mcpAllowWrites)
            )
            settingToggle(
                title: model.t(en: "Hide personal paths", es: "Ocultar rutas personales"),
                subtitle: model.t(
                    en: "Hide your macOS username and home folder in MCP logs, sessions and shared notes.",
                    es: "Oculta tu usuario y carpeta de inicio en registros, sesiones y notas de MCP."
                ),
                isOn: agentPreference(\.mcpRedactLogs)
            )
        }
    }

    private func agentPreference(_ key: WritableKeyPath<AppSettings, Bool>) -> Binding<Bool> {
        Binding(
            get: { model.settings[keyPath: key] },
            set: { model.saveAgentPreference(key, value: $0) }
        )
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

    private func requirementSymbol(_ status: RequirementStatus) -> String {
        switch status {
        case .ok: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .blocked: return "xmark.octagon.fill"
        }
    }

    private func requirementColor(_ status: RequirementStatus) -> Color {
        switch status {
        case .ok: return BWTheme.liveGreen
        case .warning: return BWTheme.warnAmber
        case .blocked: return .red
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
                .monospacedDigit()
                .textSelection(.enabled)
        }
    }

    private var fexSummary: String {
        guard let rt = model.runtime else { return "-" }
        var items: [String] = []
        if rt.hasFEXArm64EC { items.append("ARM64EC") }
        if rt.hasFEXWoW64 { items.append("WoW64") }
        if rt.hasFEXOfflineCompiler { items.append("AOT") }
        return items.isEmpty ? model.t(en: "Not detected", es: "No detectado") : items.joined(separator: " · ")
    }

    private var graphicsSummary: String {
        guard let rt = model.runtime else { return "-" }
        var items: [String] = []
        if rt.hasDXMT { items.append(rt.hasMetal4 ? "DXMT Metal 4" : "DXMT") }
        if rt.hasDXMTD3D12 { items.append("D3D12") }
        if rt.hasWineMetalGL { items.append("WineMetalGL") }
        return items.isEmpty ? "WineD3D" : items.joined(separator: " · ")
    }
}
