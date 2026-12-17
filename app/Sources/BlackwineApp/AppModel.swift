// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import BlackwineCore
import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum SidebarSection: Hashable, Identifiable {
    case allApps
    case productivity
    case games
    case settings

    var id: Self { self }

    var title: String {
        switch self {
        case .allApps: return "Todas"
        case .productivity: return "Apps"
        case .games: return "Juegos"
        case .settings: return "Ajustes"
        }
    }

    var pageTitle: String {
        switch self {
        case .allApps: return "Mis aplicaciones"
        case .productivity: return "Apps"
        case .games: return "Juegos"
        case .settings: return "Ajustes"
        }
    }

    var systemImage: String {
        switch self {
        case .allApps: return "square.grid.2x2"
        case .productivity: return "macwindow"
        case .games: return "gamecontroller"
        case .settings: return "gearshape"
        }
    }
}

struct PendingEntrySheet: Identifiable, Equatable {
    let id = UUID()
    let analysis: WindowsEntryAnalysis
}

struct UserAlert: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let message: String
}

@MainActor
final class AppModel: ObservableObject {
    @Published var section: SidebarSection = .allApps
    @Published var apps: [WindowsApp] = []
    @Published var selectedAppID: UUID?
    @Published var searchQuery: String = ""

    @Published var runtime: WineRuntime?
    @Published var entitlementProbe: EntitlementProbeResult?
    @Published var settings: AppSettings

    @Published var pendingEntry: PendingEntrySheet?
    @Published var installProgressText: String?
    @Published var isInstalling: Bool = false
    @Published var lastInstalledApp: WindowsApp?

    @Published var launchStates: [UUID: LaunchState] = [:]
    @Published var logsByApp: [UUID: [LogLine]] = [:]
    @Published var aotState: FEXAOTState = .idle
    @Published var fexCacheStats = FEXCacheStats()
    @Published var alert: UserAlert?
    @Published var toastMessage: String?

    let library: AppLibrary
    let prefixManager: PrefixManager
    let tracker: ProcessTracker
    private let settingsStore: JSONFileStore<AppSettings>
    private var aotService: FEXAOTService!

    init() {
        let support = AppSettings.supportDirectory
        self.settingsStore = JSONFileStore(fileURL: support.appendingPathComponent("settings.json"))
        let loadedSettings = settingsStore.load(default: AppSettings())
        self.settings = loadedSettings
        self.library = AppLibrary(fileURL: support.appendingPathComponent("library.json"))
        self.prefixManager = PrefixManager(storageRoot: support)
        self.tracker = ProcessTracker(logsDirectory: support.appendingPathComponent("Logs", isDirectory: true))
        self.apps = library.apps

        self.aotService = FEXAOTService(cacheDirectory: FEXAOTService.defaultCacheDirectory) { [weak self] newState in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.aotState = newState
                self.fexCacheStats = self.aotService.cacheStats()
            }
        }

