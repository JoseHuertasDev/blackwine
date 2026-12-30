// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import BlackwineCore
import SwiftUI

enum AgentClient: Hashable { case mcp(MCPConnector.Client), terminal }

struct AssistantsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.t(en: "Use BlackWine from your chat", es: "Usá BlackWine desde tu chat"))
                        .font(BWTypography.display)
                        .tracking(BWTypography.displayTracking)
                        .accessibilityAddTraits(.isHeader)
                    Text(model.t(
                        en: "Tell your AI assistant what you want to do. Once connected, it can ask BlackWine directly and make changes with your permission.",
                        es: "Contale a tu asistente de IA qué querés hacer. Una vez conectado, puede consultar BlackWine directamente y, si le das permiso, hacer cambios por vos."
                    ))
                    .foregroundStyle(.secondary)
                }
                Picker(model.t(en: "Assistant", es: "Asistente"), selection: $model.assistantClient) {
                    Text("Claude").tag(AgentClient.mcp(.claude))
                    Text("Codex").tag(AgentClient.mcp(.codex))
                    Text("Cursor").tag(AgentClient.mcp(.cursor))
                    Text("Terminal").tag(AgentClient.terminal)
                    Text(model.t(en: "Other", es: "Otros")).tag(AgentClient.mcp(.other))
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                switch model.assistantClient {
                case .terminal:
                    BWSurfaceCard { terminalSetup.padding(20) }
                case .mcp(let client):
                    BWSurfaceCard {
                        MCPClientSetup(client: client)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(20)
                    }
                    BWSurfaceCard { permissions.padding(20) }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(24)
            .frame(maxWidth: 660, alignment: .leading)
            .animation(reduceMotion ? nil : BWMotion.hover(reduceMotion: false), value: model.assistantClient)
        }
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
                en: "The CLI uses your shell permissions.",
                es: "La CLI usa tus permisos de consola."
            ))
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(
                model.settings.mcpAllowWrites
                    ? model.t(en: "All assistants can make changes", es: "Todos los asistentes pueden hacer cambios")
                    : model.t(en: "Read-only access", es: "Acceso de solo lectura"),
                systemImage: model.settings.mcpAllowWrites ? "pencil" : "eye"
            )
            .font(.headline)
            .foregroundStyle(model.settings.mcpAllowWrites ? BWTheme.warnAmber : Color.primary)
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            .animation(reduceMotion ? nil : BWMotion.hoverSpring, value: model.settings.mcpAllowWrites)
            Text(model.t(
                en: "Connected assistants can read your library, sessions, logs and shared notes.",
                es: "Los asistentes conectados pueden leer tu biblioteca, sesiones, registros y notas compartidas."
            ))

            Divider()
            settingToggle(
                title: model.t(en: "Allow changes and execution", es: "Permitir cambios y ejecución"),
                subtitle: model.t(
                    en: "All connected assistants can run installers, start or stop games, edit settings and change or delete notes.",
                    es: "Todos los asistentes conectados podrán ejecutar instaladores, abrir o cerrar juegos, cambiar ajustes y editar o borrar notas."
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
}
