// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import BlackwineCore
import Foundation

private final class HostLogBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(contentsOf texts: [String]) {
        guard !texts.isEmpty else { return }
        lock.withLock {
            if texts.count >= 400 {
                lines = Array(texts.suffix(400))
            } else {
                lines.append(contentsOf: texts)
                if lines.count > 400 {
                    lines.removeFirst(lines.count - 400)
                }
            }
        }
    }

    func joined() -> String {
        lock.withLock { lines.joined(separator: "\n") }
    }
}

private final class HostLaunchBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _app: WindowsApp?
    private var _session: LaunchSession?
    private var _prefix: WinePrefix?
    private var _runtime: WineRuntime?
    private var _backend: WineBackend?
    private var _stopRequested = false

    func start(app: WindowsApp, session: LaunchSession, prefix: WinePrefix, runtime: WineRuntime, backend: WineBackend) throws {
        try lock.withLock {
            guard !_stopRequested else { throw CancellationError() }
            try session.start()
            _app = app
            _session = session
            _prefix = prefix
            _runtime = runtime
            _backend = backend
        }
    }

    func markStopRequested() {
        lock.withLock { _stopRequested = true }
    }

    var isStopRequested: Bool {
        lock.withLock { _stopRequested }
    }

    func snapshot() -> (app: WindowsApp?, session: LaunchSession?, prefix: WinePrefix?, runtime: WineRuntime?, backend: WineBackend?) {
        lock.withLock { (_app, _session, _prefix, _runtime, _backend) }
    }
}

@MainActor
private final class BlackwineHostDelegate: NSObject, NSApplicationDelegate {
    let appID: UUID
    let displayName: String
    let isManaged: Bool
    var pendingFiles: [URL]
    var exitCodeToReturn: Int32 = 0

    private let launchBox = HostLaunchBox()
    private var hasStartedWine = false
    private var hasSeenWineWindow = false
    private var hasWineExited = false
    private var isTerminating = false
    private var lastDeactivatedBundleID: String?
    private var loadingPanel: NSPanel?
    private var loadingWatchTimer: Timer?
    private var termSource: DispatchSourceSignal?
    private var intSource: DispatchSourceSignal?

