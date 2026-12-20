// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import BlackwineCore
import SwiftUI
import UniformTypeIdentifiers

struct AddExistingGameSheet: View {
    let initialURL: URL?

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var selectedFolder: URL?
    @State private var candidateRelativePaths: [String] = []
    @State private var selectedRelativePath: String = ""
    @State private var appName: String = ""
    @State private var userEditedName: Bool = false
    @State private var appKind: AppKind = .game
    @State private var createShortcut: Bool = true
    @State private var previewIcon: NSImage?
    @State private var matches: [SteamShortcut] = []
    private enum Route: Hashable {
        case choose, direct, steam(SteamShortcut), create(UUID)

        var shortcut: SteamShortcut? {
            if case .steam(let link) = self { return link }
            return nil
        }
    }
    @State private var route: Route = .choose
    @State private var registering = false
    @State private var checkedURL: URL?
    private var candidateURL: URL? {
        selectedRelativePath.isEmpty ? nil : selectedFolder?.appendingPathComponent(selectedRelativePath)
    }

    @State private var isScanning: Bool = false
    @State private var scanID = UUID()
    @State private var showAlternateExecutables: Bool = false
    @State private var scanError: String?
    @State private var isFolderDropTargeted = false

    private var isNameEmpty: Bool {
        appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                iconPreview
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.t(
                        en: "Add Installed Game or App",
                        es: "Agregar juego o app ya instalada"
                    ))
                    .font(BWTypography.title)
                    .tracking(BWTypography.titleTracking)
                    .foregroundStyle(.white)
                    .lineLimit(1)

