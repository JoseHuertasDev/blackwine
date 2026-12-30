// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import BlackwineCore
import SwiftUI

struct MCPClientSetup: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let client: MCPConnector.Client
    @State private var entry: MCPConnector.Entry = .absent
    private var lastReply: Date? { model.assistantReplies[client] }

    private var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    private var codexHome: URL {
        if let custom = ProcessInfo.processInfo.environment["CODEX_HOME"], !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        return home.appendingPathComponent(".codex")
    }

    private var useCodexCommand: Bool {
        guard client == .codex, entry == .absent else { return false }
        let paths = [home.appendingPathComponent(".local/bin/codex").path, "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        return paths.contains { FileManager.default.isExecutableFile(atPath: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let date = lastReply {
                let time = date.formatted(date: .omitted, time: .shortened)
                Label(model.t(en: "BlackWine replied at \(time)", es: "BlackWine respondió a las \(time)"),
                      systemImage: "checkmark.circle.fill")
                    .font(BWTypography.headline)
                    .foregroundStyle(BWTheme.liveGreen)
            } else {
                Text(instructions)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if client != .cursor || entry == .absent {
                    Button(actionTitle, action: configure)
                        .buttonStyle(BWPressButtonStyle(variant: entry == .present ? .secondary : .primary, minHeight: 36))
                }
                Divider()
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(model.t(en: "Try it in your chat", es: "Probalo en tu chat"))
                    .font(BWTypography.headline)
                HStack(alignment: .center, spacing: 16) {
                    Text("“\(example)”")
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button {
                        if copy(example) {
                            model.showToast(model.t(en: "Example copied", es: "Ejemplo copiado"))
                        }
                    } label: {
                        Label(model.t(en: "Copy example", es: "Copiar ejemplo"), systemImage: "doc.on.doc")
                            .labelStyle(.iconOnly)
                            .frame(width: 20)
                    }
                    .help(model.t(en: "Copy example", es: "Copiar ejemplo"))
                    .buttonStyle(BWPressButtonStyle(variant: .secondary, minHeight: 36))
                }
                if lastReply == nil {
                    Text(model.t(
                        en: "Ask in your own words. You’ll see a confirmation here when BlackWine replies.",
                        es: "Preguntá con tus palabras. Cuando BlackWine le responda a tu asistente, lo vas a ver acá."
                    ))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: client) { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        .animation(BWMotion.hover(reduceMotion: reduceMotion), value: lastReply != nil)
    }

    private var example: String {
        if let name = model.assistantExampleApp {
            return model.t(en: "\(name) crashed. Check its last session in BlackWine and help me fix it.",
                           es: "Se cerró \(name). Revisá la última sesión en BlackWine y ayudame a arreglarlo.")
        }
        return model.t(en: "I have an .exe and want to play on my Mac. Can you check BlackWine and help me get it running?",
                       es: "Tengo un .exe y quiero jugar en mi Mac. ¿Podés revisar BlackWine y ayudarme a hacerlo andar?")
    }

    private func refresh() {
        switch client {
        case .codex:
            entry = MCPConnector.entry(at: codexHome.appendingPathComponent("config.toml"), parse: MCPConnector.codexEntry)
        case .cursor:
            entry = MCPConnector.entry(at: home.appendingPathComponent(".cursor/mcp.json"), parse: MCPConnector.cursorEntry)
        default:
            entry = .absent
        }
    }

    private var instructions: String {
        switch client {
        case .codex:
            if entry == .present {
                return model.t(en: "BlackWine is listed in config.toml. Restart Codex if you just added it.",
                               es: "BlackWine figura en config.toml. Si recién lo agregaste, reiniciá Codex.")
            }
            if useCodexCommand {
                return model.t(en: "Paste the command in Terminal, then restart Codex.",
                               es: "Pegá el comando en Terminal y volvé a abrir Codex.")
            }
            let file = (codexHome.appendingPathComponent("config.toml").path as NSString).abbreviatingWithTildeInPath
            return model.t(
                en: "Add the TOML block to \(file) and restart Codex. Keep just one BlackWine entry.",
                es: "Pegá el bloque TOML en \(file) y reiniciá Codex. Dejá una sola entrada de BlackWine."
            )
        case .cursor:
            if entry == .present {
                return model.t(en: "BlackWine is listed in Cursor. Check that it’s enabled in MCP settings.",
                               es: "BlackWine figura en Cursor. Revisá que esté activo en los ajustes de MCP.")
            }
            if entry == .unknown {
                return model.t(en: "Check ~/.cursor/mcp.json in Cursor. You can copy the JSON from Other.",
                               es: "Revisá ~/.cursor/mcp.json en Cursor. Podés copiar el JSON desde Otros.")
            }
            return model.t(en: "Review the server in Cursor and confirm the installation.",
                           es: "Revisá el servidor en Cursor y confirmá la instalación.")
        case .claude:
            if Bundle.main.bundleURL.path != "/Applications/BlackWine.app" {
                return model.t(en: "Move BlackWine to Applications and open it there to connect Claude Desktop.",
                               es: "Mové BlackWine a Aplicaciones y abrilo desde ahí para conectar Claude Desktop.")
            }
            return model.t(en: "Open the extension and confirm in Claude Desktop.",
                           es: "Abrí la extensión y confirmá en Claude Desktop.")
        case .other:
            return model.t(en: "Add the BlackWine entry to your client’s MCP settings. Keep your other servers.",
                           es: "Agregá la entrada de BlackWine a los ajustes MCP de tu cliente. Conservá los demás servidores.")
        }
    }

    private var actionTitle: String {
        switch client {
        case .codex:
            return useCodexCommand ? model.t(en: "Copy command", es: "Copiar comando")
                : model.t(en: "Copy TOML", es: "Copiar TOML")
        case .cursor: return model.t(en: "Open in Cursor…", es: "Abrir en Cursor…")
        case .claude: return model.t(en: "Open in Claude…", es: "Abrir en Claude…")
        case .other: return model.t(en: "Copy JSON", es: "Copiar JSON")
        }
    }

    private func configure() {
        refresh()
        model.refreshAgentStatus()
        guard let binary = model.cliStatus.bundledMCPPath else {
            model.showToast(model.t(en: "Open the full BlackWine app.", es: "Abrí la app completa de BlackWine."))
            return
        }
        if binary.hasPrefix("/Volumes/") || binary.contains("/AppTranslocation/") {
            model.showToast(model.t(en: "Move BlackWine to Applications and open it there.",
                                    es: "Mové BlackWine a Aplicaciones y abrilo desde ahí."))
            return
        }
        switch client {
        case .codex:
            if useCodexCommand {
                if copy(MCPConnector.codexCommand(binary: binary)) {
                    model.showToast(model.t(en: "Command copied", es: "Comando copiado"))
                }
                return
            }
            guard let text = try? MCPConnector.codexTOML(binary: binary), copy(text) else { return }
            model.showToast(model.t(en: "TOML copied", es: "TOML copiado"))
        case .cursor:
            guard entry == .absent else { return }
            guard let url = MCPConnector.cursorInstallURL(binary: binary),
                  NSWorkspace.shared.urlForApplication(toOpen: url) != nil, NSWorkspace.shared.open(url) else {
                model.showToast(model.t(en: "Install Cursor or use Other to copy JSON.",
                                        es: "Instalá Cursor o copiá el JSON desde Otros."))
                return
            }
            model.showToast(model.t(en: "Continue in Cursor", es: "Continuá en Cursor"))
        case .claude: model.openClaudeDesktopExtension()
        case .other: model.copyMCPConfigToClipboard()
        }
    }

    private func copy(_ text: String) -> Bool {
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(text, forType: .string) { return true }
        model.showToast(model.t(en: "Couldn’t copy. Try again.", es: "No se pudo copiar. Volvé a intentarlo."))
        return false
    }
}