    init(appID: UUID, displayName: String, isManaged: Bool, initialFiles: [URL]) {
        self.appID = appID
        self.displayName = displayName
        self.isManaged = isManaged
        self.pendingFiles = initialFiles
        super.init()
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        if !hasStartedWine {
            pendingFiles.append(contentsOf: files)
        } else {
            activateWineProcess()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installSignalHandlers()

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            Task { @MainActor [weak self] in
                self?.lastDeactivatedBundleID = bundleID
            }
        }

        // Defer one runloop turn so Finder/LaunchServices open-file AppleEvents arrive first.
        DispatchQueue.main.async { [weak self] in
            self?.startTargetIfNeeded()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        activateWineProcess(showLoadingIfUnavailable: true)
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard !hasWineExited, !isTerminating else { return }
        if !hasStartedWine {
            showLoadingPanel()
            return
        }
        if lastDeactivatedBundleID != "io.blackwine.loader" {
            activateWineProcess(showLoadingIfUnavailable: !hasSeenWineWindow)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        dismissLoadingPanel()
        if hasWineExited {
            return .terminateNow
        }
        if isTerminating {
            return .terminateLater
        }
        isTerminating = true
        launchBox.markStopRequested()
        let snap = launchBox.snapshot()
        let hostPID = ProcessInfo.processInfo.processIdentifier
        Task { @MainActor [weak self] in
            await Task.detached(priority: .userInitiated) {
                guard let app = snap.app, let prefix = snap.prefix, let session = snap.session,
                      let backend = snap.backend, let runtime = snap.runtime else { return }
                let path = prefix.path.path
                let owned = PrefixProcessInspector.appProcesses(executable: app.executableURL, rootPID: hostPID, inPrefix: path)
                let pids = Set(owned.map(\.pid))
                let exclusive = prefix.sharedWindows != true &&
                    !PrefixProcessInspector.hasOtherInteractiveProcess(inPrefix: path, excludingPIDs: pids)
                if exclusive && !pids.isEmpty {
                    let end = LaunchSession(command: backend.endSessionCommand(prefix: prefix, runtime: runtime))
                    try? end.start()
                    end.waitUntilExit(timeout: 2)
                } else {
                    // Ask just this application's windows to quit. Wineboot would also
                    // send WM_ENDSESSION to unrelated games in the shared prefix.
                    for proc in owned where !PrefixProcessInspector.isBackgroundService(proc) {
                        NSRunningApplication(processIdentifier: proc.pid)?.terminate()
                    }
                    if !pids.isEmpty { session.waitUntilExit(timeout: 1) }
                }
                // Keep the original children even if start.exe exits and they are reparented.
                let remaining = PrefixProcessInspector.appProcesses(
                    executable: app.executableURL, rootPID: hostPID, inPrefix: path, tracking: pids
                )
                PrefixProcessInspector.terminateProcesses(pids: Set(remaining.map(\.pid)), inPrefix: path, grace: 1)
                _ = session.stop(grace: 1)
                if exclusive { backend.cleanupOrphanedPrefixProcessesIfIdle(prefix: prefix, runtime: runtime) }
            }.value
            self?.hasWineExited = true
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func installSignalHandlers() {
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)

        // AppKit runs a nested loop while waiting for .terminateLater. Entering
        // it from a main-queue block prevents our MainActor cleanup from running.
        // Return from the dispatch source before asking AppKit to terminate.
        let quit: @Sendable () -> Void = {
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated { NSApplication.shared.terminate(nil) }
            }
        }
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler(handler: quit)
        term.resume()
        termSource = term

        let intr = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        intr.setEventHandler { [weak self] in
            self?.exitCodeToReturn = 130
            quit()
        }
        intr.resume()
        intSource = intr
    }

    private func startTargetIfNeeded() {
        guard !hasStartedWine, !isTerminating else { return }
        hasStartedWine = true
        if isManaged && loadingPanel == nil { showLoadingPanel() }

        let appID = self.appID
        let isManaged = self.isManaged
        let extraFiles = self.pendingFiles
        self.pendingFiles.removeAll()
        let hostPID = ProcessInfo.processInfo.processIdentifier
        let managedMetricsPath = ProcessInfo.processInfo.environment["BLACKWINE_METRICS_OUT"]

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let support = AppSettings.supportDirectory
            let settings = JSONFileStore<AppSettings>(fileURL: support.appendingPathComponent("settings.json"))
                .load(default: AppSettings())
            L10n.setPreference(settings.language)
            let library = AppLibrary(fileURL: support.appendingPathComponent("library.json"))
            let prefixManager = PrefixManager(storageRoot: support)
            let backend = WineBackend(customRuntimeRoot: settings.customRuntimePath, enableFEXAOT: settings.enableFEXAOT)

            guard let app = library.app(id: appID),
                  let runtime = backend.discoverRuntime(probeVersion: false) else {
                await MainActor.run {
                    self.finishAndQuit(code: 1)
                }
                return
            }

            if let shortcut = app.steamShortcut {
                let code = try? shortcut.launchHeadless(library: library, prefixes: prefixManager, backend: backend,
                                                        runtime: runtime, logLevel: settings.logLevel, extraFiles: extraFiles)
                await MainActor.run { self.finishAndQuit(code: code ?? 1) }
                return
            }
            guard let prefix = try? prefixManager.launchPrefix(for: app, runtimeID: runtime.id) else {
                await MainActor.run {
                    self.finishAndQuit(code: 1)
                }
                return
            }

            if !isManaged {
                if !prefix.isInitialized() || prefix.needsRuntimeUpdate(for: runtime),
                   let initCmd = try? backend.initializePrefixCommand(prefix: prefix, runtime: runtime) {
                    let initSession = LaunchSession(command: initCmd)
                    try? initSession.start()
                    initSession.waitUntilExit(timeout: 300)
                    prefix.waitUntilInitialized()
                }
                if prefix.isInitialized(), !prefix.hasWineMonoSupport(),
                   let monoCmd = backend.installWineMonoSupportCommand(prefix: prefix, runtime: runtime) {
                    let monoSession = LaunchSession(command: monoCmd)
                    try? monoSession.start()
                    monoSession.waitUntilExit(timeout: 120)
                }
                PrefixManager.clearStaleCrashMarkers(in: prefix)
                PrefixManager.ensureFontSmoothingDefaults(in: prefix)
            }

            let sessionStore = SessionStore(supportDirectory: support)
            let hostSessionID: String?
            let metricsURL: URL
            let hostLogURL: URL?
            if let managedMetricsPath, !managedMetricsPath.isEmpty {
                hostSessionID = nil
                metricsURL = URL(fileURLWithPath: managedMetricsPath)
                hostLogURL = nil
            } else {
                let id = SessionStore.makeSessionID(for: app.name)
                let paths = sessionStore.artifactPaths(for: id)
                try? FileManager.default.createDirectory(
                    at: URL(fileURLWithPath: paths.sessionDirectory, isDirectory: true),
                    withIntermediateDirectories: true
                )
                hostSessionID = id
                metricsURL = URL(fileURLWithPath: paths.metricsPath)
                hostLogURL = URL(fileURLWithPath: paths.logPath)
            }

            guard let cmd = try? backend.launchCommand(
                for: app,
                extraFileArguments: extraFiles,
                prefix: prefix,
                runtime: runtime,
                logLevel: settings.logLevel,
                metricsOutputURL: metricsURL,
                hostPID: hostPID
            ) else {
                await MainActor.run {
                    self.finishAndQuit(code: 1)
                }
                return
            }

            let startedAt = Date()
            let peArch = (try? PEInspector.inspect(app.executableURL).machine.rawValue) ?? "unknown"
            if let hostSessionID {
                _ = try? sessionStore.beginSession(
                    sessionID: hostSessionID,
                    origin: .hostShortcut,
                    app: app,
                    peArch: peArch,
                    prefix: prefix,
                    runtime: runtime,
                    command: cmd,
                    logLevel: settings.logLevel,
                    pid: hostPID,
                    existingLogURL: hostLogURL,
                    startedAt: startedAt
                )
            }

            let logBuffer = HostLogBuffer()
            let standardErrorLock = NSLock()
            let session = LaunchSession(command: cmd, logFile: hostLogURL)
            session.onLines = { lines in
                if isManaged {
                    var stdoutText = ""
                    var stderrText = ""
                    for line in lines {
                        switch line.stream {
                        case .stdout:
                            stdoutText += line.text
                            stdoutText += "\n"
                        case .stderr, .blackwine:
                            stderrText += line.text
                            stderrText += "\n"
                        }
                    }
                    if !stdoutText.isEmpty {
                        try? FileHandle.standardOutput.write(contentsOf: Data(stdoutText.utf8))
                    }
                    if !stderrText.isEmpty {
                        let stderrData = Data(stderrText.utf8)
                        standardErrorLock.withLock {
                            try? FileHandle.standardError.write(contentsOf: stderrData)
                        }
                    }
                } else {
                    logBuffer.append(contentsOf: lines.map(\.text))
                }
            }

            do {
                try self.launchBox.start(app: app, session: session, prefix: prefix, runtime: runtime, backend: backend)
            } catch {
                if let hostSessionID {
                    _ = try? sessionStore.finishSession(
                        sessionID: hostSessionID,
                        launchState: .failed(error.localizedDescription),
                        stopRequested: false
                    )
                }
                await MainActor.run {
                    self.finishAndQuit(code: 1)
                }
                return
            }

            let sampleTask: Task<Void, Never>? = hostSessionID.map { id in
                let prefixPath = prefix.path.path
                return Task.detached(priority: .utility) {
                    while !Task.isCancelled {
                        let processes = PrefixProcessInspector.processes(inPrefix: prefixPath)
                        let residentBytes = PrefixResourceSampler.currentResidentBytes(for: processes)
                        let info = ProcessInfo.processInfo
                        sessionStore.appendSample(
                            SessionSample(
                                elapsedSec: max(0, Date().timeIntervalSince(startedAt)),
                                residentBytes: residentBytes,
                                thermalState: SessionTelemetryPayload.thermalStateName(info.thermalState),
                                lowPowerMode: info.isLowPowerModeEnabled,
                                onBattery: MacConditions.isRunningOnBattery(),
                                processCount: processes.count,
                                interactiveProcesses: processes
                                    .filter { !PrefixProcessInspector.isBackgroundService($0) }
                                    .map(\.programName)
                            ),
                            to: id
                        )
                        try? await Task.sleep(for: .seconds(5))
                    }
                }
            }

            let clientWatch = Task {
                guard !isManaged, app.isSteamClient,
                      let source = SteamLibrary(client: app, prefix: prefix, storageRoot: support) else { return }
                var events = SteamGameEvents(source: source, action: .showClient)
                try await events.waitForLastExit()
                try Task.checkCancellation()
                try await source.shutdownIfIdle(backend: backend, runtime: runtime, logLevel: settings.logLevel)
            }
            var finalState = await session.waitForExit()
            clientWatch.cancel()

            // Single-instance or self-respawning launchers (e.g. Qt/CEF game launchers minimized to tray)
            // may hand off to an already-running or respawned process and exit their first `start.exe`
            // immediately. Keep the host alive while that app's executable (or its children) stays active
            // in the prefix so BlackWine keeps tracking it and detects the real close cleanly.
            if !self.launchBox.isStopRequested, !app.isSteamClient {
                var tracked = Set<Int32>()
                while !self.launchBox.isStopRequested {
                    let current = PrefixProcessInspector.appProcesses(
                        executable: app.executableURL, rootPID: nil, inPrefix: prefix.path.path, tracking: tracked
                    )
                    if current.isEmpty {
                        if !tracked.isEmpty { finalState = .exited(code: 0) }
                        break
                    }
                    tracked = Set(current.map(\.pid))
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            sampleTask?.cancel()
            if self.launchBox.isStopRequested {
                if let hostSessionID {
                    _ = try? sessionStore.finishSession(
                        sessionID: hostSessionID, launchState: finalState, stopRequested: true
                    )
                }
                return
            }
            let peakRam = PrefixResourceSampler.currentResidentBytes(inPrefix: prefix.path.path)

            if !isManaged {
                backend.cleanupOrphanedPrefixProcessesIfIdle(prefix: prefix, runtime: runtime)

                let metrics = MullionMetricsSnapshot.load(from: metricsURL)
                let analysis = CrashAnalyzer.analyze(
                    logText: logBuffer.joined(),
                    launchState: finalState,
                    stopWasRequested: session.stopWasRequested,
                    language: L10n.current
                )
                let info = ProcessInfo.processInfo
                if let hostSessionID {
                    _ = try? sessionStore.finishSession(
                        sessionID: hostSessionID,
                        launchState: finalState,
                        stopRequested: session.stopWasRequested,
                        peakRamBytes: peakRam,
                        thermalPeak: info.thermalState,
                        lowPowerMode: info.isLowPowerModeEnabled,
                        onBattery: MacConditions.isRunningOnBattery(),
                        metrics: metrics,
                        signals: SessionRawSignals(
                            outcomeCategory: analysis.outcome.rawValue,
                            exceptionCode: analysis.exceptionCode,
                            missingModule: analysis.missingModule,
                            crashSignature: analysis.signatureHash
                        )
                    )
                }

                if settings.acceptedTermsVersion >= TermsOfUse.currentVersion,
                   TelemetryClient.configuredEndpoint() != nil {
                    let payload = SessionTelemetryPayload.build(
                        app: app,
                        peArch: peArch,
                        durationSec: max(0, Date().timeIntervalSince(startedAt)),
                        launchState: finalState,
                        analysis: analysis,
                        metrics: metrics,
                        peakRamBytes: peakRam,
                        thermalPeak: info.thermalState,
                        lowPowerMode: info.isLowPowerModeEnabled,
                        pluggedIn: !MacConditions.isRunningOnBattery()
                    )
                    let client = TelemetryClient()
                    await withTaskGroup(of: Void.self) { group in
                        group.addTask {
                            await client.enqueueAndFlush(payload)
                        }
                        group.addTask {
                            try? await Task.sleep(for: .seconds(4))
                        }
                        await group.next()
                        group.cancelAll()
                    }
                }

                if settings.enableFEXAOT, let compiler = FEXAOTService.locateOfflineCompiler(in: runtime) {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/usr/bin/nice")
                    proc.arguments = ["-n", "15", runtime.wineBinary.path, compiler.path, "process-all"]
                    var env = ProcessInfo.processInfo.environment
                    env.merge(FEXAOTService.environment()) { _, new in new }
                    env["WINEPREFIX"] = prefix.path.path
                    env["WINEDEBUG"] = "-all"
                    if runtime.hasMSync { env["WINEMSYNC"] = "1" }
                    proc.environment = env
                    proc.standardOutput = FileHandle.nullDevice
                    proc.standardError = FileHandle.nullDevice
                    try? proc.run()
                }
            }

            let exitCode: Int32
            switch finalState {
            case .exited(let code):
                exitCode = code
            case .terminatedBySignal(let sig):
                exitCode = 128 + sig
            case .failed:
                exitCode = 1
            case .idle, .running:
                exitCode = 0
            }

            await MainActor.run {
                self.finishAndQuit(code: exitCode)
            }
        }
    }

    private func finishAndQuit(code: Int32) {
        dismissLoadingPanel()
        // The termination task owns the reply until child cleanup has completed.
        guard !isTerminating else { return }
        hasWineExited = true
        exitCodeToReturn = code
        NSApplication.shared.terminate(nil)
    }

    private func showLoadingPanel() {
        guard !hasWineExited, !isTerminating else { return }
        if let panel = loadingPanel {
            panel.makeKeyAndOrderFront(nil)
            return
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 112),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior.insert(.moveToActiveSpace)
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.center()

        let content = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        spinner.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: L10n.t(
            en: "Opening \(displayName)…",
            es: "Abriendo \(displayName)…",
            language: L10n.current
        ))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.textColor = .labelColor
        title.lineBreakMode = .byTruncatingTail
        title.translatesAutoresizingMaskIntoConstraints = false

        let subtitle = NSTextField(labelWithString: L10n.t(
            en: "Preparing runtime and loading files from disk.",
            es: "Preparando el entorno y cargando archivos del disco.",
            language: L10n.current
        ))
        subtitle.font = .systemFont(ofSize: 11)
        subtitle.textColor = .secondaryLabelColor
        subtitle.translatesAutoresizingMaskIntoConstraints = false

        let cancelButton = NSButton(
            title: L10n.t(en: "Cancel", es: "Cancelar", language: L10n.current),
            target: self,
            action: #selector(cancelLoadingFromPanel)
        )
        cancelButton.bezelStyle = .rounded
        cancelButton.controlSize = .small
        cancelButton.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(spinner)
        content.addSubview(title)
        content.addSubview(subtitle)
        content.addSubview(cancelButton)

        NSLayoutConstraint.activate([
            spinner.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            spinner.topAnchor.constraint(equalTo: content.topAnchor, constant: 28),
            title.leadingAnchor.constraint(equalTo: spinner.trailingAnchor, constant: 10),
            title.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -20),
            title.centerYAnchor.constraint(equalTo: spinner.centerYAnchor),
            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            subtitle.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -20),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            cancelButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            cancelButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
        ])

        panel.contentView = content
        loadingPanel = panel
        panel.makeKeyAndOrderFront(nil)

        loadingWatchTimer?.invalidate()
        loadingWatchTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollForWineWindow()
            }
        }
    }

    @objc private func cancelLoadingFromPanel() {
        NSApplication.shared.terminate(nil)
    }

    private func dismissLoadingPanel() {
        loadingWatchTimer?.invalidate()
        loadingWatchTimer = nil
        loadingPanel?.orderOut(nil)
        loadingPanel?.close()
        loadingPanel = nil
    }

    private func pollForWineWindow() {
        guard !hasWineExited, !isTerminating, loadingPanel?.isVisible == true else {
            dismissLoadingPanel()
            return
        }
        let snap = launchBox.snapshot()
        guard let prefixPath = snap.prefix?.path.path, let app = snap.app else { return }
        let procs = PrefixProcessInspector.appProcesses(executable: app.executableURL, rootPID: getpid(), inPrefix: prefixPath)
        if WineWindowActivation(processes: procs).hasVisibleWindow {
            hasSeenWineWindow = true
            dismissLoadingPanel()
        }
    }

    private func activateWineProcess(showLoadingIfUnavailable: Bool = false) {
        let snap = launchBox.snapshot()
        guard let prefixPath = snap.prefix?.path.path, let app = snap.app else {
            if showLoadingIfUnavailable { showLoadingPanel() }
            return
        }
        let procs = PrefixProcessInspector.appProcesses(executable: app.executableURL, rootPID: getpid(), inPrefix: prefixPath)
        let windows = WineWindowActivation(processes: procs)
        if windows.hasVisibleWindow {
            hasSeenWineWindow = true
            dismissLoadingPanel()
        } else if showLoadingIfUnavailable && !hasSeenWineWindow {
            showLoadingPanel()
        }
        windows.activate(inPrefix: prefixPath)
    }
}

