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
    case assistants
    case settings
    case steam(UUID)

    var id: Self { self }

    var title: String {
        title(language: L10n.current)
    }

    func title(language: ResolvedLanguage) -> String {
        switch self {
        case .allApps: return L10n.t(en: "Library", es: "Biblioteca", language: language)
        case .productivity: return L10n.t(en: "Apps", es: "Apps", language: language)
        case .games: return L10n.t(en: "Games", es: "Juegos", language: language)
        case .assistants: return L10n.t(en: "Assistants", es: "Asistentes", language: language)
        case .settings: return L10n.t(en: "Settings", es: "Ajustes", language: language)
        case .steam: return "Steam"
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
        case .assistants: return L10n.t(en: "Assistants", es: "Asistentes", language: language)
        case .settings: return L10n.t(en: "Settings", es: "Ajustes", language: language)
        case .steam: return "Steam"
        }
    }

    var systemImage: String {
        switch self {
        case .allApps: return "square.grid.2x2"
        case .productivity: return "macwindow"
        case .games: return "gamecontroller"
        case .assistants: return "bubble.left.and.bubble.right"
        case .settings: return "gearshape"
        case .steam: return "square.stack.3d.up.fill"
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

    func appendLogs(_ texts: [String]) {
        guard !texts.isEmpty else { return }
        lock.withLock {
            if texts.count >= 400 {
                logs = Array(texts.suffix(400))
            } else {
                logs.append(contentsOf: texts)
                if logs.count > 400 {
                    logs.removeFirst(logs.count - 400)
                }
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
    @Published var assistantClient: AgentClient = .mcp(.claude)
    @Published var assistantReplies: [MCPConnector.Client: Date] = [:]
    @Published var assistantExampleApp: String?
    @Published var section: SidebarSection = .allApps {
        didSet {
            if section != oldValue { searchQuery = ""; selectedAppID = nil }
            if section != .assistants { assistantExampleApp = nil }
        }
    }
    @Published var apps: [WindowsApp] = []
    @Published var storeApps: [WindowsApp] = []
    @Published var selectedAppID: UUID?
    @Published var searchQuery: String = "" {
        didSet { if selectedAppID != nil && selectedApp == nil { selectedAppID = nil } }
    }
    @Published var focusSearch = UUID()
    @Published var installStage: InstallationStage?
    @Published var installerPrefix: WinePrefix?
    @Published var backgroundAppID: UUID?
    @Published var backgroundResult: String?
    @Published var preparingApps: Set<UUID> = []
    struct SteamPlay: Hashable {
        let clientID: UUID
        let action: SteamLibrary.Action
    }

    private struct GameWatch: Sendable {
        let target: SteamGameTarget?
        let start = ContinuousClock.now
        var session = SteamGameSession()
        var task: Task<Void, Never>?
        var lastFullCheck = ContinuousClock.now
    }

    private var watches: [SteamPlay: GameWatch] = [:]
    private var clientWatches: [UUID: Task<Void, Never>] = [:]
    @Published private(set) var steamGames: [SteamPlay: SteamGameSession.Phase] = [:]
    @Published var supportFeedback = false
    @Published var linkingSteam = false

    var hasWorkInProgress: Bool {
        isInstalling || linkingSteam || isDownloadingRuntime || !preparingApps.isEmpty ||
            !steamRequests.isEmpty || !steamGames.isEmpty || tracker.hasActiveSessions
    }

    @Published var runtime: WineRuntime?
    @Published var entitlementProbe: EntitlementProbeResult?
    @Published var hasCompletedInitialRuntimeCheck: Bool = false
    @Published var settings: AppSettings
    @Published var resolvedLanguage: ResolvedLanguage
    @Published var systemReport: SystemCheckReport
    @Published var macConditions: [MacConditions.ConditionNotice]

    @Published var pendingEntry: PendingEntrySheet?
    @Published var pendingExistingEntry: PendingExistingEntry?
    @Published var installationName = ""
    @Published var installationStarted = Date()
    @Published var showInstallationDetails = false
    var installProgressText: String? {
        guard isInstalling else { return nil }
        return (installStage ?? .preparing).message(name: installationName, language: resolvedLanguage)
    }
    var canShowInstaller: Bool {
        installerPrefix != nil && (installStage == .installing || installStage == .checking)
    }

    private func beginInstallation(_ name: String) {
        backgroundResult = nil
        installationName = name
        installationStarted = Date()
        showInstallationDetails = false
        installStage = .preparing
        installerPrefix = nil
        autoStartedAppID = nil
        isInstalling = true
        lastInstalledApp = nil
    }
    @Published var isInstalling: Bool = false
    @Published var lastInstalledApp: WindowsApp?
    @Published var autoStartedAppID: UUID?

    @Published var showOnboarding: Bool
    @Published var showGraphicsGuide: Bool = false
    @Published var showOpenSourceNotices: Bool = false
    @Published var showTermsSheet: Bool = false
    @Published var supportNudgeAppName: String? = nil

    @Published var launchStates: [UUID: LaunchState] = [:]
    @Published private(set) var steamOpenings: [UUID: SteamOpening] = [:]
    private var windowChecks: [UUID: Task<Void, Never>] = [:]
    #if STEAM_LAB
    @Published var steamLabMode: SteamLabMode = .compatible
    #endif
    @Published private(set) var steamRequests: [UUID: SteamLibrary.Action] = [:]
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
    @Published var cliStatus: AgentIntegrationInstaller.CLIStatus = AgentIntegrationInstaller.status()

    let library: AppLibrary
    let prefixManager: PrefixManager
    let sessionStore: SessionStore
    let tracker: ProcessTracker
    let telemetryClient: TelemetryClient
    private let settingsStore: JSONFileStore<AppSettings>
    private var aotService: FEXAOTService!
    private var storeChangeObserver: NSObjectProtocol?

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
        self.sessionStore = SessionStore(supportDirectory: support)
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

        self.storeChangeObserver = StoreChangeNotifier.observe(supportDirectory: support) { [weak self] kind in
            Task { @MainActor [weak self] in
                self?.handleExternalStoreChange(kind)
            }
        }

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
        #if !STEAM_LAB
        refreshOutdatedHostBundlesAndIcons()
        #endif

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
        AppLibrary.visible(saved: apps, discovered: storeApps)
    }

    var steamClients: [WindowsApp] {
        apps.filter { $0.isSteamClient && $0.prefixID != nil && $0.steamShortcut == nil }
    }

    func steamPlay(for app: WindowsApp) -> SteamPlay? {
        if let link = app.steamShortcut { return SteamPlay(clientID: link.clientID, action: .shortcut(link)) }
        guard app.detectedStore == .steam, let prefix = app.prefixID,
              let client = steamClients.first(where: { $0.prefixID == prefix }),
              let id = UInt32(app.notes.dropFirst("store:steam:".count)), id > 0 else { return nil }
        return SteamPlay(clientID: client.id, action: .play(id))
    }

    func sendingSteamShortcut(for app: WindowsApp) -> Bool {
        guard let play = steamPlay(for: app) else { return false }
        return steamRequests[play.clientID] == play.action || steamGames[play] != nil
    }

    func hasDelegatedGame(_ clientID: UUID) -> Bool {
        steamGames.keys.contains { $0.clientID == clientID } || steamRequests[clientID] != nil
    }

    private func watchGame(_ play: SteamPlay, target: SteamGameTarget?, events: SteamGameEvents) {
        steamGames[play] = .opening
        var watch = GameWatch(target: target)
        watch.task = Task { [weak self] in
            var events = events
            while !Task.isCancelled {
                guard let prior = self?.watches[play] else { return }
                // Most of a play session only needs one PID lookup. Recheck the
                // whole prefix on transitions, periodically and before any quit.
                let (sample, fullCheck) = await Task.detached(priority: .utility) {
                    if case .running(let identity) = prior.session.phase,
                       prior.lastFullCheck.duration(to: .now) < .seconds(15),
                       target?.stillMatches(identity) == true {
                        return (Optional([identity]), false)
                    }
                    return (target?.candidates(), true)
                }.value
                guard !Task.isCancelled, let self, var current = self.watches[play] else { return }
                if fullCheck { current.lastFullCheck = .now }
                let elapsed = current.start.duration(to: .now)
                let reportedExit = sample?.isEmpty == true && events.finished()
                current.session.observe(sample, elapsed: elapsed, steamReportedExit: reportedExit)
                self.watches[play] = current
                let next = current.session.phase
                if next == .ended {
                    self.clearGame(play)
                    if let client = self.library.app(id: play.clientID), !self.hasDelegatedGame(client.id) {
                        self.steamRequest(.shutdown, client: client)
                    }
                    return
                }
                if self.steamGames[play] != next { self.steamGames[play] = next }
                if next == .unconfirmed { return }
                try? await Task.sleep(for: next == .opening ? .seconds(1) : .seconds(3))
            }
        }
        watches[play] = watch
    }

    private func clearGame(_ play: SteamPlay) {
        watches.removeValue(forKey: play)?.task?.cancel()
        steamGames[play] = nil
    }

    /// Games started in the Windows client have no delegated play to watch.
    private func watchClient(_ client: WindowsApp, prefix: WinePrefix) {
        guard let source = SteamLibrary(client: client, prefix: prefix, storageRoot: prefixManager.storageRoot) else { return }
        clientWatches[client.id]?.cancel()
        clientWatches[client.id] = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                var events = SteamGameEvents(source: source, action: .showClient)
                do { try await events.waitForLastExit() } catch { return }
                await MainActor.run { [weak self] in
                    guard !Task.isCancelled, let self, !self.hasDelegatedGame(client.id),
                          let current = self.library.app(id: client.id) else { return }
                    self.steamRequest(.shutdown, client: current)
                }
            }
        }
    }

    func reviewGame(_ play: SteamPlay) {
        guard let phase = steamGames[play], let client = library.app(id: play.clientID) else { return }
        let dialog = NSAlert()
        dialog.addButton(withTitle: t(en: "Cancel", es: "Cancelar"))
        if case .running(let identity) = phase, let target = watches[play]?.target {
            dialog.messageText = t(en: "Quit \(identity.name)?", es: "¿Cerrar \(identity.name)?")
            dialog.informativeText = t(en: "Save first. Steam will close when the last game exits.",
                                       es: "Guardá la partida primero. Steam se cerrará cuando termine el último juego.")
            dialog.addButton(withTitle: t(en: "Quit Game", es: "Cerrar juego"))
            guard dialog.runModal() == .alertSecondButtonReturn, steamGames[play] == phase else { return }
            Task {
                let matches = await Task.detached(priority: .userInitiated) { target.candidates() }.value
                guard steamGames[play] == phase, var watch = watches[play],
                      matches == [identity], let owner = NSRunningApplication(processIdentifier: identity.pid),
                      !owner.isTerminated, target.stillMatches(identity), owner.terminate() else {
                    alert = UserAlert(title: t(en: "Could not request quit", es: "No se pudo pedir el cierre"),
                                      message: t(en: "Check the game in Steam and use Stop if needed.",
                                                 es: "Revisá el juego en Steam y usá Detener si hace falta."))
                    return
                }
                watch.session.requestedQuit(at: watch.start.duration(to: .now))
                watches[play] = watch
                steamGames[play] = watch.session.phase
            }
        } else if phase == .unconfirmed || phase == .ambiguous {
            dialog.messageText = t(en: "Check the game in Steam", es: "Revisá el juego en Steam")
            dialog.informativeText = t(en: "A single game process could not be confirmed. Use Stop in Steam. Reset Play only if the game has closed.",
                                       es: "No se pudo identificar un único proceso. Usá Detener en Steam. Restablecé Jugar solo si el juego ya se cerró.")
            dialog.addButton(withTitle: t(en: "Show Steam", es: "Mostrar Steam"))
            dialog.addButton(withTitle: t(en: "Reset Play", es: "Restablecer Jugar"))
            let result = dialog.runModal()
            if result == .alertSecondButtonReturn { steamRequest(.showClient, client: client) }
            if result == .alertThirdButtonReturn, steamGames[play] == phase { clearGame(play) }
        }
    }

    var filteredApps: [WindowsApp] {
        let base: [WindowsApp]
        switch section {
        case .allApps: base = allVisibleApps
        case .productivity: base = allVisibleApps.filter { $0.kind == .application }
        case .games: base = allVisibleApps.filter { $0.kind == .game }
        case .settings, .assistants: base = []
        case .steam: base = []
        }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter { $0.name.localizedStandardContains(q) }
    }

    var recentApps: [WindowsApp] {
        guard searchQuery.isEmpty, section == .allApps else { return [] }
        return Array(filteredApps.filter { $0.lastOpened != nil }.sorted {
            ($0.lastOpened ?? .distantPast) > ($1.lastOpened ?? .distantPast)
        }.prefix(3))
    }

    var selectedApp: WindowsApp? {
        guard let selectedAppID else { return nil }
        return filteredApps.first { $0.id == selectedAppID }
    }

    func refreshStoreGames() {
        #if !STEAM_LAB
        let prefixes = prefixManager.allPrefixes
        Task.detached(priority: .utility) {
            let mapped = StoreLibraryScanner.scan(prefixes: prefixes).map { $0.asWindowsApp() }
            await MainActor.run { [weak self] in
                self?.storeApps = mapped
            }
        }
        #endif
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
            StoreChangeNotifier.post(.settings)
            refreshRuntime()
        } catch {
            alert = UserAlert(
                title: t(en: "Could not save settings", es: "No se pudieron guardar los ajustes"),
                message: error.localizedDescription
            )
        }
    }

    private func handleExternalStoreChange(_ kind: StoreChangeKind) {
        switch kind {
        case .library:
            apps = library.reload()
            refreshStoreGames()
        case .prefixes:
            _ = prefixManager.reload()
            refreshStoreGames()
        case .settings:
            let reloaded = settingsStore.load(default: settings)
            if reloaded != settings {
                settings = reloaded
                L10n.setPreference(reloaded.language)
                resolvedLanguage = L10n.current
                refreshSystemChecks()
                refreshRuntime()
            }
        case .sessions, .memory:
            break
        }
    }

    func refreshAgentStatus() {
        cliStatus = AgentIntegrationInstaller.status()
    }

    func saveAgentPreference(_ key: WritableKeyPath<AppSettings, Bool>, value: Bool) {
        // Publish only a persisted change. The MCP server reads this file on each request.
        do {
            settings = try settingsStore.updateLocked(default: settings) { $0[keyPath: key] = value }
            StoreChangeNotifier.post(.settings)
        } catch {
            settings = settingsStore.load(default: settings)
            alert = UserAlert(
                title: t(en: "Could not save MCP permissions", es: "No se pudieron guardar los permisos de MCP"),
                message: error.localizedDescription
            )
        }
    }

    func installCLITool() {
        defer { refreshAgentStatus() }
        do {
            try AgentIntegrationInstaller.installCLISymlink()
        } catch {
            alert = UserAlert(
                title: t(en: "Could not install blackwinectl", es: "No se pudo instalar blackwinectl"),
                message: error.localizedDescription
            )
        }
    }

    func openClaudeDesktopExtension() {
        refreshAgentStatus()
        // The packaged extension points at this exact application. Don't silently connect a different copy.
        let installed = URL(fileURLWithPath: "/Applications/BlackWine.app", isDirectory: true)
        guard Bundle.main.bundleURL.resolvingSymlinksInPath() == installed.resolvingSymlinksInPath(),
              let mcpbPath = cliStatus.bundledMCPBPath, cliStatus.bundledMCPPath != nil,
              NSWorkspace.shared.open(URL(fileURLWithPath: mcpbPath)) else {
            alert = UserAlert(
                title: t(en: "Could not open the extension", es: "No se pudo abrir la extensión"),
                message: t(
                    en: "Check that Claude Desktop is installed and BlackWine.app is in /Applications. You can also copy the configuration from Other.",
                    es: "Verificá que Claude Desktop esté instalado y que BlackWine.app esté en /Applications. También podés copiar la configuración desde Otros."
                )
            )
            return
        }
        showToast(t(en: "Continue in Claude Desktop", es: "Continuá en Claude Desktop"))
    }

    func copyMCPConfigToClipboard() {
        refreshAgentStatus()
        guard let binary = cliStatus.bundledMCPPath else {
            alert = UserAlert(
                title: t(en: "MCP server unavailable", es: "Servidor MCP no disponible"),
                message: t(en: "Open the full BlackWine app.", es: "Abrí la app completa de BlackWine.")
            )
            return
        }
        let json = AgentIntegrationInstaller.mcpClientConfigJSON(mcpBinaryPath: binary)
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(json, forType: .string) else {
            alert = UserAlert(
                title: t(en: "Could not copy the configuration", es: "No se pudo copiar la configuración"),
                message: t(en: "Try copying again.", es: "Volvé a copiarla.")
            )
            return
        }
        showToast(t(en: "MCP configuration copied", es: "Configuración MCP copiada"))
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
        supportFeedback = false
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
        #if STEAM_LAB
        runtimeDownloadError = t(en: "Use the bundled Steam Lab engine.", es: "Usá el motor incluido en Steam Lab.")
        #else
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
        #endif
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
        #if STEAM_LAB
        appUpdateStatusMessage = t(en: "Updates disabled in Steam Lab.", es: "Actualizaciones desactivadas en Steam Lab.")
        #else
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
        #endif
    }

    // MARK: - Finder Double-Click & Drag-and-Drop

    @discardableResult
    func revealExisting(_ url: URL) -> Bool {
        let target = url.standardizedFileURL
        let matches = apps.filter { $0.executableURL.standardizedFileURL == target }
        guard let existing = matches.first else { return false }
        section = .allApps
        searchQuery = ""
        selectedAppID = existing.id
        pendingExistingEntry = nil
        pendingEntry = nil
        showToast(t(en: "\(existing.name) is already in your Library", es: "\(existing.name) ya está en Biblioteca"))
        return true
    }

    private func canStartEntry() -> Bool {
        if isInstalling || linkingSteam {
            showToast(t(en: "Finish the current task first.", es: "Esperá a que termine la tarea en curso."))
            return false
        }
        lastInstalledApp = nil
        autoStartedAppID = nil
        return true
    }

    func handleIncomingURLs(_ urls: [URL]) {
        if let protocolURL = urls.first, HostIntegration.isExternalWindowsURL(protocolURL) {
            handleProtocolURL(protocolURL)
            return
        }
        guard canStartEntry() else { return }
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
            if revealExisting(url) { return }
            let analysis = WindowsEntryClassifier.classify(url)
            if analysis.kind != .unsupported {
                pendingEntry = PendingEntrySheet(analysis: analysis)
                NSApplication.shared.activate(ignoringOtherApps: true)
                return
            }
        }
        alert = UserAlert(title: t(en: "Unsupported file", es: "Archivo no compatible"),
                          message: t(en: "Choose a Windows .exe, .msi or folder.", es: "Elegí una carpeta, un .exe o un .msi de Windows."))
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
        guard canStartEntry() else { return }
        let panel = NSOpenPanel()
        panel.title = t(en: "Choose an installed game folder or .exe", es: "Elegí una carpeta o .exe de un juego o app instalada")
        panel.prompt = t(en: "Select", es: "Elegir")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "exe")].compactMap { $0 }
        if panel.runModal() == .OK, let url = panel.url {
            if !revealExisting(url) { pendingExistingEntry = PendingExistingEntry(url: url) }
        }
    }

    func openInstallerPicker() {
        guard canStartEntry() else { return }
        let panel = NSOpenPanel()
        panel.title = t(en: "Choose a Windows installer (.exe or .msi)", es: "Elegí un instalador de Windows (.exe o .msi)")
        panel.prompt = t(en: "Open", es: "Abrir")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "exe"), UTType(filenameExtension: "msi")].compactMap { $0 }
        if panel.runModal() == .OK, let url = panel.url {
            if revealExisting(url) { return }
            var analysis = WindowsEntryClassifier.classify(url)
            if analysis.kind == .portableExecutable { analysis.kind = .exeInstaller }
            if analysis.kind != .unsupported {
                pendingEntry = PendingEntrySheet(analysis: analysis)
            } else {
                alert = UserAlert(title: t(en: "Unsupported installer", es: "Instalador no compatible"),
                                  message: analysis.reason)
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
        steamShortcut: SteamShortcut?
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

        beginInstallation(effectiveName)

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
                let prefix = try prefixManager.sharedWindowsPrefix(runtimeID: runtime.id)
                try await backend.ensurePrefixReady(prefix, runtime: runtime) { cmd, stepName in
                    if stepName.hasPrefix("mono-") {
                        await MainActor.run { [weak self] in self?.installStage = .components }
                    }
                    let session = try tracker.launch(id: prefix.id, name: stepName, command: cmd)
                    return await session.waitForExit()
                }
                PrefixManager.ensureFontSmoothingDefaults(in: prefix)

                await MainActor.run { [weak self] in self?.installStage = .adding }
                var newApp = WindowsApp(
                    name: effectiveName,
                    kind: kind,
                    folder: folder,
                    executableRelativePath: executableRelativePath,
                    prefixID: prefix.id,
                    graphics: GraphicsSettings(profile: defaultProfile),
                    notes: L10n.t(en: "Added from folder", es: "Agregada desde carpeta", language: lang)
                )

                newApp.steamShortcut = steamShortcut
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
                    self.finishRegistration(addedApp, wantedShortcut: createMacShortcut)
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
                    self.installStage = nil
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
        preferShortcutName: Bool = true,
        installWithoutRegistration: Bool = false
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
        guard !isInstalling, !installWithoutRegistration || asInstaller else { return }

        beginInstallation(name)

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
                    let prefix = try prefixManager.sharedWindowsPrefix(runtimeID: runtime.id)
                    try await backend.ensurePrefixReady(prefix, runtime: runtime) { cmd, stepName in
                        if stepName.hasPrefix("mono-") {
                            await MainActor.run { [weak self] in self?.installStage = .components }
                        }
                        let session = try tracker.launch(id: prefix.id, name: stepName, command: cmd)
                        return await session.waitForExit()
                    }
                    PrefixManager.ensureFontSmoothingDefaults(in: prefix)

                    if installWithoutRegistration {
                        await MainActor.run { [weak self] in
                            self?.installerPrefix = prefix
                            self?.installStage = .installing
                        }
                        let command = try AppInstaller.setupCommand(
                            installer: url, prefix: prefix, runtime: runtime, backend: backend, appName: name
                        )
                        let session = try tracker.launch(id: UUID(), name: "setup-\(name)", command: command)
                        let state = await session.waitForExit()
                        guard state == .exited(code: 0) else {
                            throw BlackwineError.installFailed(state.summary)
                        }
                        await MainActor.run { [weak self] in
                            guard let self else { return }
                            self.isInstalling = false
                            self.installerPrefix = nil
                            self.installStage = nil
                            self.pendingEntry = nil
                            self.backgroundAppID = nil
                            self.backgroundResult = self.t(
                                en: "\(name) installer finished.",
                                es: "Terminó el instalador de \(name)."
                            )
                        }
                        return
                    }

                    let installation = try await AppInstaller.install(
                        prefix: prefix, installer: url, name: name, preferShortcutName: preferShortcutName,
                        graphics: GraphicsSettings(profile: defaultProfile), language: lang,
                        launch: {
                            let command = try AppInstaller.setupCommand(
                                installer: url, prefix: prefix, runtime: runtime, backend: backend, appName: name
                            )
                            return try tracker.launch(id: UUID(), name: "setup-\(name)", command: command)
                        },
                        progress: { [weak self] stage in
                            await MainActor.run { [weak self] in
                                self?.installerPrefix = prefix
                                self?.installStage = stage
                            }
                        },
                        prepareIcon: { newApp in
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
                        },
                        register: { [weak self] app in try self?.library.add(app) }
                    )
                    let addedApp = installation.app
                    let exeURL = addedApp.executableURL
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        self.autoStartedAppID = installation.autoStartedAppID
                        self.finishRegistration(addedApp, wantedShortcut: createMacShortcut)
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
                    let prefix = try prefixManager.sharedWindowsPrefix(runtimeID: runtime.id)
                    try await backend.ensurePrefixReady(prefix, runtime: runtime) { cmd, stepName in
                        if stepName.hasPrefix("mono-") {
                            await MainActor.run { [weak self] in self?.installStage = .components }
                        }
                        let session = try tracker.launch(id: prefix.id, name: stepName, command: cmd)
                        return await session.waitForExit()
                    }

                    await MainActor.run { [weak self] in self?.installStage = .adding }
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
                        self.section = .allApps
                        self.searchQuery = ""
                        self.selectedAppID = addedApp.id
                        self.lastInstalledApp = addedApp
                        self.isInstalling = false
                        self.installStage = nil
                        self.pendingEntry = nil
                        self.launch(addedApp)
                    }
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.isInstalling = false
                    self.installerPrefix = nil
                    self.installStage = nil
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
                let prefix = try prefixManager.sharedWindowsPrefix(runtimeID: runtime.id)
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

    func showInstaller() {
        guard isInstalling, let prefix = installerPrefix else { return }
        let active = PrefixProcessInspector.processes(inPrefix: prefix.path.path)
        for proc in active where !PrefixProcessInspector.isBackgroundService(proc) {
            if let owner = NSRunningApplication(processIdentifier: proc.pid), !owner.isTerminated {
                NSApplication.shared.yieldActivation(to: owner)
                if owner.activate(from: .current, options: []) { return }
            }
        }
        alert = UserAlert(title: t(en: "Installer window not found", es: "No encontramos la ventana del instalador"),
                          message: t(en: "Check the Dock or wait for the next step.", es: "Revisá el Dock o esperá el próximo paso."))
    }

    func installationReceipt(_ app: WindowsApp, wantedShortcut: Bool) -> String {
        if app.steamShortcut != nil {
            let linked = t(en: "\(app.name) added to Library and linked to Steam.", es: "Se agregó \(app.name) a Biblioteca y se vinculó con Steam.")
            return wantedShortcut && app.shortcutAppPath == nil
                ? linked + t(en: " Couldn't create the Mac shortcut.", es: " No se pudo crear el acceso de Mac.") : linked
        }
        if wantedShortcut && app.shortcutAppPath == nil {
            return t(en: "\(app.name) added. Couldn't create the Mac shortcut.",
                     es: "\(app.name) se agregó. No se pudo crear el acceso de Mac.")
        }
        if autoStartedAppID == app.id {
            return t(en: "\(app.name) installed. Its process has already started.",
                     es: "Se instaló \(app.name). El proceso ya se inició.")
        }
        return t(en: "\(app.name) added to Library", es: "Se agregó \(app.name) a Biblioteca")
    }

    private func finishRegistration(_ app: WindowsApp, wantedShortcut: Bool) {
        apps = library.apps
        isInstalling = false
        installerPrefix = nil
        installStage = nil
        if pendingEntry == nil && pendingExistingEntry == nil {
            backgroundAppID = app.id
            backgroundResult = installationReceipt(app, wantedShortcut: wantedShortcut)
        } else {
            section = .allApps
            searchQuery = ""
            selectedAppID = app.id
            lastInstalledApp = app
        }
    }

    // MARK: - Launch, Stop, Shortcuts, Removal

    private func watchWindow(for app: WindowsApp, prefix: String) {
        let id = app.id
        let expected = app.isSteamClient ? "steamwebhelper.exe" : app.executableURL.lastPathComponent.lowercased()
        windowChecks[id]?.cancel()
        steamOpenings[id] = .waiting
        windowChecks[id] = Task { [weak self] in
            let start = ContinuousClock.now
            var check = SteamWindowCheck()
            while !Task.isCancelled {
                let window = await Task.detached(priority: .utility) {
                    SteamWindow.visibleID(inPrefix: prefix, executable: expected)
                }.value
                guard !Task.isCancelled, let self else { return }
                let phase = check.observe(window, elapsed: start.duration(to: .now))
                if self.steamOpenings[id] != phase { self.steamOpenings[id] = phase }
                if phase == nil || phase == .unconfirmed {
                    self.windowChecks[id] = nil
                    return
                }
                try? await Task.sleep(for: .milliseconds(800))
            }
        }
    }

    private func finishOpening(_ id: UUID) {
        windowChecks.removeValue(forKey: id)?.cancel()
        steamOpenings[id] = nil
    }

    func openFromLibrary(_ app: WindowsApp) {
        if app.isSteamClient, app.prefixID != nil {
            section = .steam(app.id)
            return
        }
        if !isSystemReady && launchStates[app.id]?.isRunning != true {
            section = .settings
            return
        }
        launch(app)
    }

    func steamRequest(_ action: SteamLibrary.Action, client: WindowsApp) {
        let play = SteamPlay(clientID: client.id, action: action)
        if action == .shutdown && hasDelegatedGame(client.id) { return }
        guard steamGames[play] == nil, steamRequests[client.id] == nil,
              action == .shutdown || steamOpenings[client.id] == nil || steamOpenings[client.id] == .unconfirmed else {
            showToast(t(en: "Waiting for Steam…", es: "Esperando a Steam…"))
            return
        }
        guard client.isSteamClient,
              let prefixID = client.prefixID, let prefix = prefixManager.prefix(id: prefixID),
              let runtime, let current = library.app(id: client.id), current == client,
              let source = SteamLibrary(client: client, prefix: prefix, storageRoot: prefixManager.storageRoot) else {
            alert = UserAlert(title: t(en: "Steam unavailable", es: "Steam no está disponible"),
                              message: t(en: "Check the local Steam installation.", es: "Revisá la instalación local de Steam."))
            return
        }
        if action == .showClient && launchStates[client.id]?.isRunning != true {
            launch(client)
            return
        }
        let backend = self.backend
        let level = settings.logLevel
        #if STEAM_LAB
        let mode = steamLabMode
        #endif
        steamRequests[client.id] = action
        Task { [weak self] in
            defer { self?.steamRequests[client.id] = nil }
            do {
                if action == .shutdown {
                    try await source.shutdownIfIdle(backend: backend, runtime: runtime, logLevel: level)
                    return
                }
                let events = SteamGameEvents(source: source, action: action)
                let (result, target, alreadyActive) = try await Task.detached(priority: .userInitiated) {
                    #if STEAM_LAB
                    var command = try source.command(for: action, backend: backend, runtime: runtime, logLevel: level)
                    mode.apply(to: &command, app: client, extraFiles: [])
                    #else
                    let command = try source.command(for: action, backend: backend, runtime: runtime, logLevel: level)
                    #endif
                    let target = source.gameTarget(for: action)
                    let candidates = target?.candidates()
                    if target != nil && candidates == nil {
                        throw BlackwineError.launchFailed(L10n.t(en: "Could not check running games. Try again.",
                                                                  es: "No se pudieron comprobar los juegos activos. Reintentá."))
                    }
                    let active = candidates?.isEmpty == false
                    let result = active ? LaunchState.exited(code: 0) : try await SteamLibrary.send(command)
                    return (result, target, active)
                }.value
                guard let self else { return }
                guard result == .exited(code: 0) else { throw BlackwineError.launchFailed(result.summary) }
                switch action {
                case .install:
                    self.showToast(self.t(en: "Confirm the installation in Steam.", es: "Confirmá la instalación en Steam."))
                case .play, .shortcut:
                    self.watchGame(play, target: target, events: events)
                    if alreadyActive {
                        self.showToast(self.t(en: "Game process already active", es: "El proceso del juego ya está activo"))
                    }
                    if case .shortcut(let link) = action {
                        if var game = self.apps.first(where: { $0.steamShortcut == link }) {
                            game.lastOpened = Date()
                            self.updateApp(game)
                        }
                    }
                case .showClient, .downloads, .shutdown: break
                }
            } catch {
                guard let self else { return }
                let title = action == .shutdown
                    ? self.t(en: "Could not quit Steam", es: "No se pudo cerrar Steam")
                    : self.t(en: "Could not contact Steam", es: "No se pudo abrir Steam")
                self.alert = UserAlert(title: title,
                                       message: error.localizedDescription)
            }
        }
    }

    func launch(_ app: WindowsApp, extraFiles: [URL] = []) {
        if steamRequests[app.id] == .shutdown {
            showToast(t(en: "Closing Steam…", es: "Cerrando Steam…"))
            return
        }
        if extraFiles.isEmpty, app.detectedStore == .steam, let play = steamPlay(for: app),
           let client = library.app(id: play.clientID) {
            steamRequest(play.action, client: client)
            return
        }
        if let shortcut = (library.app(id: app.id) ?? app).steamShortcut {
            guard extraFiles.isEmpty, let client = library.app(id: shortcut.clientID) else {
                alert = UserAlert(title: t(en: "Cannot open with Steam", es: "No se pudo abrir con Steam"),
                                  message: (extraFiles.isEmpty ? SteamShortcut.Issue.unavailable : .extraFiles).localizedDescription)
                return
            }
            steamRequest(.shortcut(shortcut), client: client)
            return
        }
        guard let runtime else {
            alert = UserAlert(
                title: t(en: "BlackWine is not ready", es: "BlackWine no está listo"),
                message: t(en: "Check status in Settings.", es: "Revisá el estado en Ajustes.")
            )
            return
        }
        guard let prefix = try? prefixManager.launchPrefix(for: app, runtimeID: runtime.id) else {
            alert = UserAlert(
                title: t(en: "Could not open \(app.name)", es: "No se pudo abrir \(app.name)"),
                message: t(en: "Installation files are missing.", es: "Faltan archivos de la instalación.")
            )
            return
        }

        if extraFiles.isEmpty && (tracker.session(for: app.id)?.state.isRunning == true || launchStates[app.id]?.isRunning == true) {
            if let opening = steamOpenings[app.id] {
                if opening == .unconfirmed {
                    watchWindow(for: app, prefix: prefix.path.path)
                }
                showToast(t(en: "Waiting for \(app.name)…", es: "Esperando la ventana de \(app.name)…"))
                return
            }
            if !preparingApps.contains(app.id) { activateRunningApp(app, prefix: prefix) }
            return
        }

        preparingApps.insert(app.id)
        if app.isSteamClient && extraFiles.isEmpty {
            steamOpenings[app.id] = .preparing
        }
        #if STEAM_LAB
        let selectedMode = steamLabMode
        #endif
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
        let sessionStore = self.sessionStore
        let aotService: FEXAOTService = self.aotService
        let telemetryClient = self.telemetryClient
        let enableAOT = settings.enableFEXAOT
        let logLevel = settings.logLevel
        let appsSnapshot = self.apps

        let sessionID = SessionStore.makeSessionID(for: app.name)
        let sessionPaths = sessionStore.artifactPaths(for: sessionID)
        let metricsURL = URL(fileURLWithPath: sessionPaths.metricsPath)
        let sessionLogURL = URL(fileURLWithPath: sessionPaths.logPath)

        Task.detached(priority: .userInitiated) { [weak self] in
            await aotService.cancelIfRunning()
            let monitor = SessionMonitor()
            let sessionStartedAt = Date()
            var recordedSession = false
            do {
                try? FileManager.default.createDirectory(
                    at: URL(fileURLWithPath: sessionPaths.sessionDirectory, isDirectory: true),
                    withIntermediateDirectories: true
                )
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

                var cmd: LaunchCommand
                if let hostBundle = MacAppShortcutGenerator.ensureHostBundle(for: app),
                   let hostExec = MacAppShortcutGenerator.hostLaunchExecutable(for: hostBundle.appBundleURL) {
                    let hostEnv: [String: String] = [
                        "BLACKWINE_HOST_MANAGED": "1",
                        "BLACKWINE_METRICS_OUT": metricsURL.path,
                        "BLACKWINE_RUNTIME": runtime.root.path,
                    ]
                    cmd = LaunchCommand(
                        executable: hostExec,
                        arguments: ["--host-launch", app.id.uuidString] + extraFiles.map(\.path),
                        environment: hostEnv,
                        workingDirectory: WineBackend.resolvedWorkingDirectory(for: app),
                        // The host owns the game lifetime. Shared services can retain its pipes.
                        waitsForChildProcesses: false,
                        notes: directCmd.notes
                    )
                } else {
                    cmd = directCmd
                }
                #if STEAM_LAB
                selectedMode.apply(to: &cmd, app: app, extraFiles: extraFiles)
                #endif

                _ = try? sessionStore.beginSession(
                    sessionID: sessionID,
                    origin: .gui,
                    app: app,
                    peArch: peArch,
                    prefix: prefix,
                    runtime: runtime,
                    command: directCmd,
                    logLevel: logLevel,
                    existingLogURL: sessionLogURL,
                    startedAt: sessionStartedAt
                )
                recordedSession = true

                let prefixPath = prefix.path.path
                let sampler = Task.detached(priority: .utility) {
                    while !Task.isCancelled {
                        let processes = PrefixProcessInspector.processes(inPrefix: prefixPath)
                        let residentBytes = PrefixResourceSampler.currentResidentBytes(for: processes)
                        let info = ProcessInfo.processInfo
                        let onBattery = MacConditions.isRunningOnBattery()
                        monitor.recordSample(
                            ramBytes: residentBytes,
                            thermal: info.thermalState,
                            lowPower: info.isLowPowerModeEnabled,
                            onBattery: onBattery
                        )
                        let interactive = processes
                            .filter { !PrefixProcessInspector.isBackgroundService($0) }
                            .map(\.programName)
                        sessionStore.appendSample(
                            SessionSample(
                                elapsedSec: max(0, Date().timeIntervalSince(sessionStartedAt)),
                                residentBytes: residentBytes,
                                thermalState: SessionTelemetryPayload.thermalStateName(info.thermalState),
                                lowPowerMode: info.isLowPowerModeEnabled,
                                onBattery: onBattery,
                                processCount: processes.count,
                                interactiveProcesses: interactive
                            ),
                            to: sessionID
                        )
                        try? await Task.sleep(for: .seconds(5))
                    }
                }
                monitor.attachSampler(sampler)

                let managedHost = cmd.environment["BLACKWINE_HOST_MANAGED"] == "1"
                let logBatcher = LogLineBatcher(
                    flushInterval: 0.2,
                    maxBufferedLines: 400,
                    deliveryQueue: .main
                ) { [weak self] batch in
                    MainActor.assumeIsolated {
                        self?.appendLogLines(batch, for: app.id)
                    }
                }
                _ = try tracker.launch(
                    id: app.id,
                    name: app.name,
                    command: cmd,
                    logFile: sessionLogURL,
                    onLines: { lines in
                        monitor.appendLogs(lines.map(\.text))
                        logBatcher.append(contentsOf: lines)
                    },
                    onSessionState: { [weak self] newState, requestedStop in
                        if !newState.isRunning {
                            logBatcher.finish()
                        }
                        if case .running(let pid) = newState, pid > 0 {
                            sessionStore.updatePID(pid, for: sessionID)
                        }
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.preparingApps.remove(app.id)
                            self.launchStates[app.id] = newState
                            if !newState.isRunning {
                                self.clientWatches.removeValue(forKey: app.id)?.cancel()
                                self.finishOpening(app.id)
                            } else if self.steamOpenings[app.id] == .preparing {
                                self.watchClient(app, prefix: prefix)
                                self.watchWindow(for: app, prefix: prefixPath)
                            }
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
                                let snap = monitor.snapshot()
                                let (analysis, acceptedTerms) = await MainActor.run { [weak self] () -> (CrashAnalysis, Int) in
                                    let lang = self?.resolvedLanguage ?? .en
                                    let analysis = CrashAnalyzer.analyze(
                                        logText: snap.logText,
                                        launchState: newState,
                                        stopWasRequested: requestedStop,
                                        managedHost: managedHost,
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
                                                self.supportFeedback = false
                                                self.supportNudgeAppName = app.name
                                                self.settings.lastSupportPromptAt = Date()
                                            }
                                            try? self.settingsStore.save(self.settings)
                                        }
                                    }
                                    self.refreshSystemChecks()
                                    return (analysis, self.settings.acceptedTermsVersion)
                                }

                                _ = try? sessionStore.finishSession(
                                    sessionID: sessionID,
                                    launchState: newState,
                                    stopRequested: requestedStop,
                                    peakRamBytes: snap.peakRamBytes,
                                    thermalPeak: snap.worstThermal,
                                    lowPowerMode: snap.anyLowPower,
                                    onBattery: snap.everOnBattery,
                                    metrics: metrics,
                                    signals: SessionRawSignals(
                                        outcomeCategory: analysis.outcome.rawValue,
                                        exceptionCode: analysis.exceptionCode,
                                        missingModule: analysis.missingModule,
                                        crashSignature: analysis.signatureHash
                                    )
                                )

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
                if recordedSession {
                    _ = try? sessionStore.finishSession(
                        sessionID: sessionID,
                        launchState: .failed(error.localizedDescription),
                        stopRequested: false
                    )
                }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    let failedState = LaunchState.failed(error.localizedDescription)
                    self.finishOpening(app.id)
                    self.preparingApps.remove(app.id)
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

    private func appendLogLines(_ batch: [LogLine], for appID: UUID) {
        guard !batch.isEmpty else { return }
        var list = logsByApp[appID, default: []]
        if batch.count >= 400 {
            list = Array(batch.suffix(400))
        } else {
            list.append(contentsOf: batch)
            if list.count > 400 {
                list.removeFirst(list.count - 400)
            }
        }
        logsByApp[appID] = list
    }

    func stop(_ app: WindowsApp) {
        guard !sendingSteamShortcut(for: app), !hasDelegatedGame(app.id) else { return }
        guard let runtime,
              let prefix = try? prefixManager.launchPrefix(for: app, runtimeID: runtime.id) else {
            _ = tracker.stop(id: app.id)
            return
        }
        let siblings = Self.activeAppIDs(in: prefix.id, excluding: app.id, apps: apps, tracker: tracker)
        guard let session = tracker.session(for: app.id), session.state.isRunning else { return }
        let backend = self.backend
        let tracker = self.tracker
        Task.detached(priority: .userInitiated) {
            if session.command.environment["BLACKWINE_HOST_MANAGED"] == "1" {
                // The host owns cancellation and the shutdown reply. Do not race it with wineboot.
                _ = session.stop(grace: 8)
            } else if prefix.sharedWindows == true || !siblings.isEmpty {
                Self.stopSharedSession(session, app: app, prefix: prefix)
            } else {
                Self.stopPrefixGracefully(prefix: prefix, runtime: runtime, backend: backend, tracker: tracker, appIDs: [app.id])
            }
        }
    }

    nonisolated private static func stopSharedSession(_ session: LaunchSession, app: WindowsApp, prefix: WinePrefix) {
        let path = prefix.path.path
        let owned = PrefixProcessInspector.appProcesses(
            executable: app.executableURL, rootPID: session.processIdentifier, inPrefix: path
        )
        _ = session.stop(grace: 2)
        PrefixProcessInspector.terminateProcesses(pids: Set(owned.map(\.pid)), inPrefix: path)
    }

    func prepareForTermination() async {
        guard tracker.hasActiveSessions, let runtime else { return }
        let backend = self.backend
        let tracker = self.tracker
        let activeIDs = tracker.activeSessionIDs
        let appsByID = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        var prefixesToStop: [UUID: (prefix: WinePrefix, appIDs: [UUID])] = [:]
        var individual: [(LaunchSession, WindowsApp, WinePrefix)] = []

        for id in activeIDs {
            if hasDelegatedGame(id) { continue }
            if let app = appsByID[id],
               let prefix = try? prefixManager.launchPrefix(for: app, runtimeID: runtime.id) {
                if let session = tracker.session(for: id),
                   prefix.sharedWindows == true || session.command.environment["BLACKWINE_HOST_MANAGED"] == "1" {
                    individual.append((session, app, prefix))
                    continue
                }
                var entry = prefixesToStop[prefix.id] ?? (prefix: prefix, appIDs: [])
                entry.appIDs.append(id)
                prefixesToStop[prefix.id] = entry
            } else {
                _ = tracker.stop(id: id)
            }
        }

        let targets = Array(prefixesToStop.values)
        let sessions = individual
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let group = DispatchGroup()
                for (session, app, prefix) in sessions {
                    DispatchQueue.global(qos: .userInitiated).async(group: group) {
                        if session.command.environment["BLACKWINE_HOST_MANAGED"] == "1" {
                            _ = session.stop(grace: 8)
                            session.waitUntilExit(timeout: 4.5)
                        } else {
                            Self.stopSharedSession(session, app: app, prefix: prefix)
                        }
                    }
                }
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
        let procs = PrefixProcessInspector.appProcesses(
            executable: app.executableURL, rootPID: tracker.session(for: app.id)?.processIdentifier, inPrefix: prefixPath
        )
        WineWindowActivation(processes: procs).activate(inPrefix: prefixPath)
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
        for id in appIDs { tracker.session(for: id)?.requestStop() }
        let prefixPath = prefix.path.path
        if !PrefixProcessInspector.processes(inPrefix: prefixPath).isEmpty {
            let endSession = LaunchSession(command: backend.endSessionCommand(prefix: prefix, runtime: runtime))
            try? endSession.start()
            endSession.waitUntilExit(timeout: min(graceTimeout, 3.5))
        }

        var stillRunning = false
        for id in appIDs where tracker.session(for: id)?.state.isRunning == true {
            stillRunning = true
            _ = tracker.stop(id: id, grace: 4.5)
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

    func canTrashEnvironment(_ app: WindowsApp) -> Bool {
        guard let id = app.prefixID, let prefix = prefixManager.prefix(id: id) else { return false }
        return AppLibrary.canTrashEnvironment(of: app, prefix: prefix, root: prefixManager.storageRoot,
                                              entries: allVisibleApps)
    }

    func removeEntry(_ app: WindowsApp, includingEnvironment: Bool) {
        guard let current = library.app(id: app.id), current == app, current.detectedStore == nil,
              library.apps.filter({ $0.id == app.id }).count == 1,
              selectedApp?.id == app.id, !isInstalling, !linkingSteam,
              launchStates[app.id]?.isRunning != true, !sendingSteamShortcut(for: app),
              !hasDelegatedGame(app.id), !tracker.activeSessionIDs.contains(app.id),
              !apps.contains(where: { $0.steamShortcut?.clientID == app.id }) else {
            alert = UserAlert(title: t(en: "Cannot remove yet", es: "Todavía no se puede quitar"),
                              message: t(en: "Check the selection, active tasks and games linked to this client.",
                                         es: "Revisá la selección, las tareas activas y los juegos vinculados a este cliente."))
            return
        }
        if includingEnvironment {
            guard canTrashEnvironment(app), let id = app.prefixID, let prefix = prefixManager.prefix(id: id),
                  PrefixProcessInspector.isIdle(inPrefix: prefix.path.path) else {
                alert = UserAlert(title: t(en: "Environment in use", es: "Entorno en uso"),
                                  message: t(en: "Close its apps first. Shared environments are protected.",
                                             es: "Cerrá primero sus apps. Los entornos compartidos están protegidos."))
                return
            }
        }
        do { try library.remove(id: app.id) }
        catch {
            alert = UserAlert(title: t(en: "Nothing was removed", es: "No se quitó nada"), message: error.localizedDescription)
            return
        }
        apps = library.apps
        lastCrashByApp[app.id] = nil
        selectedAppID = nil
        do {
            if let url = app.shortcutAppPath, FileManager.default.fileExists(atPath: url.path),
               url.deletingLastPathComponent().resolvingSymlinksInPath().path == AppSettings.shortcutsDirectory.resolvingSymlinksInPath().path,
               MacAppShortcutGenerator.belongsToEntry(url, id: app.id),
               !apps.contains(where: { $0.shortcutAppPath == url }) {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }
            if includingEnvironment, let id = app.prefixID { try prefixManager.trashPrefix(id: id) }
            showToast(t(en: "\(app.name) removed from Library", es: "Se quitó \(app.name) de Biblioteca"))
        } catch {
            alert = UserAlert(title: t(en: "Removed from Library. Cleanup incomplete.",
                                       es: "Se quitó de Biblioteca. Quedaron archivos sin mover."), message: error.localizedDescription)
        }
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
        #if STEAM_LAB
        showToast(t(en: "Unavailable in Steam Lab", es: "No disponible en Steam Lab"))
        #else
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
        #endif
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
