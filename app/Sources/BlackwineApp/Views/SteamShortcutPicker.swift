// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import BlackwineCore
import SwiftUI

/// The same choice is available before the first play and in the inspector.
struct SteamLaunchChoice: View {
    let app: WindowsApp
    @EnvironmentObject private var model: AppModel
    @State private var showing = false

    var body: some View {
        if let current = model.apps.first(where: { $0.id == app.id }),
           current.steamShortcut != nil || (!current.isSteamClient && current.detectedStore == nil &&
                current.kind == .game && !model.steamClients.isEmpty) {
            Button { showing = true } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.t(en: "Launch with", es: "Abrir con"))
                            .font(BWTypography.caption)
                            .foregroundStyle(.secondary)
                        Text(current.steamShortcut.map { "Steam · \($0.name)" } ?? "BlackWine")
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    Text(current.steamShortcut == nil
                         ? model.t(en: "Use Steam…", es: "Usar Steam…")
                         : model.t(en: "Change…", es: "Cambiar…"))
                        .fixedSize()
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                }.font(.callout).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(model.t(en: "Choose direct launch or a Steam shortcut", es: "Elegí el arranque directo o un acceso de Steam"))
            .sheet(isPresented: $showing) {
                SteamShortcutPicker(app: current).environmentObject(model)
            }
        }
    }
}

/// A route belongs to one BlackWine game and a specific Steam client.
/// Selection is explicit even when there is only one shortcut with a matching title.
struct SteamShortcutPicker: View {
    let app: WindowsApp
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var clientID: UUID?
    @State private var shortcuts: [SteamShortcut] = []
    @State private var selection: SteamShortcut?
    @State private var query = ""
    @State private var loading = true
    @State private var problem: String?
    @State private var path: String?
    @State private var registering = false
    @State private var exact: [SteamShortcut] = []
    @State private var refresh = UUID()