@MainActor
private func configureMainMenu(appName: String) {
    let mainMenu = NSMenu()

    let appMenuItem = NSMenuItem()
    let appMenu = NSMenu(title: appName)
    appMenu.addItem(withTitle: "Hide \(appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
    hideOthers.keyEquivalentModifierMask = [.command, .option]
    appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: "Quit \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    appMenuItem.submenu = appMenu
    mainMenu.addItem(appMenuItem)

    let windowMenuItem = NSMenuItem()
    let windowMenu = NSMenu(title: "Window")
    windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
    windowMenuItem.submenu = windowMenu
    mainMenu.addItem(windowMenuItem)

    NSApplication.shared.mainMenu = mainMenu
    NSApplication.shared.windowsMenu = windowMenu
}

private func parseLaunchRequest() -> (appID: UUID, isManaged: Bool, files: [URL])? {
    let rawArgs = Array(CommandLine.arguments.dropFirst())
    if rawArgs.contains("--help") || rawArgs.contains("-h") {
        print("Usage: blackwine-host [--host-launch|--launch <app-uuid>] [files...]")
        exit(0)
    }

    let isManaged = ProcessInfo.processInfo.environment["BLACKWINE_HOST_MANAGED"] == "1"
    var idx = 0
    var explicitID: UUID?
    if idx < rawArgs.count && (rawArgs[idx] == "--host-launch" || rawArgs[idx] == "--launch") {
        if idx + 1 < rawArgs.count, let parsed = UUID(uuidString: rawArgs[idx + 1]) {
            explicitID = parsed
            idx += 2
        } else {
            return nil
        }
    }

    let bundleIDStr = Bundle.main.object(forInfoDictionaryKey: "BlackwineAppID") as? String
    guard let appID = explicitID ?? bundleIDStr.flatMap(UUID.init(uuidString:)) else {
        return nil
    }

    var files: [URL] = []
    while idx < rawArgs.count {
        let arg = rawArgs[idx]
        idx += 1
        if arg.hasPrefix("-psn_") || arg == "-NSDocumentRevisionsDebugMode" {
            continue
        }
        if arg.hasPrefix("-") {
            continue
        }
        files.append(URL(fileURLWithPath: arg))
    }
    return (appID, isManaged, files)
}

@main
enum BlackwineHostMain {
    @MainActor
    static func main() {
        guard let req = parseLaunchRequest() else {
            FileHandle.standardError.write(Data("error: missing BlackwineAppID in Info.plist or --launch <UUID>.\n".utf8))
            exit(1)
        }

        let appName = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? "BlackWine App"

        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        configureMainMenu(appName: appName)

        let delegate = BlackwineHostDelegate(
            appID: req.appID,
            displayName: appName,
            isManaged: req.isManaged,
            initialFiles: req.files
        )
        app.delegate = delegate
        app.run()
        exit(delegate.exitCodeToReturn)
    }
}
