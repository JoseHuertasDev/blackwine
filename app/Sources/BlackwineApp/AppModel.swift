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
        title(language: L10n.current)
    }

    func title(language: ResolvedLanguage) -> String {
        switch self {
        case .allApps: return L10n.t(en: "Library", es: "Biblioteca", language: language)
        case .productivity: return L10n.t(en: "Apps", es: "Apps", language: language)
        case .games: return L10n.t(en: "Games", es: "Juegos", language: language)
        case .settings: return L10n.t(en: "Settings", es: "Ajustes", language: language)
        }
    }

    var pageTitle: String {
        pageTitle(language: L10n.current)
    }

    func pageTitle(language: ResolvedLanguage) -> String {
        switch self {
        case .allApps: return L10n.t(en: "Library", es: "Biblioteca", language: language)
        case .productivity: return L10n.t(en: "Apps", es: "Apps", language: language)
        case .games: return L10n.t(en: "Games", es: "Juegos", language: language)
        case .settings: return L10n.t(en: "Settings", es: "Ajustes", language: language)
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

struct PendingExistingEntry: Identifiable, Equatable {
    let id = UUID()
    let url: URL?
}

struct UserAlert: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let message: String
}

private final class SessionMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private let startedAt = Date()
    private var logs: [String] = []
    private var peakRamBytes: UInt64 = 0
    private var worstThermal: ProcessInfo.ThermalState
    private var anyLowPower: Bool
    private var everOnBattery: Bool
    private var exited = false
    private var samplerTask: Task<Void, Never>?

    init() {
        let info = ProcessInfo.processInfo
        self.worstThermal = info.thermalState
        self.anyLowPower = info.isLowPowerModeEnabled
        self.everOnBattery = MacConditions.isRunningOnBattery()
    }

    func attachSampler(_ task: Task<Void, Never>) {
        let shouldCancel = lock.withLock { () -> Bool in
            if exited { return true }
            samplerTask = task
            return false
        }
        if shouldCancel {
            task.cancel()
        }
    }

    func cancelSampler() {
        let task = lock.withLock { () -> Task<Void, Never>? in
            let current = samplerTask
            samplerTask = nil
            return current
        }
        task?.cancel()
    }

    func appendLog(_ text: String) {
        lock.withLock {
            logs.append(text)
            if logs.count > 400 {
                logs.removeFirst(logs.count - 400)
            }
        }
    }

    func recordSample(ramBytes: UInt64, thermal: ProcessInfo.ThermalState, lowPower: Bool, onBattery: Bool) {
        lock.withLock {
            if ramBytes > peakRamBytes {
                peakRamBytes = ramBytes
            }
            if Self.thermalRank(thermal) > Self.thermalRank(worstThermal) {
                worstThermal = thermal
            }
            if lowPower {
                anyLowPower = true
            }
            if onBattery {
                everOnBattery = true
            }
        }
    }

    func markExitedOnce() -> Bool {
        lock.withLock {
            if exited { return false }
            exited = true
            return true
        }
    }

    func snapshot() -> (
        logText: String,
        peakRamBytes: UInt64,
        worstThermal: ProcessInfo.ThermalState,
        anyLowPower: Bool,
        everOnBattery: Bool,
        durationSec: Double
    ) {
        lock.withLock {
            (
                logText: logs.joined(separator: "\n"),
                peakRamBytes: peakRamBytes,
                worstThermal: worstThermal,
                anyLowPower: anyLowPower,
                everOnBattery: everOnBattery,
                durationSec: max(0, Date().timeIntervalSince(startedAt))
            )
        }
    }

    private static func thermalRank(_ state: ProcessInfo.ThermalState) -> Int {
        switch state {
        case .nominal: return 0
        case .fair: return 1
        case .serious: return 2
        case .critical: return 3
        @unknown default: return 0
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var section: SidebarSection = .allApps
    @Published var apps: [WindowsApp] = []
    @Published var storeApps: [WindowsApp] = []
    @Published var selectedAppID: UUID?
    @Published var searchQuery: String = ""

    @Published var runtime: WineRuntime?
    @Published var entitlementProbe: EntitlementProbeResult?
    @Published var hasCompletedInitialRuntimeCheck: Bool = false
    @Published var settings: AppSettings
    @Published var resolvedLanguage: ResolvedLanguage
    @Published var systemReport: SystemCheckReport
    @Published var macConditions: [MacConditions.ConditionNotice]

    @Published var pendingEntry: PendingEntrySheet?
    @Published var pendingExistingEntry: PendingExistingEntry?
    @Published var installProgressText: String?
    @Published var isInstalling: Bool = false
    @Published var lastInstalledApp: WindowsApp?

    @Published var showOnboarding: Bool
    @Published var showGraphicsGuide: Bool = false
    @Published var showOpenSourceNotices: Bool = false
    @Published var showTermsSheet: Bool = false
    @Published var supportNudgeAppName: String? = nil

    @Published var launchStates: [UUID: LaunchState] = [:]
    @Published var logsByApp: [UUID: [LogLine]] = [:]
    @Published var lastCrashByApp: [UUID: CrashAnalysis] = [:]
    @Published var aotState: FEXAOTState = .idle
    @Published var fexCacheStats = FEXCacheStats()
    @Published var alert: UserAlert?
    @Published var toastMessage: String?

    @Published var isDownloadingRuntime: Bool = false
    @Published var runtimeDownloadProgress: Double? = nil
    @Published var runtimeDownloadStatus: String? = nil
    @Published var runtimeDownloadError: String? = nil

    @Published var isCheckingUpdates: Bool = false
    @Published var availableAppUpdate: AppUpdateRelease? = nil
    @Published var appUpdateStatusMessage: String? = nil

    let library: AppLibrary
    let prefixManager: PrefixManager
    let tracker: ProcessTracker
    let telemetryClient: TelemetryClient
    private let settingsStore: JSONFileStore<AppSettings>
    private var aotService: FEXAOTService!

    init() {
        let support = AppSettings.supportDirectory
        let store = JSONFileStore<AppSettings>(fileURL: support.appendingPathComponent("settings.json"))
        let loadedSettings = store.load(default: AppSettings())
        L10n.setPreference(loadedSettings.language)

        let initialLanguage = L10n.current
        self.settingsStore = store
        self.settings = loadedSettings
        self.resolvedLanguage = initialLanguage
        self.systemReport = SystemRequirements.current(language: initialLanguage)
        self.macConditions = MacConditions.current(language: initialLanguage)
        self.library = AppLibrary(fileURL: support.appendingPathComponent("library.json"))
        self.prefixManager = PrefixManager(storageRoot: support)
        self.tracker = ProcessTracker(logsDirectory: support.appendingPathComponent("Logs", isDirectory: true))
        self.telemetryClient = TelemetryClient()
        self.apps = library.apps

        let quickBackend = WineBackend(
            customRuntimeRoot: loadedSettings.customRuntimePath,
            fexCacheDirectory: FEXAOTService.defaultCacheDirectory,
            enableFEXAOT: loadedSettings.enableFEXAOT
        )
        let detectedRuntimeOnDisk = quickBackend.discoverRuntime(probeVersion: false)
        self.showOnboarding = loadedSettings.acceptedTermsVersion < TermsOfUse.currentVersion
            || (!loadedSettings.completedOnboarding && detectedRuntimeOnDisk == nil)

        self.aotService = FEXAOTService(cacheDirectory: FEXAOTService.defaultCacheDirectory) { [weak self] newState in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.aotState = newState
                self.fexCacheStats = self.aotService.cacheStats()
            }
        }

        refreshRuntime()
        refreshCacheStats()
        refreshStoreGames()
        refreshOutdatedHostBundlesAndIcons()

        if loadedSettings.acceptedTermsVersion >= TermsOfUse.currentVersion {
            let client = self.telemetryClient
            Task.detached(priority: .utility) {
                await client.flushPending()
            }
        }
    }

    func t(en: String, es: String) -> String {
        L10n.t(en: en, es: es, language: resolvedLanguage)
    }

    func languageDisplayName(_ language: AppLanguage) -> String {
        switch language {
        case .system:
            return t(en: "System (automatic)", es: "Sistema (automático)")
        case .en:
            return "English"
        case .es:
            return "Español"
        }
    }

    var isSystemReady: Bool {
        runtime?.isNativeArm64 == true && entitlementProbe?.isOK == true && !systemReport.isBlocked
    }

    var primarySupportPlatform: SupportPlatform {
        SupportLinks.preferredPlatform()
    }

    var secondarySupportPlatform: SupportPlatform {
        SupportLinks.secondaryPlatform()
    }

    var backend: WineBackend {
        WineBackend(
            customRuntimeRoot: settings.customRuntimePath,
            fexCacheDirectory: FEXAOTService.defaultCacheDirectory,
            enableFEXAOT: settings.enableFEXAOT
        )
    }

    var allVisibleApps: [WindowsApp] {
        apps + storeApps
    }

    var filteredApps: [WindowsApp] {
        let base: [WindowsApp]
        switch section {
        case .allApps: base = allVisibleApps
        case .productivity: base = allVisibleApps.filter { $0.kind == .application }
        case .games: base = allVisibleApps.filter { $0.kind == .game }
        case .settings: base = []
        }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter { $0.name.lowercased().contains(q) }
    }

    var selectedApp: WindowsApp? {
        guard let selectedAppID else { return nil }
        return allVisibleApps.first { $0.id == selectedAppID }
    }

    func refreshStoreGames() {
        let prefixes = prefixManager.allPrefixes
        let savedApps = apps
        Task.detached(priority: .utility) {
            let discovered = StoreLibraryScanner.scan(prefixes: prefixes)
            let savedNames = Set(savedApps.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
            let mapped = discovered
                .filter { !savedNames.contains($0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
                .map { $0.asWindowsApp() }
            await MainActor.run { [weak self] in
                self?.storeApps = mapped
            }
        }
    }

    func refreshSystemChecks() {
        systemReport = SystemRequirements.current(language: resolvedLanguage)
        macConditions = MacConditions.current(language: resolvedLanguage)
    }

    func saveSettings() {
        L10n.setPreference(settings.language)
        resolvedLanguage = L10n.current
        refreshSystemChecks()
        do {
            try settingsStore.save(settings)
            refreshRuntime()
        } catch {
            alert = UserAlert(
                title: t(en: "Could not save settings", es: "No se pudieron guardar los ajustes"),
                message: error.localizedDescription
            )
        }
    }

    func acceptTermsAndContinue() {
        settings.acceptedTermsVersion = TermsOfUse.currentVersion
        saveSettings()
        let client = telemetryClient
        Task.detached(priority: .utility) {
            await client.flushPending()
        }
    }

    func finishOnboarding() {
        settings.completedOnboarding = true
        saveSettings()
        showOnboarding = false
    }

    func dismissSupportNudge() {
        supportNudgeAppName = nil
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
                guard let self else { return }
                self.runtime = finalRuntime
                self.entitlementProbe = probe
                self.hasCompletedInitialRuntimeCheck = true
                self.refreshSystemChecks()
            }
        }
    }

    func refreshCacheStats() {
        fexCacheStats = aotService.cacheStats()
    }

    // MARK: - Runtime Download & App Updates

    func downloadRuntime() {
        guard !isDownloadingRuntime else { return }
        guard let componentsURL = RuntimeDownloader.configuredComponentsURL() else {
            runtimeDownloadError = t(
                en: "Engine downloads are only configured in official releases. Build from source or set BLACKWINE_COMPONENTS_URL.",
                es: "La descarga automática del motor solo viene en versiones oficiales. Compilalo o configurá BLACKWINE_COMPONENTS_URL."
            )
            return
        }

        isDownloadingRuntime = true
        runtimeDownloadProgress = 0
        runtimeDownloadError = nil
        runtimeDownloadStatus = t(en: "Checking available engine…", es: "Buscando motor disponible…")

        let runtimeDir = AppSettings.supportDirectory.appendingPathComponent("runtime", isDirectory: true)
        let downloadsDir = AppSettings.cachesDirectory.appendingPathComponent("downloads", isDirectory: true)

        Task { [weak self] in
            guard let self else { return }
            do {
                let manifest = try await RuntimeDownloader.fetchManifest(from: componentsURL)
                guard let package = manifest.runtimes.first else {
                    throw UpdateError.invalidResponse(
                        self.t(en: "No runtime packages found in manifest.", es: "No se encontraron paquetes de motor en el manifiesto.")
                    )
                }
                let installed = try await RuntimeDownloader.install(
                    package,
                    into: runtimeDir,
                    downloadsDir: downloadsDir
                ) { [weak self] fraction, status in
                    Task { @MainActor [weak self] in
                        self?.runtimeDownloadProgress = fraction
                        self?.runtimeDownloadStatus = status
                    }
                }
                self.settings.runtimePackageID = installed.id
                self.isDownloadingRuntime = false
                self.runtimeDownloadProgress = 1.0
                self.runtimeDownloadStatus = nil
                self.saveSettings()
                self.showToast(self.t(en: "BlackWine engine installed", es: "Motor de BlackWine instalado"))
            } catch {
                self.isDownloadingRuntime = false
                self.runtimeDownloadProgress = nil
                self.runtimeDownloadStatus = nil
                self.runtimeDownloadError = error.localizedDescription
            }
        }
    }

    static func configuredUpdateFeedURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary
    ) -> URL? {
        let raw = environment["BLACKWINE_UPDATE_FEED_URL"] ?? (infoDictionary?["BlackWineUpdateFeedURL"] as? String)
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed), RuntimeDownloader.isTrustedURL(url) else {
            return nil
        }
        return url
    }

    func checkForAppUpdates() {
        guard !isCheckingUpdates else { return }
        guard let feedURL = Self.configuredUpdateFeedURL() else {
            appUpdateStatusMessage = t(
                en: "Update checks only work in official releases.",
                es: "Las actualizaciones automáticas solo funcionan en versiones oficiales."
            )
            return
        }

        let currentVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveVersion = (currentVersion?.isEmpty == false) ? currentVersion! : "0.1.0"

        isCheckingUpdates = true
        appUpdateStatusMessage = nil
        availableAppUpdate = nil

        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await AppUpdater.check(currentVersion: effectiveVersion, feedURL: feedURL)
                self.isCheckingUpdates = false
                switch result {
                case .upToDate(let ver):
                    self.appUpdateStatusMessage = self.t(
                        en: "BlackWine \(ver) is up to date.",
                        es: "BlackWine \(ver) está al día."
                    )
                case .available(let release):
                    self.availableAppUpdate = release
                    self.appUpdateStatusMessage = self.t(
                        en: "BlackWine \(release.version) is available.",
                        es: "BlackWine \(release.version) ya está disponible."
                    )
                case .needsNewerMacOS(let release):
                    self.appUpdateStatusMessage = self.t(
                        en: "BlackWine \(release.version) requires macOS \(release.minimumSystemVersion) or later.",
                        es: "BlackWine \(release.version) requiere macOS \(release.minimumSystemVersion) o superior."
                    )
                }
            } catch {
                self.isCheckingUpdates = false
                self.appUpdateStatusMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Finder Double-Click & Drag-and-Drop

    func handleIncomingURLs(_ urls: [URL]) {
        for url in urls {
            if HostIntegration.isExternalWindowsURL(url) {
                handleProtocolURL(url)
                return
            }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                pendingExistingEntry = PendingExistingEntry(url: url)
                NSApplication.shared.activate(ignoringOtherApps: true)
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
            showToast(t(
                en: "No installed app handles \(scheme):// links",
                es: "Ninguna aplicación instalada maneja enlaces \(scheme)://"
            ))
            return
        }
        do {
            let cmd = try backend.openProtocolURLCommand(url, prefix: prefix, runtime: runtime, logLevel: settings.logLevel)
            _ = try tracker.launch(id: UUID(), name: "url-\(scheme)", command: cmd)
            showToast(t(
                en: "Opening \(scheme):// link in \(prefix.name)",
                es: "Abriendo enlace \(scheme):// en \(prefix.name)"
            ))
        } catch {
            alert = UserAlert(
                title: t(en: "Could not open \(scheme):// link", es: "No se pudo abrir el enlace \(scheme)://"),
                message: error.localizedDescription
            )
        }
    }

    func openFilePicker() {
        let panel = NSOpenPanel()
        panel.title = t(en: "Choose a Windows game folder, app, or installer", es: "Elegí una carpeta de juego, programa o instalador de Windows")
        panel.prompt = t(en: "Open", es: "Abrir")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "exe"), UTType(filenameExtension: "msi")].compactMap { $0 }
        if panel.runModal() == .OK, let url = panel.url {
            handleIncomingURLs([url])
        }
    }

    func openExistingGamePicker() {
        let panel = NSOpenPanel()
        panel.title = t(en: "Choose an installed game folder or .exe", es: "Elegí una carpeta o .exe de un juego o app instalada")
        panel.prompt = t(en: "Select", es: "Elegir")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "exe")].compactMap { $0 }
        if panel.runModal() == .OK, let url = panel.url {
            pendingExistingEntry = PendingExistingEntry(url: url)
        }
    }

    func openInstallerPicker() {
        let panel = NSOpenPanel()
        panel.title = t(en: "Choose a Windows installer (.exe or .msi)", es: "Elegí un instalador de Windows (.exe o .msi)")
        panel.prompt = t(en: "Open", es: "Abrir")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "exe"), UTType(filenameExtension: "msi")].compactMap { $0 }
        if panel.runModal() == .OK, let url = panel.url {
            let analysis = WindowsEntryClassifier.classify(url)
            if analysis.kind != .unsupported {
                pendingEntry = PendingEntrySheet(analysis: analysis)
            }
        }
    }

    // MARK: - Add Existing Folder & Install / Portable Workflows

    func addExistingGame(
        folder: URL,
        executableRelativePath: String,
        name: String,
        kind: AppKind,
        createMacShortcut: Bool,
        launchWhenReady: Bool = false
    ) {
        guard let runtime else {
            alert = UserAlert(
                title: t(en: "BlackWine isn't ready", es: "BlackWine todavía no está listo"),
                message: t(
                    en: "Engine not installed. Open Settings to install it.",
                    es: "Falta el motor. Abrí Ajustes para instalarlo."
                )
            )
            return
        }
        guard !isInstalling else { return }

        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveName = trimmed.isEmpty ? folder.lastPathComponent : trimmed

        isInstalling = true
        lastInstalledApp = nil
        installProgressText = t(
            en: "Setting up \(effectiveName)…",
            es: "Preparando \(effectiveName)…"
        )

        let backend = self.backend
        let prefixManager = self.prefixManager
        let tracker = self.tracker
        let aotService: FEXAOTService = self.aotService
        let enableAOT = settings.enableFEXAOT
        let defaultProfile = settings.defaultProfile
        let lang = resolvedLanguage

        Task.detached(priority: .userInitiated) { [weak self] in
            await aotService.cancelIfRunning()
            do {
                let prefix = try prefixManager.createPrefix(name: effectiveName, runtimeID: runtime.id)
                try await backend.ensurePrefixReady(prefix, runtime: runtime, stopServicesAfterInit: true) { cmd, stepName in
                    let session = try tracker.launch(id: prefix.id, name: stepName, command: cmd)
                    return await session.waitForExit()
                }
                PrefixManager.ensureFontSmoothingDefaults(in: prefix)

                var newApp = WindowsApp(
                    name: effectiveName,
                    kind: kind,
                    folder: folder,
                    executableRelativePath: executableRelativePath,
                    prefixID: prefix.id,
                    graphics: GraphicsSettings(profile: defaultProfile),
                    notes: L10n.t(en: "Added from folder", es: "Agregada desde carpeta", language: lang)
                )

                let exeURL = newApp.executableURL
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
                    self.isInstalling = false
                    self.installProgressText = nil
                    if launchWhenReady {
                        self.lastInstalledApp = nil
                        self.pendingExistingEntry = nil
                        self.launch(addedApp)
                    } else {
                        self.lastInstalledApp = addedApp
                        self.showToast(self.t(en: "\(addedApp.name) is ready", es: "\(addedApp.name) quedó lista"))
                    }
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
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.isInstalling = false
                    self.installProgressText = nil
                    self.alert = UserAlert(
                        title: self.t(en: "Could not add \(effectiveName)", es: "No se pudo agregar \(effectiveName)"),
                        message: error.localizedDescription
                    )
                }
            }
        }
    }

    func installWindowsEntry(
        url: URL,
        name: String,
        asInstaller: Bool,
        createMacShortcut: Bool,
        preferShortcutName: Bool = true
    ) {
        guard let runtime else {
            alert = UserAlert(
                title: t(en: "BlackWine isn't ready", es: "BlackWine todavía no está listo"),
                message: t(
                    en: "Engine not installed. Open Settings to install it.",
                    es: "Falta el motor. Abrí Ajustes para instalarlo."
                )
            )
            return
        }
        guard !isInstalling else { return }

        isInstalling = true
        lastInstalledApp = nil
        installProgressText = asInstaller
            ? t(en: "Setting up installer for \(name)…", es: "Preparando instalador para \(name)…")
            : t(en: "Preparing \(name)…", es: "Preparando \(name)…")

        let backend = self.backend
        let prefixManager = self.prefixManager
        let tracker = self.tracker
        let aotService: FEXAOTService = self.aotService
        let enableAOT = settings.enableFEXAOT
        let defaultProfile = settings.defaultProfile
        let lang = resolvedLanguage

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
                        guard let self else { return }
                        self.installProgressText = L10n.t(
                            en: "Installing \(name)… Finish setup in the installer window.",
                            es: "Instalando \(name)… Seguí en la ventana del instalador.",
                            language: lang
                        )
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
                        self?.installProgressText = L10n.t(
                            en: "Creating shortcut…",
                            es: "Creando acceso directo…",
                            language: lang
                        )
                    }

                    let after = AppInstaller.snapshot(of: prefix)
                    let candidates = AppInstaller.detectInstalledCandidates(before: before, after: after, prefix: prefix)
                    guard let best = candidates.first(where: { $0.score >= 0 }) ?? candidates.first else {
                        throw BlackwineError.installFailed(
                            L10n.t(
                                en: "The installer closed without adding any app.",
                                es: "El instalador cerró sin agregar ninguna app.",
                                language: lang
                            )
                        )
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
                        notes: L10n.t(
                            en: "Installed from \(url.lastPathComponent)",
                            es: "Instalada desde \(url.lastPathComponent)",
                            language: lang
                        )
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
                        self.showToast(self.t(en: "\(addedApp.name) is ready", es: "\(addedApp.name) quedó lista"))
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
                        notes: L10n.t(en: "Portable application", es: "Aplicación portable", language: lang)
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
                    guard let self else { return }
                    self.isInstalling = false
                    self.installProgressText = nil
                    self.alert = UserAlert(
                        title: self.t(en: "Could not complete", es: "No se pudo completar"),
                        message: error.localizedDescription
                    )
                }
            }
        }
    }

    func runPortableOnce(url: URL) {
        guard let runtime else {
            alert = UserAlert(
                title: t(en: "BlackWine is not ready", es: "BlackWine no está listo"),
                message: t(en: "Check status in Settings.", es: "Revisá el estado en Ajustes.")
            )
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
                    guard let self else { return }
                    self.alert = UserAlert(
                        title: self.t(en: "Could not open \(url.lastPathComponent)", es: "No se pudo abrir \(url.lastPathComponent)"),
                        message: error.localizedDescription
                    )
                }
            }
        }
    }

    // MARK: - Launch, Stop, Shortcuts, Removal

    func launch(_ app: WindowsApp, extraFiles: [URL] = []) {
        guard let runtime else {
            alert = UserAlert(
                title: t(en: "BlackWine is not ready", es: "BlackWine no está listo"),
                message: t(en: "Check status in Settings.", es: "Revisá el estado en Ajustes.")
            )
            return
        }
        let prefix: WinePrefix
        if let pid = app.prefixID, let found = prefixManager.prefix(id: pid) {
            prefix = found
        } else if let shared = try? prefixManager.sharedPortablePrefix(runtimeID: runtime.id) {
            prefix = shared
        } else {
            alert = UserAlert(
                title: t(en: "Could not open \(app.name)", es: "No se pudo abrir \(app.name)"),
                message: t(en: "Installation files are missing.", es: "Faltan archivos de la instalación.")
            )
            return
        }

        if extraFiles.isEmpty && (tracker.session(for: app.id)?.state.isRunning == true || launchStates[app.id]?.isRunning == true) {
            activateRunningApp(app, prefix: prefix)
            return
        }

        var updated = app
        updated.lastOpened = Date()
        if library.app(id: updated.id) != nil {
            try? library.update(updated)
            apps = library.apps
        } else if let idx = storeApps.firstIndex(where: { $0.id == updated.id }) {
            storeApps[idx] = updated
        }

        lastCrashByApp[app.id] = nil
        logsByApp[app.id] = []
        launchStates[app.id] = .running(pid: 0)

        let backend = self.backend
        let tracker = self.tracker
        let aotService: FEXAOTService = self.aotService
        let telemetryClient = self.telemetryClient
        let enableAOT = settings.enableFEXAOT
        let logLevel = settings.logLevel
        let customRuntimePath = settings.customRuntimePath?.path
        let appsSnapshot = self.apps

        let metricsDir = AppSettings.cachesDirectory.appendingPathComponent("metrics", isDirectory: true)
        let metricsURL = metricsDir.appendingPathComponent("\(UUID().uuidString).json")

        Task.detached(priority: .userInitiated) { [weak self] in
            await aotService.cancelIfRunning()
            let monitor = SessionMonitor()
            do {
                try? FileManager.default.createDirectory(at: metricsDir, withIntermediateDirectories: true)
                let peArch = (try? PEInspector.inspect(app.executableURL).machine.rawValue) ?? "unknown"

                try await backend.ensurePrefixReady(prefix, runtime: runtime) { cmd, stepName in
                    let session = try tracker.launch(id: prefix.id, name: stepName, command: cmd)
                    return await session.waitForExit()
                }
                if Self.activeAppIDs(in: prefix.id, excluding: app.id, apps: appsSnapshot, tracker: tracker).isEmpty {
                    PrefixManager.clearStaleCrashMarkers(in: prefix)
                }
                PrefixManager.ensureFontSmoothingDefaults(in: prefix)

                let directCmd = try backend.launchCommand(
                    for: app,
                    extraFileArguments: extraFiles,
                    prefix: prefix,
                    runtime: runtime,
                    logLevel: logLevel,
                    metricsOutputURL: metricsURL
                )

                let cmd: LaunchCommand
                if let hostBundle = MacAppShortcutGenerator.ensureHostBundle(for: app),
                   let hostExec = MacAppShortcutGenerator.hostLaunchExecutable(for: hostBundle.appBundleURL) {
                    var hostEnv: [String: String] = [
                        "BLACKWINE_HOST_MANAGED": "1",
                        "BLACKWINE_METRICS_OUT": metricsURL.path,
                    ]
                    if let customRuntimePath, !customRuntimePath.isEmpty {
                        hostEnv["BLACKWINE_RUNTIME"] = customRuntimePath
                    }
                    cmd = LaunchCommand(
                        executable: hostExec,
                        arguments: ["--host-launch", app.id.uuidString] + extraFiles.map(\.path),
                        environment: hostEnv,
                        workingDirectory: WineBackend.resolvedWorkingDirectory(for: app),
                        waitsForChildProcesses: true,
                        notes: directCmd.notes
                    )
                } else {
                    cmd = directCmd
                }

                let prefixPath = prefix.path.path
                let sampler = Task.detached(priority: .utility) {
                    while !Task.isCancelled {
                        let ram = PrefixResourceSampler.currentResidentBytes(inPrefix: prefixPath)
                        let info = ProcessInfo.processInfo
                        monitor.recordSample(
                            ramBytes: ram,
                            thermal: info.thermalState,
                            lowPower: info.isLowPowerModeEnabled,
                            onBattery: MacConditions.isRunningOnBattery()
                        )
                        try? await Task.sleep(for: .seconds(5))
                    }
                }
                monitor.attachSampler(sampler)

                _ = try tracker.launch(
                    id: app.id,
                    name: app.name,
                    command: cmd,
                    onLine: { [weak self] line in
                        monitor.appendLog(line.text)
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
                            guard monitor.markExitedOnce() else { return }
                            monitor.cancelSampler()
                            Task.detached(priority: .utility) { [weak self] in
                                let otherActive = Self.activeAppIDs(in: prefix.id, excluding: app.id, apps: appsSnapshot, tracker: tracker)
                                if otherActive.isEmpty {
                                    backend.cleanupOrphanedPrefixProcessesIfIdle(prefix: prefix, runtime: runtime)
                                }

                                let metrics = MullionMetricsSnapshot.load(from: metricsURL)
                                try? FileManager.default.removeItem(at: metricsURL)
                                let snap = monitor.snapshot()
                                let (analysis, acceptedTerms) = await MainActor.run { [weak self] () -> (CrashAnalysis, Int) in
                                    let lang = self?.resolvedLanguage ?? .en
                                    let analysis = CrashAnalyzer.analyze(
                                        logText: snap.logText,
                                        launchState: newState,
                                        language: lang
                                    )
                                    guard let self else { return (analysis, 0) }
                                    if analysis.outcome != .cleanExit {
                                        self.lastCrashByApp[app.id] = analysis
                                    } else {
                                        self.lastCrashByApp[app.id] = nil
                                        if snap.durationSec >= 600 {
                                            self.settings.completedSessionsCount += 1
                                            let count = self.settings.completedSessionsCount
                                            let lastPrompt = self.settings.lastSupportPromptAt
                                            let cooldownPassed = lastPrompt == nil
                                                || Date().timeIntervalSince(lastPrompt!) >= 3 * 86_400
                                            if count == 1 || (count % 3 == 0 && cooldownPassed) {
                                                self.supportNudgeAppName = app.name
                                                self.settings.lastSupportPromptAt = Date()
                                            }
                                            try? self.settingsStore.save(self.settings)
                                        }
                                    }
                                    self.refreshSystemChecks()
                                    return (analysis, self.settings.acceptedTermsVersion)
                                }

                                if acceptedTerms >= TermsOfUse.currentVersion {
                                    let payload = SessionTelemetryPayload.build(
                                        app: app,
                                        peArch: peArch,
                                        durationSec: snap.durationSec,
                                        launchState: newState,
                                        analysis: analysis,
                                        metrics: metrics,
                                        peakRamBytes: snap.peakRamBytes,
                                        thermalPeak: snap.worstThermal,
                                        lowPowerMode: snap.anyLowPower,
                                        pluggedIn: !snap.everOnBattery
                                    )
                                    await telemetryClient.enqueueAndFlush(payload)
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
                monitor.cancelSampler()
                try? FileManager.default.removeItem(at: metricsURL)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    let failedState = LaunchState.failed(error.localizedDescription)
                    self.launchStates[app.id] = failedState
                    self.lastCrashByApp[app.id] = CrashAnalyzer.analyze(
                        logText: "",
                        launchState: failedState,
                        language: self.resolvedLanguage
                    )
                    self.alert = UserAlert(
                        title: self.t(en: "Could not open \(app.name)", es: "No se pudo abrir \(app.name)"),
                        message: error.localizedDescription
                    )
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
        showToast(t(en: "\(app.name) is already open", es: "\(app.name) ya está abierta"))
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
            alert = UserAlert(
                title: t(en: "Could not save", es: "No se pudo guardar"),
                message: error.localizedDescription
            )
        }
    }

    private func refreshOutdatedHostBundlesAndIcons() {
        let currentApps = self.apps
        let library = self.library
        Task.detached(priority: .utility) { [weak self] in
            var changed = false
            for app in currentApps {
                guard FileManager.default.fileExists(atPath: app.executableURL.path) else { continue }
                let hadShortcut = app.shortcutAppPath != nil
                if let generated = MacAppShortcutGenerator.ensureHostBundle(for: app) {
                    var updated = app
                    var appChanged = false
                    if hadShortcut && updated.shortcutAppPath != generated.appBundleURL {
                        updated.shortcutAppPath = generated.appBundleURL
                        appChanged = true
                    }
                    if let png = generated.iconPNGURL, updated.iconPNGPath != png {
                        updated.iconPNGPath = png
                        appChanged = true
                    }
                    if appChanged {
                        try? library.update(updated)
                    }
                    changed = true
                }
            }
            if changed {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.apps = self.library.apps
                }
            }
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
            showToast(t(en: "Shortcut added to Applications", es: "Acceso agregado a tus Aplicaciones"))
        } catch {
            alert = UserAlert(
                title: t(en: "Could not create shortcut", es: "No se pudo crear el acceso"),
                message: error.localizedDescription
            )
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
        lastCrashByApp[app.id] = nil
        if selectedAppID == app.id { selectedAppID = nil }
        showToast(t(en: "\(app.name) moved to Trash", es: "\(app.name) movida a la Papelera"))
    }

    func triggerAOTNow() {
        guard let runtime else { return }
        guard let prefix = prefixManager.allPrefixes.first(where: { $0.isInitialized() }) else {
            showToast(t(en: "Open an app first to optimize it", es: "Abrí una app primero para optimizarla"))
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
            showToast(t(en: "Open BlackWine.app to configure file associations", es: "Abrí BlackWine.app para configurar la asociación"))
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
                showToast(t(en: "BlackWine is now the default app for .exe and .msi", es: "BlackWine quedó como predeterminada para .exe y .msi"))
            } catch {
                alert = UserAlert(
                    title: t(en: "Could not change file association", es: "No se pudo cambiar la asociación"),
                    message: error.localizedDescription
                )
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