    private var client: WindowsApp? { model.steamClients.first { $0.id == clientID } }
    private var matches: [SteamShortcut] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return shortcuts.filter { text.isEmpty || $0.name.localizedStandardContains(text) || $0.executableName.localizedStandardContains(text) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.t(en: "Launch \(app.name) with Steam", es: "Abrir \(app.name) con Steam"))
                .font(.title2.weight(.semibold)).lineLimit(2)
            Text(model.t(en: "Choose the shortcut Steam should run. Steam will use its own Windows environment and launch options.",
                         es: "Elegí el acceso que Steam debe ejecutar. Se usará el entorno de Windows de Steam y las opciones de ese acceso."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.steamClients.count > 1 {
                Picker(model.t(en: "Steam client", es: "Cliente de Steam"), selection: $clientID) {
                    ForEach(Array(model.steamClients.enumerated()), id: \.element.id) { index, item in
                        Text("\(item.name) · \(index + 1)").tag(Optional(item.id))
                    }
                }
            }

            HStack {
                TextField(model.t(en: "Search shortcuts", es: "Buscar accesos"), text: $query)
                    .textFieldStyle(.roundedBorder)
                Button { refresh = UUID() } label: {
                    Label(model.t(en: "Refresh", es: "Actualizar"), systemImage: "arrow.clockwise")
                }.disabled(loading)
            }
            shortcutList
            if let path, let client {
                HStack(spacing: 10) {
                    Text(path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                        .help(path).foregroundStyle(.secondary).textSelection(.enabled)
                    Spacer()
                    if exact.isEmpty, problem == nil {
                        Button(model.t(en: "Create & link", es: "Crear y vincular")) {
                            register(client)
                        }.disabled(loading || model.steamRequests[client.id] != nil)
                    }
                }
                if exact.isEmpty, problem == nil {
                    Text(model.t(en: "With Steam closed, Create & link adds this EXE to Steam’s local shortcuts. It won’t open Steam or the game.",
                                 es: "Con Steam cerrado, Crear y vincular agrega este EXE a los accesos locales de Steam. No abre Steam ni el juego."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            HStack {
                if app.steamShortcut != nil {
                    Button(model.t(en: "Use BlackWine directly", es: "Volver a abrir con BlackWine")) { save(nil) }
                }
                Spacer()
                Button(model.t(en: "Cancel", es: "Cancelar")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(model.t(en: "Use Steam", es: "Usar Steam")) {
                    if let selection, matches.contains(selection) { save(selection) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(loading || selection.map { !matches.contains($0) || $0.clientID != clientID } != false)
            }
        }
        .frame(width: 530).padding(22)
        .disabled(registering)
        .interactiveDismissDisabled(registering)
        .overlay { if registering { ProgressView() } }
        .onAppear {
            clientID = model.steamClients.first { $0.id == app.steamShortcut?.clientID }?.id ?? model.steamClients.first?.id
        }
        .onChange(of: clientID) { _, _ in
            selection = nil
            query = ""
            refresh = UUID()
        }
        .onChange(of: scenePhase) { _, phase in if phase == .active { refresh = UUID() } }
        .task(id: refresh) { await load() }
        .alert(item: $model.alert) { alert in
            Alert(title: Text(alert.title), message: Text(alert.message))
        }
    }

    private var shortcutList: some View {
        List(matches, selection: $selection) { item in
            HStack(spacing: 12) {
                Image(systemName: "gamecontroller").font(.title2).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.headline).lineLimit(1)
                    Text(item.executableName).font(.caption).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if item == app.steamShortcut {
                    Image(systemName: "checkmark.circle.fill")
                        .accessibilityLabel(model.t(en: "Current shortcut", es: "Acceso actual"))
                }
            }
            .padding(.vertical, 4)
            .tag(item)
        }
        .listStyle(.inset)
        .frame(height: 204)
        .overlay {
            if loading {
                ProgressView()
            } else if matches.isEmpty {
                Text(problem ?? (shortcuts.isEmpty
                    ? model.t(en: "No non-Steam games found", es: "No se encontraron juegos externos")
                    : model.t(en: "No matching shortcuts", es: "No se encontraron coincidencias")))
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).padding()
            }
        }
    }

    private func load() async {
        loading = true
        shortcuts = []
        path = nil
        exact = []
        problem = nil
        guard let client, let prefixID = client.prefixID, let prefix = model.prefixManager.prefix(id: prefixID) else {
            loading = false
            problem = SteamShortcut.Issue.unavailable.localizedDescription
            return
        }
        let root = model.prefixManager.storageRoot
        let file = app.executableURL
        let result = await Task.detached(priority: .userInitiated) { () -> (SteamShortcut.Catalog, String, [SteamShortcut])? in
            guard let steam = SteamLibrary(client: client, prefix: prefix, storageRoot: root) else { return nil }
            return (steam.shortcuts(), steam.windowsPath(for: file), steam.shortcuts(matching: file).entries)
        }.value
        guard !Task.isCancelled, clientID == client.id else { return }
        loading = false
        guard let (catalog, windowsPath, matching) = result else {
            problem = SteamShortcut.Issue.unavailable.localizedDescription
            return
        }
        shortcuts = catalog.entries
        problem = catalog.issue?.localizedDescription
        path = windowsPath
        exact = matching
        selection = shortcuts.first { $0 == (selection ?? app.steamShortcut) }
            ?? (matching.count == 1 ? matching.first : nil)
    }

    private func register(_ client: WindowsApp) {
        guard !registering, let id = client.prefixID, let prefix = model.prefixManager.prefix(id: id),
              let source = SteamLibrary(client: client, prefix: prefix, storageRoot: model.prefixManager.storageRoot),
              model.library.app(id: app.id)?.executableURL == app.executableURL else { return }
        registering = true
        model.linkingSteam = true
        let game = app
        Task {
            defer { registering = false; model.linkingSteam = false }
            do {
                let link = try await Task.detached(priority: .userInitiated) {
                    try source.registerShortcut(name: game.name, executable: game.executableURL)
                }.value
                refresh = UUID()
                save(link)
            } catch {
                model.alert = UserAlert(title: model.t(en: "Could not link Steam", es: "No se pudo vincular Steam"),
                                        message: error.localizedDescription)
                refresh = UUID()
            }
        }
    }

    private func save(_ link: SteamShortcut?) {
        guard var current = model.library.app(id: app.id) else {
            problem = SteamShortcut.Issue.unavailable.localizedDescription
            shortcuts = []
            return
        }
        current.steamShortcut = link
        model.updateApp(current)
        if model.library.app(id: app.id)?.steamShortcut == link { dismiss() }
    }
}
