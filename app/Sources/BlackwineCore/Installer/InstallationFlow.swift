// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum InstallationStage: Sendable, Equatable {
    case preparing, components, installing, checking, adding

    public func message(name: String, language: ResolvedLanguage) -> String {
        switch self {
        case .preparing:
            L10n.t(en: "Preparing the Windows environment for \(name)…",
                   es: "Preparando el entorno de Windows para \(name)…", language: language)
        case .components:
            L10n.t(en: "Setting up Windows components for \(name)…",
                   es: "Configurando componentes de Windows para \(name)…", language: language)
        case .installing:
            L10n.t(
                en: "Installing \(name)… Continue or cancel in the installer window.",
                es: "Instalando \(name)… Seguí o cancelá en la ventana del instalador.",
                language: language
            )
        case .checking:
            L10n.t(
                en: "Checking \(name) for remaining setup steps and installed apps…",
                es: "Comprobando los pasos pendientes y la instalación de \(name)…",
                language: language
            )
        case .adding:
            L10n.t(en: "Adding \(name) to Library…", es: "Agregando \(name) a Biblioteca…", language: language)
        }
    }
}

extension AppInstaller {
    public struct InstalledEntry: Sendable {
        public let app: WindowsApp
        public let clientRunning: Bool
        public var autoStartedAppID: UUID? { clientRunning ? app.id : nil }
    }

    public static func install(
        prefix: WinePrefix, installer: URL, name: String, preferShortcutName: Bool,
        graphics: GraphicsSettings, language: ResolvedLanguage,
        launch: () throws -> LaunchSession,
        progress: (InstallationStage) async -> Void,
        prepareIcon: (inout WindowsApp) -> Void,
        register: (WindowsApp) throws -> Void
    ) async throws -> InstalledEntry {
        try await runInstallation(
            prefix: prefix, installer: installer, name: name, preferShortcutName: preferShortcutName,
            graphics: graphics, language: language,
            setup: {
                let session = try launch()
                return await session.waitForRootExit()
            },
            tick: { try await Task.sleep(for: .seconds(1)) },
            processes: { PrefixProcessInspector.processSnapshot(inPrefix: prefix.path.path) },
            progress: progress, prepareIcon: prepareIcon, register: register
        )
    }

    // Keep the filesystem scan, target selection and registration order identical in tests.
    static func runInstallation(
        prefix: WinePrefix, installer: URL, name: String, preferShortcutName: Bool,
        graphics: GraphicsSettings, language: ResolvedLanguage,
        setup: () async throws -> LaunchState,
        tick: () async throws -> Void,
        processes: () -> [WinePrefixProcess]?,
        progress: (InstallationStage) async -> Void,
        prepareIcon: (inout WindowsApp) -> Void,
        register: (WindowsApp) throws -> Void
    ) async throws -> InstalledEntry {
        let before = snapshot(of: prefix)
        let existingProcesses = processes() ?? []
        await progress(.installing)
        let exit = try await setup()
        try validateSetupExit(exit)
        await progress(.checking)
        let installation = try await detectCompletion(
            tick: tick,
            processes: { processes()?.filter { !existingProcesses.contains($0) } },
            scan: { detectInstalledCandidates(before: before, after: snapshot(of: prefix), prefix: prefix) }
        )
        let best = installation.candidate
        await progress(.adding)
        let exeURL = prefix.driveC.appendingPathComponent(best.relativePath)
        let appFolder = exeURL.deletingLastPathComponent()
        let trimmedInput = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName: String
        if preferShortcutName,
           let shortcutDisplay = best.desktopShortcutName ?? best.shortcutName,
           !shortcutDisplay.isEmpty {
            displayName = shortcutDisplay
        } else if trimmedInput.isEmpty {
            displayName = best.desktopShortcutName ?? best.shortcutName ?? exeURL.deletingPathExtension().lastPathComponent
        } else {
            displayName = trimmedInput
        }

        var newApp = WindowsApp(
            name: displayName,
            kind: AppInstaller.detectKind(executableURL: exeURL),
            folder: appFolder,
            executableRelativePath: exeURL.lastPathComponent,
            prefixID: prefix.id,
            arguments: best.shortcutArguments,
            workingDirectory: best.shortcutWorkingDirectory.map {
                prefix.driveC.appendingPathComponent($0, isDirectory: true)
            },
            graphics: graphics,
            notes: L10n.t(
                en: "Installed from \(installer.lastPathComponent)",
                es: "Instalada desde \(installer.lastPathComponent)",
                language: language
            )
        )
        prepareIcon(&newApp)
        try register(newApp)
        return InstalledEntry(app: newApp, clientRunning: installation.clientRunning)
    }
}

/// The sheet can outlive an installation. Only suppress Open Now for the matching entry.
public enum InstallationSheetState: Equatable, Sendable {
    case form
    case progress(String?)
    case ready(WindowsApp, canOpen: Bool)

    public init(installed: WindowsApp?, autoStartedID: UUID?, installing: Bool, message: String?) {
        if let installed {
            self = .ready(installed, canOpen: autoStartedID != installed.id)
        } else if installing {
            self = .progress(message)
        } else {
            self = .form
        }
    }
}