        refreshRuntime()
        refreshCacheStats()
    }

    var isSystemReady: Bool {
        runtime?.isNativeArm64 == true && entitlementProbe?.isOK == true
    }

    var backend: WineBackend {
        WineBackend(
            customRuntimeRoot: settings.customRuntimePath,
            fexCacheDirectory: FEXAOTService.defaultCacheDirectory,
            enableFEXAOT: settings.enableFEXAOT
        )
    }

    var filteredApps: [WindowsApp] {
        let base: [WindowsApp]
        switch section {
        case .allApps: base = apps
        case .productivity: base = apps.filter { $0.kind == .application }
        case .games: base = apps.filter { $0.kind == .game }
        case .settings: base = []
        }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter { $0.name.lowercased().contains(q) }
    }

    var selectedApp: WindowsApp? {
        guard let selectedAppID else { return nil }
        return apps.first { $0.id == selectedAppID }
    }

    func saveSettings() {
        do {
            try settingsStore.save(settings)
            refreshRuntime()
        } catch {
            alert = UserAlert(title: "No se pudieron guardar los ajustes", message: error.localizedDescription)
        }
    }

    func refreshRuntime() {
        let backendCopy = self.backend
        Task.detached(priority: .userInitiated) { [weak self] in
            let detected = backendCopy.discoverRuntime(probeVersion: false)
            let probe = detected.map { WineBackend.probeLoaderEntitlements($0.wineBinary) }
            var finalRuntime = detected
            if case .ok(let version) = probe {
                finalRuntime?.version = version
            }
            await MainActor.run { [weak self] in
                self?.runtime = finalRuntime
                self?.entitlementProbe = probe
            }
        }
    }

    func refreshCacheStats() {
        fexCacheStats = aotService.cacheStats()
    }

    // MARK: - Finder Double-Click & Drag-and-Drop

    func handleIncomingURLs(_ urls: [URL]) {
        for url in urls {
            if HostIntegration.isExternalWindowsURL(url) {
                handleProtocolURL(url)
                return
            }
            let ext = url.pathExtension.lowercased()
            guard ext == "exe" || ext == "msi" else { continue }
            let analysis = WindowsEntryClassifier.classify(url)
            if analysis.kind != .unsupported {
                pendingEntry = PendingEntrySheet(analysis: analysis)
                NSApplication.shared.activate(ignoringOtherApps: true)
                return
            }
        }
    }

    func handleProtocolURL(_ url: URL) {
        guard let runtime, let scheme = url.scheme else { return }
        let preferredPrefixIDs = apps.compactMap(\.prefixID)
        guard let prefix = WineBackend.prefixHandlingProtocolScheme(
            scheme,
            in: prefixManager.allPrefixes,
            preferredPrefixIDs: preferredPrefixIDs
        ) else {
            showToast("Ninguna aplicación instalada maneja enlaces \(scheme)://")
            return
        }
        do {
            let cmd = try backend.openProtocolURLCommand(url, prefix: prefix, runtime: runtime, logLevel: settings.logLevel)
            _ = try tracker.launch(id: UUID(), name: "url-\(scheme)", command: cmd)
            showToast("Abriendo enlace \(scheme):// en \(prefix.name)")
        } catch {
            alert = UserAlert(title: "No se pudo abrir el enlace \(scheme)://", message: error.localizedDescription)
        }
    }

    func openFilePicker() {
        let panel = NSOpenPanel()
        panel.title = "Elegí un programa o instalador de Windows"
        panel.prompt = "Abrir"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.init(filenameExtension: "exe")!, .init(filenameExtension: "msi")!]
        if panel.runModal() == .OK, let url = panel.url {
            handleIncomingURLs([url])
        }
    }

    // MARK: - Install & Portable Workflows

    func installWindowsEntry(
        url: URL,
        name: String,
        asInstaller: Bool,
        createMacShortcut: Bool,
        preferShortcutName: Bool = true
    ) {
        guard let runtime else {
            alert = UserAlert(
                title: "blackwine todavía no está listo",
                message: "Falta el motor de ejecución en esta Mac. Abrí Ajustes para revisar el estado."
            )
            return
        }
        guard !isInstalling else { return }

        isInstalling = true
        lastInstalledApp = nil
        installProgressText = asInstaller ? "Preparando la instalación de \(name)…" : "Preparando \(name)…"

        let backend = self.backend
        let prefixManager = self.prefixManager
        let tracker = self.tracker
        let aotService: FEXAOTService = self.aotService
        let enableAOT = settings.enableFEXAOT
        let defaultProfile = settings.defaultProfile

        Task.detached(priority: .userInitiated) { [weak self] in
            await aotService.cancelIfRunning()
            do {
                if asInstaller {
                    let prefix = try prefixManager.createPrefix(name: name, runtimeID: runtime.id)
                    try await backend.ensurePrefixReady(prefix, runtime: runtime, stopServicesAfterInit: true) { cmd, stepName in
                        let session = try tracker.launch(id: prefix.id, name: stepName, command: cmd)
                        return await session.waitForExit()
                    }
                    PrefixManager.ensureFontSmoothingDefaults(in: prefix)

                    let before = AppInstaller.snapshot(of: prefix)
                    await MainActor.run { [weak self] in
                        self?.installProgressText = "Instalando \(name)… Seguí los pasos en la ventana del instalador."
                    }

                    let setupCmd = try AppInstaller.setupCommand(
                        installer: url,
                        prefix: prefix,
                        runtime: runtime,
                        backend: backend,
                        appName: name
                    )
                    let setupSession = try tracker.launch(id: UUID(), name: "setup-\(name)", command: setupCmd)
                    _ = await setupSession.waitForExit()

                    await MainActor.run { [weak self] in
                        self?.installProgressText = "Finalizando y creando el acceso en Aplicaciones…"
                    }

                    let after = AppInstaller.snapshot(of: prefix)
                    let candidates = AppInstaller.detectInstalledCandidates(before: before, after: after, prefix: prefix)
                    guard let best = candidates.first(where: { $0.score >= 0 }) ?? candidates.first else {
                        throw BlackwineError.installFailed("El instalador cerró sin agregar ninguna aplicación nueva.")
                    }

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
                        graphics: GraphicsSettings(profile: defaultProfile),
                        notes: "Instalada desde \(url.lastPathComponent)"
                    )

                    if createMacShortcut {
                        if let shortcut = try? MacAppShortcutGenerator.generate(for: newApp) {
                            newApp.shortcutAppPath = shortcut.appBundleURL
                            newApp.iconPNGPath = shortcut.iconPNGURL
                        }
                    } else if let extracted = try? PEIconExtractor.extract(from: exeURL) {
                        let pngURL = AppSettings.cachesDirectory.appendingPathComponent("icons/\(newApp.id.uuidString).png")
                        try? FileManager.default.createDirectory(at: pngURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try? extracted.pngData.write(to: pngURL, options: .atomic)
                        newApp.iconPNGPath = pngURL
                    }

                    try self?.library.add(newApp)
                    let addedApp = newApp
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        self.apps = self.library.apps
                        self.selectedAppID = addedApp.id
                        self.lastInstalledApp = addedApp
                        self.isInstalling = false
                        self.installProgressText = nil
                        self.showToast("\(addedApp.name) quedó lista")
                    }

                    if enableAOT {
                        await aotService.scheduleCompilation(
                            prefix: prefix,
                            runtime: runtime,
                            targetExecutable: exeURL,
                            debounceSeconds: 2.0,
                            isAnyAppRunning: { tracker.hasActiveSessions }
                        )
                    }
                } else {
                    let prefix = try prefixManager.sharedPortablePrefix(runtimeID: runtime.id)
                    try await backend.ensurePrefixReady(prefix, runtime: runtime) { cmd, stepName in
                        let session = try tracker.launch(id: prefix.id, name: stepName, command: cmd)
                        return await session.waitForExit()
                    }

                    var portableApp = WindowsApp(
                        name: name,
                        kind: AppInstaller.detectKind(executableURL: url),
                        folder: url.deletingLastPathComponent(),
                        executableRelativePath: url.lastPathComponent,
                        prefixID: prefix.id,
                        graphics: GraphicsSettings(profile: defaultProfile),
                        notes: "Aplicación portable"
                    )

                    if createMacShortcut {
                        if let shortcut = try? MacAppShortcutGenerator.generate(for: portableApp) {
                            portableApp.shortcutAppPath = shortcut.appBundleURL
                            portableApp.iconPNGPath = shortcut.iconPNGURL
                        }
                    } else if let extracted = try? PEIconExtractor.extract(from: url) {
                        let pngURL = AppSettings.cachesDirectory.appendingPathComponent("icons/\(portableApp.id.uuidString).png")
                        try? FileManager.default.createDirectory(at: pngURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try? extracted.pngData.write(to: pngURL, options: .atomic)
                        portableApp.iconPNGPath = pngURL
                    }

                    try self?.library.add(portableApp)
                    let addedApp = portableApp
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        self.apps = self.library.apps
                        self.selectedAppID = addedApp.id
                        self.lastInstalledApp = addedApp
                        self.isInstalling = false
                        self.installProgressText = nil
                        self.pendingEntry = nil
                        self.launch(addedApp)
                    }
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.isInstalling = false
                    self?.installProgressText = nil
                    self?.alert = UserAlert(title: "No se pudo completar", message: error.localizedDescription)
                }
            }
        }
    }

    func runPortableOnce(url: URL) {
        guard let runtime else {
            alert = UserAlert(title: "blackwine no está listo", message: "Revisá el estado en Ajustes.")
            return
        }
        pendingEntry = nil
        let backend = self.backend
        let prefixManager = self.prefixManager
        let tracker = self.tracker
        let aotService: FEXAOTService = self.aotService
        let enableAOT = settings.enableFEXAOT
        let appsSnapshot = self.apps

        Task.detached(priority: .userInitiated) { [weak self] in
            await aotService.cancelIfRunning()
            do {
                let prefix = try prefixManager.sharedPortablePrefix(runtimeID: runtime.id)
                try await backend.ensurePrefixReady(prefix, runtime: runtime) { cmd, stepName in
                    let session = try tracker.launch(id: prefix.id, name: stepName, command: cmd)
                    return await session.waitForExit()
                }
                let temp = WindowsApp(
                    name: WindowsEntryClassifier.suggestedName(for: url),
                    folder: url.deletingLastPathComponent(),
                    executableRelativePath: url.lastPathComponent,
                    prefixID: prefix.id
                )
                if Self.activeAppIDs(in: prefix.id, excluding: temp.id, apps: appsSnapshot, tracker: tracker).isEmpty {
                    PrefixManager.clearStaleCrashMarkers(in: prefix)
                }
                PrefixManager.ensureFontSmoothingDefaults(in: prefix)
                let cmd = try backend.launchCommand(for: temp, prefix: prefix, runtime: runtime)
                let session = try tracker.launch(id: temp.id, name: temp.name, command: cmd)
                _ = await session.waitForExit()
                if enableAOT {
                    await aotService.scheduleCompilation(
                        prefix: prefix,
                        runtime: runtime,
                        targetExecutable: url,
                        debounceSeconds: 3.0,
                        isAnyAppRunning: { tracker.hasActiveSessions }
                    )
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.alert = UserAlert(title: "No se pudo abrir \(url.lastPathComponent)", message: error.localizedDescription)
                }
            }
        }
    }

    // MARK: - Launch, Stop, Shortcuts, Removal

    func launch(_ app: WindowsApp, extraFiles: [URL] = []) {
        guard let runtime else {
            alert = UserAlert(title: "blackwine no está listo", message: "Revisá el estado en Ajustes.")
            return
        }
        let prefix: WinePrefix
        if let pid = app.prefixID, let found = prefixManager.prefix(id: pid) {
            prefix = found
        } else if let shared = try? prefixManager.sharedPortablePrefix(runtimeID: runtime.id) {
            prefix = shared
        } else {
            alert = UserAlert(title: "No se pudo abrir \(app.name)", message: "Faltan archivos de la instalación.")
            return
        }

        if extraFiles.isEmpty && (tracker.session(for: app.id)?.state.isRunning == true || launchStates[app.id]?.isRunning == true) {
            activateRunningApp(app, prefix: prefix)
            return
        }

        var updated = app
        updated.lastOpened = Date()
        try? library.update(updated)
        apps = library.apps

        logsByApp[app.id] = []
        launchStates[app.id] = .running(pid: 0)

        let backend = self.backend
        let tracker = self.tracker
        let aotService: FEXAOTService = self.aotService
        let enableAOT = settings.enableFEXAOT
        let logLevel = settings.logLevel
        let appsSnapshot = self.apps

        Task.detached(priority: .userInitiated) { [weak self] in
            await aotService.cancelIfRunning()
            do {
                try await backend.ensurePrefixReady(prefix, runtime: runtime) { cmd, stepName in
                    let session = try tracker.launch(id: prefix.id, name: stepName, command: cmd)
                    return await session.waitForExit()
                }
                if Self.activeAppIDs(in: prefix.id, excluding: app.id, apps: appsSnapshot, tracker: tracker).isEmpty {
                    PrefixManager.clearStaleCrashMarkers(in: prefix)
                }
                PrefixManager.ensureFontSmoothingDefaults(in: prefix)
                let cmd = try backend.launchCommand(for: app, extraFileArguments: extraFiles, prefix: prefix, runtime: runtime, logLevel: logLevel)
                _ = try tracker.launch(
                    id: app.id,
                    name: app.name,
                    command: cmd,
                    onLine: { [weak self] line in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            var list = self.logsByApp[app.id, default: []]
                            list.append(line)
                            if list.count > 400 { list.removeFirst(list.count - 400) }
                            self.logsByApp[app.id] = list
                        }
                    },
                    onStateChange: { [weak self] newState in
                        Task { @MainActor [weak self] in
                            self?.launchStates[app.id] = newState
                        }
                        if !newState.isRunning {
                            Task.detached(priority: .utility) {
                                let prefixPath = prefix.path.path
                                let otherActive = Self.activeAppIDs(in: prefix.id, excluding: app.id, apps: appsSnapshot, tracker: tracker)
                                if otherActive.isEmpty &&
                                    !PrefixProcessInspector.hasInteractiveProcess(inPrefix: prefixPath) &&
                                    !PrefixProcessInspector.processes(inPrefix: prefixPath).isEmpty {
                                    let killSession = LaunchSession(command: backend.stopPrefixCommand(prefix: prefix, runtime: runtime))
                                    try? killSession.start()
                                    killSession.waitUntilExit(timeout: 2.0)
                                    if !PrefixProcessInspector.processes(inPrefix: prefixPath).isEmpty {
                                        let forceKill = LaunchSession(command: backend.forceStopPrefixCommand(prefix: prefix, runtime: runtime))
                                        try? forceKill.start()
                                        forceKill.waitUntilExit(timeout: 1.5)
                                        PrefixProcessInspector.terminateRemainingProcesses(inPrefix: prefixPath, grace: 1.0)
                                    }
                                    PrefixManager.clearStaleCrashMarkers(in: prefix)
                                }
                                if enableAOT {
                                    await aotService.scheduleCompilation(
                                        prefix: prefix,
                                        runtime: runtime,
                                        targetExecutable: app.executableURL,
                                        debounceSeconds: 3.0,
                                        isAnyAppRunning: { tracker.hasActiveSessions }
                                    )
                                }
                            }
                        }
                    }
                )
            } catch {
                await MainActor.run { [weak self] in
                    self?.launchStates[app.id] = .failed(error.localizedDescription)
                    self?.alert = UserAlert(title: "No se pudo abrir \(app.name)", message: error.localizedDescription)
                }
            }
        }
    }

    func stop(_ app: WindowsApp) {
        guard let runtime,
              let pid = app.prefixID,
              let prefix = prefixManager.prefix(id: pid) else {
            _ = tracker.stop(id: app.id)
            return
        }
        let siblings = Self.activeAppIDs(in: prefix.id, excluding: app.id, apps: apps, tracker: tracker)
        if !siblings.isEmpty {
            _ = tracker.stop(id: app.id)
            return
        }
        let backend = self.backend
        let tracker = self.tracker
        Task.detached(priority: .userInitiated) {
            Self.stopPrefixGracefully(prefix: prefix, runtime: runtime, backend: backend, tracker: tracker, appIDs: [app.id])
        }
    }

    func prepareForTermination() async {
        guard tracker.hasActiveSessions, let runtime else { return }
        let backend = self.backend
        let tracker = self.tracker
        let activeIDs = tracker.activeSessionIDs
        let appsByID = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        var prefixesToStop: [UUID: (prefix: WinePrefix, appIDs: [UUID])] = [:]

        for id in activeIDs {
            if let app = appsByID[id], let pid = app.prefixID, let prefix = prefixManager.prefix(id: pid) {
                var entry = prefixesToStop[pid] ?? (prefix: prefix, appIDs: [])
                entry.appIDs.append(id)
                prefixesToStop[pid] = entry
            } else {
                _ = tracker.stop(id: id)
            }
        }

        let targets = Array(prefixesToStop.values)
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let group = DispatchGroup()
                for target in targets {
                    group.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        Self.stopPrefixGracefully(
                            prefix: target.prefix,
                            runtime: runtime,
                            backend: backend,
                            tracker: tracker,
                            appIDs: target.appIDs,
                            graceTimeout: 3.5
                        )
                        group.leave()
                    }
                }
                _ = group.wait(timeout: .now() + 5.0)
                cont.resume()
            }
        }
    }

    nonisolated private static func activeAppIDs(
        in prefixID: UUID,
        excluding excludedID: UUID? = nil,
        apps: [WindowsApp],
        tracker: ProcessTracker
    ) -> [UUID] {
        let active = tracker.activeSessionIDs
        return apps.compactMap { candidate in
            guard candidate.id != excludedID,
                  candidate.prefixID == prefixID,
                  active.contains(candidate.id) else {
                return nil
            }
            return candidate.id
        }
    }

    private func activateRunningApp(_ app: WindowsApp, prefix: WinePrefix) {
        let prefixPath = prefix.path.path
        let procs = PrefixProcessInspector.processes(inPrefix: prefixPath)
        let preferred = procs.filter { !PrefixProcessInspector.isBackgroundService($0) } + procs.filter { PrefixProcessInspector.isBackgroundService($0) }
        for proc in preferred {
            if let running = NSRunningApplication(processIdentifier: proc.pid), !running.isTerminated {
                NSApplication.shared.yieldActivation(to: running)
                running.activate(from: .current, options: [])
                break
            }
        }
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name("WineHostAppDidActivateNotification"),
            object: nil,
            userInfo: [
                "ActivatingAppPID": NSNumber(value: ProcessInfo.processInfo.processIdentifier),
                "ActivatingAppPrefix": prefixPath,
                "ActivatingAppConfigDir": prefixPath,
            ],
            deliverImmediately: true
        )
        showToast("\(app.name) ya está abierta")
    }

    nonisolated private static func stopPrefixGracefully(
        prefix: WinePrefix,
        runtime: WineRuntime,
        backend: WineBackend,
        tracker: ProcessTracker,
        appIDs: [UUID],
        graceTimeout: TimeInterval = 5.0
    ) {
        let prefixPath = prefix.path.path
        if !PrefixProcessInspector.processes(inPrefix: prefixPath).isEmpty {
            let endSession = LaunchSession(command: backend.endSessionCommand(prefix: prefix, runtime: runtime))
            try? endSession.start()
            endSession.waitUntilExit(timeout: min(graceTimeout, 3.5))
        }

        var stillRunning = false
        for id in appIDs where tracker.session(for: id)?.state.isRunning == true {
            stillRunning = true
            _ = tracker.stop(id: id)
        }

        let remainingAfterGrace = PrefixProcessInspector.processes(inPrefix: prefixPath)
        if stillRunning || !remainingAfterGrace.isEmpty || appIDs.allSatisfy({ tracker.session(for: $0) == nil }) {
            let killSession = LaunchSession(command: backend.stopPrefixCommand(prefix: prefix, runtime: runtime))
            try? killSession.start()
            killSession.waitUntilExit(timeout: 2.0)
        }

        if !PrefixProcessInspector.processes(inPrefix: prefixPath).isEmpty {
            let forceKill = LaunchSession(command: backend.forceStopPrefixCommand(prefix: prefix, runtime: runtime))
            try? forceKill.start()
            forceKill.waitUntilExit(timeout: 1.5)
            PrefixProcessInspector.terminateRemainingProcesses(inPrefix: prefixPath, grace: 1.0)
        }

        PrefixManager.clearStaleCrashMarkers(in: prefix)
    }

    func updateApp(_ app: WindowsApp) {
        do {
            try library.update(app)
            apps = library.apps
        } catch {
            alert = UserAlert(title: "No se pudo guardar", message: error.localizedDescription)
        }
    }

    func regenerateShortcut(for app: WindowsApp) {
        do {
            let generated = try MacAppShortcutGenerator.generate(for: app)
            var updated = app
            updated.shortcutAppPath = generated.appBundleURL
            if let png = generated.iconPNGURL { updated.iconPNGPath = png }
            try library.update(updated)
            apps = library.apps
            showToast("Acceso agregado a tus Aplicaciones")
        } catch {
            alert = UserAlert(title: "No se pudo crear el acceso", message: error.localizedDescription)
        }
    }

    func uninstall(_ app: WindowsApp) {
        stop(app)
        if let shortcut = app.shortcutAppPath {
            MacAppShortcutGenerator.remove(at: shortcut)
        }
        if let pid = app.prefixID,
           let prefix = prefixManager.prefix(id: pid),
           prefix.name != "Portable",
           !apps.contains(where: { $0.id != app.id && $0.prefixID == pid }) {
            try? prefixManager.trashPrefix(id: pid)
        }
        try? library.remove(id: app.id)
        apps = library.apps
        if selectedAppID == app.id { selectedAppID = nil }
        showToast("\(app.name) movida a la Papelera")
    }

    func triggerAOTNow() {
        guard let runtime else { return }
        guard let prefix = prefixManager.allPrefixes.first(where: { $0.isInitialized() }) else {
            showToast("Abrí una app primero para optimizarla")
            return
        }
        let service = aotService!
        Task {
            await service.runNow(prefix: prefix, runtime: runtime)
        }
    }

    func setAsDefaultWindowsHandler() {
        let appURL = Bundle.main.bundleURL
        guard appURL.pathExtension.lowercased() == "app" else {
            showToast("Abrí blackwine.app para configurar la asociación")
            return
        }
        Task {
            do {
                if let exeType = UTType(filenameExtension: "exe") {
                    try await NSWorkspace.shared.setDefaultApplication(at: appURL, toOpen: exeType)
                }
                if let msiType = UTType(filenameExtension: "msi") {
                    try await NSWorkspace.shared.setDefaultApplication(at: appURL, toOpen: msiType)
                }
                showToast("blackwine quedó como predeterminada para .exe y .msi")
            } catch {
                alert = UserAlert(title: "No se pudo cambiar la asociación", message: error.localizedDescription)
            }
        }
    }

    func showToast(_ message: String) {
        toastMessage = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.2))
            if self.toastMessage == message {
                self.toastMessage = nil
            }
        }
    }
}