                    Text(model.t(
                        en: "Your files stay where they are.",
                        es: "Tus archivos no se mueven ni se modifican."
                    ))
                    .font(BWTypography.subheadline)
                    .lineSpacing(BWTypography.subheadlineLineSpacing)
                    .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if let installed = model.lastInstalledApp {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(BWTheme.liveGreen)
                        Text(model.installationReceipt(installed, wantedShortcut: createShortcut))
                            .font(BWTypography.headline)
                    }
                    SteamLaunchChoice(app: installed)
                    HStack {
                        Spacer()
                        Button(model.t(en: "Close", es: "Cerrar")) {
                            model.lastInstalledApp = nil
                            dismiss()
                        }
                        .buttonStyle(BWPressButtonStyle(variant: .secondary))
                        .keyboardShortcut(.cancelAction)
                        Button(installed.isSteamClient ? model.t(en: "View games", es: "Ver juegos") : installed.kind == .game
                            ? model.t(en: "Play Now", es: "Jugar ahora")
                            : model.t(en: "Open Now", es: "Abrir ahora")
                        ) {
                            model.lastInstalledApp = nil
                            dismiss()
                            model.openFromLibrary(installed)
                        }
                        .buttonStyle(BWPressButtonStyle(variant: .primary))
                        .keyboardShortcut(.defaultAction)
                    }
                }
            } else if model.isInstalling {
                InstallationActivity(compact: false)
            } else if isScanning {
                VStack(alignment: .leading, spacing: 12) {
                    ProgressView()
                        .controlSize(.regular)
                    Text(model.t(en: "Scanning folder…", es: "Analizando carpeta…"))
                        .font(BWTypography.body)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    BWSurfaceCard(glowTint: isFolderDropTargeted ? BWTheme.emberBright : nil) {
                        HStack(spacing: 12) {
                            Image(systemName: isFolderDropTargeted ? "arrow.down.doc.fill" : "folder.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(BWTheme.emberBright)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(selectedFolder?.lastPathComponent ?? model.t(
                                    en: "No folder selected",
                                    es: "Ninguna carpeta seleccionada"
                                ))
                                .font(BWTypography.headline)
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                if !selectedRelativePath.isEmpty {
                                    Text(selectedRelativePath)
                                        .font(BWTypography.caption)
                                        .foregroundStyle(Color.white.opacity(0.55))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                } else {
                                    Text(model.t(
                                        en: "Choose or drop a folder or .exe here",
                                        es: "Elegí o soltá una carpeta o .exe acá"
                                    ))
                                    .font(BWTypography.caption)
                                    .foregroundStyle(Color.white.opacity(0.50))
                                    .lineLimit(1)
                                }
                            }
                            Spacer()
                            Button(selectedFolder == nil
                                ? model.t(en: "Choose…", es: "Elegir…")
                                : model.t(en: "Change…", es: "Cambiar…")
                            ) {
                                pickFolderOrExecutable()
                            }
                            .buttonStyle(BWPressButtonStyle(variant: .secondary))
                        }
                        .padding(12)
                    }
                    .scaleEffect(reduceMotion ? 1.0 : (isFolderDropTargeted ? 1.015 : 1.0))
                    .onDrop(of: [.fileURL], isTargeted: $isFolderDropTargeted) { providers in
                        handleFolderDropProviders(providers)
                    }
                    .animation(BWMotion.gesture(reduceMotion: reduceMotion), value: isFolderDropTargeted)

                    if let scanError {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(BWTheme.warnAmber)
                            Text(scanError)
                                .fixedSize(horizontal: false, vertical: true)
                                .font(BWTypography.subheadline)
                                .lineSpacing(BWTypography.subheadlineLineSpacing)
                                .foregroundStyle(Color.white.opacity(0.85))
                        }
                        .transition(.opacity)
                    } else if !selectedRelativePath.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(model.t(en: "Name", es: "Nombre"))
                                .font(BWTypography.caption)
                                .foregroundStyle(.secondary)
                            TextField(
                                model.t(en: "Game or app name", es: "Nombre del juego o app"),
                                text: Binding(
                                    get: { appName },
                                    set: { newValue in
                                        appName = newValue
                                        userEditedName = true
                                    }
                                )
                            )
                            .textFieldStyle(.roundedBorder)
                            if let folder = selectedFolder, isNameEmpty {
                                Text(model.t(
                                    en: "Will use folder name: \(folder.lastPathComponent)",
                                    es: "Se usará el nombre de la carpeta: \(folder.lastPathComponent)"
                                ))
                                .font(BWTypography.caption)
                                .lineSpacing(BWTypography.captionLineSpacing)
                                .foregroundStyle(Color.white.opacity(0.56))
                                .transition(.opacity)
                            }
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text(model.t(en: "Kind", es: "Categoría"))
                                .font(BWTypography.caption)
                                .foregroundStyle(.secondary)
                            Picker(model.t(en: "Kind", es: "Categoría"), selection: $appKind) {
                                Text(model.t(en: "App", es: "Aplicación")).tag(AppKind.application)
                                Text(model.t(en: "Game", es: "Juego")).tag(AppKind.game)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }

                        #if !STEAM_LAB
                        Toggle(
                            model.t(en: "Add to Applications", es: "Agregar a Aplicaciones"),
                            isOn: $createShortcut
                        )
                        .font(BWTypography.body)
                        .tint(BWTheme.ember)

                        #endif
                        if candidateRelativePaths.count > 1 {
                            DisclosureGroup(
                                model.t(en: "Choose another executable…", es: "Elegir otro ejecutable…"),
                                isExpanded: $showAlternateExecutables
                            ) {
                                ScrollView {
                                    VStack(alignment: .leading, spacing: 4) {
                                        ForEach(candidateRelativePaths, id: \.self) { relPath in
                                            let isChosen = relPath == selectedRelativePath
                                            Button {
                                                selectCandidate(relativePath: relPath)
                                            } label: {
                                                HStack(spacing: 8) {
                                                    Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                                                        .font(.system(size: 12))
                                                        .foregroundStyle(isChosen ? BWTheme.emberBright : Color.white.opacity(0.45))
                                                    Text(relPath)
                                                        .font(BWTypography.subheadline)
                                                        .foregroundStyle(isChosen ? .white : Color.white.opacity(0.78))
                                                        .lineLimit(1)
                                                        .truncationMode(.middle)
                                                    Spacer()
                                                }
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 5)
                                                .background(
                                                    isChosen
                                                        ? (reduceTransparency ? BWTheme.obsidianCard : Color.white.opacity(0.08))
                                                        : Color.clear,
                                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                )
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                        .strokeBorder(
                                                            isChosen && contrast == .increased ? Color.white.opacity(0.32) : .clear,
                                                            lineWidth: 0.75
                                                        )
                                                )
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                                .frame(maxHeight: 130)
                                .bwScrollEdgeFade(top: 10, bottom: 10)
                                .padding(.top, 6)
                            }
                            .font(BWTypography.subheadline)
                            .foregroundStyle(Color.white.opacity(0.85))
                        }
                    }
                }

                if !model.steamClients.isEmpty, candidateURL != nil, checkedURL == candidateURL {
                    if model.steamClients.count == 1, let client = model.steamClients.first, matches.count <= 1 {
                        Picker(model.t(en: "Launch with", es: "Abrir con"), selection: $route) {
                            Text("BlackWine").tag(Route.direct)
                            Text("Steam").tag(matches.first.map(Route.steam) ?? Route.create(client.id))
                        }
                        .pickerStyle(.segmented).fixedSize()
                    } else {
                        Picker(model.t(en: "Launch with", es: "Abrir con"), selection: $route) {
                            if matches.count > 1 {
                                Text(model.t(en: "Choose…", es: "Elegí…")).tag(Route.choose)
                            }
                            Text("BlackWine").tag(Route.direct)
                            ForEach(matches, id: \.self) { link in
                                let suffix = matches.count > 1 ? " · \(link.id)" : ""
                                Text("Steam · \(link.name)\(suffix)").tag(Route.steam(link))
                            }
                            ForEach(Array(model.steamClients.enumerated()), id: \.element.id) { index, client in
                                if !matches.contains(where: { $0.clientID == client.id }) {
                                    let label = model.steamClients.count == 1 ? "Steam" : "\(client.name) · \(index + 1)"
                                    Text(model.t(en: "\(label) · Create shortcut", es: "\(label) · Crear acceso"))
                                        .tag(Route.create(client.id))
                                }
                            }
                        }
                    }
                    if route == .direct {
                        Text(model.t(en: "BlackWine runs the EXE directly in its own environment.",
                                     es: "BlackWine abre el EXE directamente en su propio entorno."))
                            .font(.callout).foregroundStyle(.secondary)
                    } else if case .steam = route {
                        Text(model.t(en: "Steam will launch this game using its shortcut and settings.",
                                     es: "Steam abrirá el juego con su acceso y configuración."))
                            .font(.callout).foregroundStyle(.secondary)
                    } else if case .create = route {
                        Text(model.t(en: "Quit Steam first. This creates a shortcut so Steam can launch the game.",
                                     es: "Salí de Steam primero. Se creará un acceso para que Steam abra el juego."))
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }

                HStack {
                    Button(model.t(en: "Cancel", es: "Cancelar")) {
                        model.lastInstalledApp = nil
                        dismiss()
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .secondary))
                    .keyboardShortcut(.cancelAction)

                    Spacer()

                    if let folder = selectedFolder, !selectedRelativePath.isEmpty {
                        Button(addTitle) {
                            add(folder: folder)
                        }
                        .buttonStyle(BWPressButtonStyle(variant: .primary))
                        .keyboardShortcut(.defaultAction)
                        .disabled(checkedURL != candidateURL || route == .choose)
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 480)
        .onChange(of: route) { _, next in
            if next != .direct && next != .choose { appKind = .game }
        }
        .disabled(registering)
        .interactiveDismissDisabled(registering)
        .alert(item: $model.alert) { alert in
            Alert(title: Text(alert.title), message: Text(alert.message))
        }
        .background {
            BWAmbientBackdrop()
        }
        .preferredColorScheme(.dark)
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: isScanning)
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: model.isInstalling)
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: model.lastInstalledApp?.id)
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: showAlternateExecutables)
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: isNameEmpty)
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: scanError)
        .task(id: candidateURL) {
            checkedURL = nil
            matches = []
            route = .choose
            guard let url = candidateURL else { return }
            let clients = model.steamClients
            let prefixes = model.prefixManager
            let found = await Task.detached(priority: .userInitiated) {
                clients.flatMap { client -> [SteamShortcut] in
                    guard let id = client.prefixID, let prefix = prefixes.prefix(id: id),
                          let source = SteamLibrary(client: client, prefix: prefix, storageRoot: prefixes.storageRoot)
                    else { return [] }
                    return source.shortcuts(matching: url).entries
                }
            }.value
            guard !Task.isCancelled, candidateURL == url else { return }
            matches = found
            if case .steam(let id) = model.section, clients.contains(where: { $0.id == id }) {
                let local = found.filter { $0.clientID == id }
                if local.isEmpty { route = .create(id) }
                if local.count == 1, let link = local.first { route = .steam(link) }
            } else if found.isEmpty {
                route = .direct
            } else if found.count == 1, let link = found.first {
                route = .steam(link)
            }
            checkedURL = url
        }
        .task {
            if !model.isInstalling { model.lastInstalledApp = nil }
            #if STEAM_LAB
            createShortcut = false
            #else
            createShortcut = model.settings.createMacShortcutsByDefault
            #endif
            if let initialURL {
                loadURL(initialURL)
            }
        }
    }

    private var addTitle: String {
        if registering { return model.t(en: "Linking…", es: "Vinculando…") }
        if case .create = route { return model.t(en: "Add & link to Steam", es: "Agregar y vincular a Steam") }
        return model.t(en: "Add to Library", es: "Agregar a Biblioteca")
    }

    private func add(folder: URL) {
        guard !registering, let file = candidateURL, file == checkedURL else { return }
        if model.revealExisting(file) { return }
        let name = resolvedFinalName(folder: folder)
        func finish(_ shortcut: SteamShortcut?) {
            model.addExistingGame(folder: folder, executableRelativePath: selectedRelativePath, name: name,
                                  kind: appKind, createMacShortcut: createShortcut,
                                  steamShortcut: shortcut)
        }
        guard case .create(let id) = route else {
            if route != .choose { finish(route.shortcut) }
            return
        }
        guard model.runtime != nil, let client = model.steamClients.first(where: { $0.id == id }),
              let prefixID = client.prefixID, let prefix = model.prefixManager.prefix(id: prefixID),
              let source = SteamLibrary(client: client, prefix: prefix, storageRoot: model.prefixManager.storageRoot)
        else {
            model.alert = UserAlert(title: "Steam", message: SteamShortcut.Issue.unavailable.localizedDescription)
            return
        }
        registering = true
        model.linkingSteam = true
        Task {
            defer { registering = false; model.linkingSteam = false }
            do {
                let link = try await Task.detached(priority: .userInitiated) {
                    try source.registerShortcut(name: name, executable: file)
                }.value
                guard candidateURL == file else { return }
                matches.append(link)
                route = .steam(link)
                finish(link)
            } catch {
                model.alert = UserAlert(title: model.t(en: "Could not link Steam", es: "No se pudo vincular Steam"),
                                        message: error.localizedDescription)
            }
        }
    }

    private func resolvedFinalName(folder: URL) -> String {
        let trimmed = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? folder.lastPathComponent : trimmed
    }

    private func handleFolderDropProviders(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier("public.file-url") }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
            let resolvedURL: URL?
            if let data = item as? Data {
                resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
            } else if let url = item as? URL {
                resolvedURL = url
            } else {
                resolvedURL = nil
            }
            guard let resolvedURL else { return }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: resolvedURL.path, isDirectory: &isDir) else { return }
            let isExe = resolvedURL.pathExtension.lowercased() == "exe"
            guard isDir.boolValue || isExe else {
                Task { @MainActor in
                    scanError = model.t(
                        en: "Drop a game folder or a Windows .exe file.",
                        es: "Soltá la carpeta del juego o un archivo .exe de Windows."
                    )
                }
                return
            }
            Task { @MainActor in
                userEditedName = false
                loadURL(resolvedURL)
            }
        }
        return true
    }

    private func pickFolderOrExecutable() {
        let panel = NSOpenPanel()
        panel.title = model.t(
            en: "Choose an installed game folder or .exe",
            es: "Elegí una carpeta o .exe de un juego o app instalada"
        )
        panel.prompt = model.t(en: "Select", es: "Elegir")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "exe")].compactMap { $0 }
        if panel.runModal() == .OK, let url = panel.url {
            userEditedName = false
            loadURL(url)
        }
    }

    private func loadURL(_ url: URL) {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        guard exists else {
            scanError = model.t(en: "The selected path could not be found.", es: "No se encontró la ruta seleccionada.")
            return
        }

        let folder = isDir.boolValue ? url : url.deletingLastPathComponent()
        let request = UUID()
        scanID = request
        selectedFolder = folder
        isScanning = true
        scanError = nil
        candidateRelativePaths = []
        selectedRelativePath = ""
        previewIcon = nil

        Task.detached(priority: .userInitiated) {
            let paths = AppInstaller.existingGamePaths(at: url)
            await MainActor.run {
                guard self.scanID == request else { return }
                self.isScanning = false
                self.candidateRelativePaths = paths
                guard let best = paths.first else {
                    self.scanError = self.model.t(
                        en: "No compatible Windows executable was found in this folder.",
                        es: "No se encontró ningún ejecutable de Windows compatible en esta carpeta."
                    )
                    return
                }
                self.selectCandidate(relativePath: best)
            }
        }
    }

    private func selectCandidate(relativePath: String) {
        guard let folder = selectedFolder else { return }
        selectedRelativePath = relativePath
        let exeURL = folder.appendingPathComponent(relativePath)
        switch model.section {
        case .steam, .games: appKind = .game
        case .productivity: appKind = .application
        default: appKind = AppInstaller.detectKind(executableURL: exeURL)
        }

        if !userEditedName {
            let stem = exeURL.deletingPathExtension().lastPathComponent.lowercased()
            let genericNames: Set<String> = ["game", "launcher", "start", "play", "client", "main", "app", "bin", "bootstrap"]
            if genericNames.contains(stem) {
                appName = folder.lastPathComponent
            } else {
                appName = WindowsEntryClassifier.suggestedName(for: exeURL)
            }
        }

        previewIcon = nil
        Task.detached(priority: .userInitiated) {
            let image: NSImage?
            if let extracted = try? PEIconExtractor.extract(from: exeURL) {
                image = NSImage(data: extracted.pngData)
            } else {
                image = nil
            }
            await MainActor.run {
                if self.selectedRelativePath == relativePath {
                    self.previewIcon = image
                }
            }
        }
    }

    @ViewBuilder
    private var iconPreview: some View {
        if let previewIcon {
            Image(nsImage: previewIcon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(reduceTransparency ? BWTheme.obsidianCard : BWTheme.crimson.opacity(0.18))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(BWTheme.ember.opacity(0.32), lineWidth: 0.75)
                    )
                Image(systemName: appKind == .game ? "gamecontroller.fill" : "folder.badge.plus")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(BWTheme.emberBright)
            }
            .frame(width: 54, height: 54)
        }
    }
}
