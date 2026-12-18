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
    @State private var isScanning: Bool = false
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
                        Text(model.t(
                            en: "\(installed.name) is ready.",
                            es: "\(installed.name) quedó lista."
                        ))
                        .font(BWTypography.headline)
                    }
                    HStack {
                        Spacer()
                        Button(model.t(en: "Close", es: "Cerrar")) {
                            model.lastInstalledApp = nil
                            dismiss()
                        }
                        .buttonStyle(BWPressButtonStyle(variant: .secondary))
                        .keyboardShortcut(.cancelAction)
                        Button(installed.kind == .game
                            ? model.t(en: "Play Now", es: "Jugar ahora")
                            : model.t(en: "Open Now", es: "Abrir ahora")
                        ) {
                            model.lastInstalledApp = nil
                            dismiss()
                            model.launch(installed)
                        }
                        .buttonStyle(BWPressButtonStyle(variant: .primary))
                        .keyboardShortcut(.defaultAction)
                    }
                }
            } else if model.isInstalling {
                VStack(alignment: .leading, spacing: 12) {
                    ProgressView()
                        .controlSize(.regular)
                    Text(model.installProgressText ?? model.t(en: "Preparing…", es: "Preparando…"))
                        .font(BWTypography.body)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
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

                        Toggle(
                            model.t(en: "Add to Applications", es: "Agregar a Aplicaciones"),
                            isOn: $createShortcut
                        )
                        .font(BWTypography.body)
                        .tint(BWTheme.ember)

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

                HStack {
                    Button(model.t(en: "Cancel", es: "Cancelar")) {
                        model.lastInstalledApp = nil
                        dismiss()
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .secondary))
                    .keyboardShortcut(.cancelAction)

                    Spacer()

                    if let folder = selectedFolder, !selectedRelativePath.isEmpty {
                        if appKind == .game {
                            Button(model.t(en: "Add", es: "Agregar")) {
                                model.addExistingGame(
                                    folder: folder,
                                    executableRelativePath: selectedRelativePath,
                                    name: resolvedFinalName(folder: folder),
                                    kind: appKind,
                                    createMacShortcut: createShortcut,
                                    launchWhenReady: false
                                )
                            }
                            .buttonStyle(BWPressButtonStyle(variant: .secondary))

                            Button(model.t(en: "Add & Play", es: "Agregar y jugar")) {
                                model.addExistingGame(
                                    folder: folder,
                                    executableRelativePath: selectedRelativePath,
                                    name: resolvedFinalName(folder: folder),
                                    kind: appKind,
                                    createMacShortcut: createShortcut,
                                    launchWhenReady: true
                                )
                            }
                            .buttonStyle(BWPressButtonStyle(variant: .primary))
                            .keyboardShortcut(.defaultAction)
                        } else {
                            Button(model.t(en: "Add", es: "Agregar")) {
                                model.addExistingGame(
                                    folder: folder,
                                    executableRelativePath: selectedRelativePath,
                                    name: resolvedFinalName(folder: folder),
                                    kind: appKind,
                                    createMacShortcut: createShortcut,
                                    launchWhenReady: false
                                )
                            }
                            .buttonStyle(BWPressButtonStyle(variant: .primary))
                            .keyboardShortcut(.defaultAction)
                        }
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 480)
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
        .task {
            model.lastInstalledApp = nil
            createShortcut = model.settings.createMacShortcutsByDefault
            if let initialURL {
                loadURL(initialURL)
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

        let folder: URL
        let preselectedFileName: String?
        if isDir.boolValue {
            folder = url
            preselectedFileName = nil
        } else {
            folder = url.deletingLastPathComponent()
            preselectedFileName = url.lastPathComponent
        }

        selectedFolder = folder
        isScanning = true
        scanError = nil
        candidateRelativePaths = []
        selectedRelativePath = ""
        previewIcon = nil

        Task.detached(priority: .userInitiated) {
            let found = AppInstaller.scanFolder(folder)
            await MainActor.run {
                self.isScanning = false
                let paths = found.map(\.relativePath)
                self.candidateRelativePaths = paths

                if let preselectedFileName {
                    if let match = paths.first(where: {
                        $0.caseInsensitiveCompare(preselectedFileName) == .orderedSame
                            || URL(fileURLWithPath: $0).lastPathComponent.caseInsensitiveCompare(preselectedFileName) == .orderedSame
                    }) {
                        self.selectCandidate(relativePath: match)
                        return
                    }
                    let directExe = folder.appendingPathComponent(preselectedFileName)
                    if let pe = try? PEInspector.inspect(directExe), !pe.isDLL, pe.machine.isSupportedByBlackwine {
                        self.candidateRelativePaths = [preselectedFileName] + paths
                        self.selectCandidate(relativePath: preselectedFileName)
                        return
                    }
                }

                guard let best = found.first(where: { $0.score >= 0 }) ?? found.first else {
                    self.scanError = self.model.t(
                        en: "No compatible Windows executable was found in this folder.",
                        es: "No se encontró ningún ejecutable de Windows compatible en esta carpeta."
                    )
                    return
                }
                self.selectCandidate(relativePath: best.relativePath)
            }
        }
    }

    private func selectCandidate(relativePath: String) {
        guard let folder = selectedFolder else { return }
        selectedRelativePath = relativePath
        let exeURL = folder.appendingPathComponent(relativePath)
        appKind = AppInstaller.detectKind(executableURL: exeURL)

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
