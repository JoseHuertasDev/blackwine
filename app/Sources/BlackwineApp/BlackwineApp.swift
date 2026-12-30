// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import BlackwineCore
import CoreServices
import SwiftUI

@MainActor
final class BlackwineAppDelegate: NSObject, NSApplicationDelegate {
    #if STEAM_LAB
    static let openURLsNotification = NSNotification.Name(SteamLabMode.bundleID + ".openURLs")
    #else
    static let openURLsNotification = NSNotification.Name("io.blackwine.openURLs")
    #endif
    static let wineWillActivateNotification = NSNotification.Name("WineAppWillActivateNotification")
    var onOpenFiles: (([URL]) -> Void)?
    var onPrepareTermination: (() async -> Void)?
    var confirmQuit: (() -> Bool)?
    var hasActiveSessions: (() -> Bool)?
    private var bufferedURLs: [URL] = []
    private var isTerminatingAfterCleanup = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let existing = BlackwineApp.otherRunningInstance() {
            if !bufferedURLs.isEmpty {
                Self.forwardURLs(bufferedURLs, to: existing)
                bufferedURLs.removeAll()
            } else {
                existing.activate(options: [.activateAllWindows])
            }
            NSApplication.shared.terminate(nil)
            return
        }

        #if !STEAM_LAB
        LSRegisterURL(Bundle.main.bundleURL as CFURL, true)
        #endif

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleForwardedNotification(_:)),
            name: Self.openURLsNotification,
            object: nil
        )
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleWineWillActivate(_:)),
            name: Self.wineWillActivateNotification,
            object: nil
        )
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminatingAfterCleanup,
              hasActiveSessions?() == true,
              let onPrepareTermination else {
            return .terminateNow
        }
        guard confirmQuit?() == true else { return .terminateCancel }
        isTerminatingAfterCleanup = true
        Task { @MainActor in
            await onPrepareTermination()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let existing = BlackwineApp.otherRunningInstance() {
            Self.forwardURLs(urls, to: existing)
            NSApplication.shared.terminate(nil)
            return
        }
        if let onOpenFiles {
            onOpenFiles(urls)
        } else {
            bufferedURLs.append(contentsOf: urls)
        }
    }

    @objc private func handleWineWillActivate(_ note: Notification) {
        guard NSApplication.shared.isActive else { return }
        guard let pidNum = note.userInfo?["ActivatingAppPID"] as? NSNumber else { return }
        let otherPID = pid_t(pidNum.int32Value)
        guard otherPID > 0, otherPID != ProcessInfo.processInfo.processIdentifier else { return }
        guard let otherApp = NSRunningApplication(processIdentifier: otherPID), !otherApp.isTerminated else { return }
        NSApplication.shared.yieldActivation(to: otherApp)
        otherApp.activate(from: .current, options: [])
    }

    @objc private func handleForwardedNotification(_ note: Notification) {
        let urls: [URL]
        if let rawURLs = note.userInfo?["urls"] as? [String], !rawURLs.isEmpty {
            urls = rawURLs.compactMap { URL(string: $0) }
        } else if let paths = note.userInfo?["paths"] as? [String], !paths.isEmpty {
            urls = paths.map { URL(fileURLWithPath: $0) }
        } else {
            return
        }
        guard !urls.isEmpty else { return }
        Task { @MainActor [weak self] in
            self?.onOpenFiles?(urls)
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    private static func forwardURLs(_ urls: [URL], to existing: NSRunningApplication) {
        DistributedNotificationCenter.default().postNotificationName(
            openURLsNotification,
            object: nil,
            userInfo: [
                "urls": urls.map(\.absoluteString),
                "paths": urls.filter(\.isFileURL).map(\.path),
            ],
            deliverImmediately: true
        )
        existing.activate(options: [.activateAllWindows])
    }

    func flushBufferedURLs() -> [URL] {
        defer { bufferedURLs.removeAll() }
        return bufferedURLs
    }
}

private final class HeadlessLogBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ text: String) {
        lock.withLock {
            lines.append(text)
            if lines.count > 400 {
                lines.removeFirst(lines.count - 400)
            }
        }
    }

    func joined() -> String {
        lock.withLock { lines.joined(separator: "\n") }
    }
}

@main
struct BlackwineApp: App {
    @NSApplicationDelegateAdaptor(BlackwineAppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    static func otherRunningInstance() -> NSRunningApplication? {
        let bundleID = Bundle.main.bundleIdentifier ?? "io.blackwine.app"
        let myPID = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first { $0.processIdentifier != myPID && !$0.isTerminated }
    }

    init() {
        // Direct headless launch mode when invoked from a generated shortcut in ~/Applications/BlackWine:
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--launch"), idx + 1 < args.count,
           let appID = UUID(uuidString: args[idx + 1]) {
            let extraFiles = args.dropFirst(idx + 2).map { URL(fileURLWithPath: $0) }
            Self.runDirectShortcutLaunch(appID: appID, extraFiles: extraFiles)
            exit(0)
        }
        // Only become a visible Dock app if another BlackWine instance isn't already running.
        if Self.otherRunningInstance() == nil {
            NSApplication.shared.setActivationPolicy(.regular)
        } else {
            NSApplication.shared.setActivationPolicy(.prohibited)
        }
    }

    var body: some Scene {
        Window("BlackWine", id: "main") {
            ContentView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .frame(minWidth: 920, minHeight: 600)
                .onAppear {
                    delegate.onOpenFiles = { urls in
                        model.handleIncomingURLs(urls)
                    }
                    delegate.hasActiveSessions = {
                        model.hasWorkInProgress
                    }
                    delegate.confirmQuit = {
                        let dialog = NSAlert()
                        let busy = model.isInstalling || model.linkingSteam || model.isDownloadingRuntime ||
                            !model.preparingApps.isEmpty || !model.steamRequests.isEmpty
                        dialog.messageText = busy
                            ? model.t(en: "A task is in progress", es: "Hay una tarea en curso")
                            : model.t(en: "Quit BlackWine and close active sessions?", es: "¿Salir de BlackWine y cerrar las sesiones activas?")
                        dialog.informativeText = busy
                            ? model.t(en: "Let it finish before quitting. You can hide BlackWine while you wait.",
                                      es: "Esperá a que termine antes de salir. Podés ocultar BlackWine mientras tanto.")
                            : model.t(en: "Save your work and game progress first. Hide BlackWine to keep playing.",
                                      es: "Guardá los cambios y las partidas antes de salir. Podés ocultar BlackWine para seguir jugando.")
                        if !busy && !model.steamGames.isEmpty {
                            dialog.messageText = model.t(en: "Quit BlackWine?", es: "¿Salir de BlackWine?")
                            dialog.informativeText = model.t(
                                en: "Games launched via Steam may keep running. You can stop them in Steam. Other BlackWine sessions will close.",
                                es: "Los juegos abiertos con Steam pueden seguir en ejecución. Podés detenerlos en Steam. Las demás sesiones de BlackWine se cerrarán.")
                        }
                        dialog.addButton(withTitle: model.t(en: "Cancel", es: "Cancelar"))
                        dialog.addButton(withTitle: model.t(en: "Hide BlackWine", es: "Ocultar BlackWine"))
                        if !busy {
                            dialog.addButton(withTitle: model.steamGames.isEmpty
                                ? model.t(en: "Close sessions and quit", es: "Cerrar sesiones y salir")
                                : model.t(en: "Quit BlackWine", es: "Salir de BlackWine"))
                        }
                        let result = dialog.runModal()
                        if result == .alertSecondButtonReturn { NSApplication.shared.hide(nil) }
                        return !busy && result == .alertThirdButtonReturn
                    }
                    delegate.onPrepareTermination = {
                        await model.prepareForTermination()
                    }
                    let pending = delegate.flushBufferedURLs()
                    if !pending.isEmpty {
                        model.handleIncomingURLs(pending)
                    }
                }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .textEditing) {
                Button(model.t(en: "Search Library", es: "Buscar en Biblioteca")) {
                    if model.section == .settings || model.section == .assistants { model.section = .allApps }
                    model.focusSearch = UUID()
                }.keyboardShortcut("f")
            }
            CommandGroup(after: .newItem) {
                Button(model.t(en: "Add Installed Game or App…", es: "Agregar juego o app ya instalada…")) {
                    model.openExistingGamePicker()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Button(model.t(en: "Install from File…", es: "Instalar desde archivo…")) {
                    model.openInstallerPicker()
                }
                .keyboardShortcut("o", modifiers: .command)
            }
            CommandGroup(after: .help) {
                Button(model.t(en: "Graphics Guide", es: "Guía gráfica")) {
                    model.showGraphicsGuide = true
                }
                Button(model.t(en: "Open-Source Credits & Licenses", es: "Créditos y licencias open source")) {
                    model.showOpenSourceNotices = true
                }
                Button(model.t(en: "Terms of Use & Diagnostics", es: "Términos de uso y diagnóstico")) {
                    model.showTermsSheet = true
                }
                Divider()
                let primary = model.primarySupportPlatform
                let secondary = model.secondarySupportPlatform
                Button(primary.menuLabel(language: model.resolvedLanguage)) {
                    NSWorkspace.shared.open(primary.url)
                }
                Button(secondary.menuLabel(language: model.resolvedLanguage)) {
                    NSWorkspace.shared.open(secondary.url)
                }
            }
        }
    }

    private static func runDirectShortcutLaunch(appID: UUID, extraFiles: [URL]) {
        let support = AppSettings.supportDirectory
        let settings = JSONFileStore<AppSettings>(fileURL: support.appendingPathComponent("settings.json")).load(default: AppSettings())
        L10n.setPreference(settings.language)
        let library = AppLibrary(fileURL: support.appendingPathComponent("library.json"))
        let prefixManager = PrefixManager(storageRoot: support)
        let backend = WineBackend(customRuntimeRoot: settings.customRuntimePath, enableFEXAOT: settings.enableFEXAOT)

        guard let app = library.app(id: appID),
              let runtime = backend.discoverRuntime(probeVersion: false) else {
            return
        }
        if let shortcut = app.steamShortcut {
            let code = try? shortcut.launchHeadless(library: library, prefixes: prefixManager, backend: backend,
                                                    runtime: runtime, logLevel: settings.logLevel, extraFiles: extraFiles)
            exit(code ?? 1)
        }
        guard let prefix = try? prefixManager.launchPrefix(for: app, runtimeID: runtime.id) else { return }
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

        let metricsDir = AppSettings.cachesDirectory.appendingPathComponent("metrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: metricsDir, withIntermediateDirectories: true)
        let metricsURL = metricsDir.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: metricsURL) }

        guard let cmd = try? backend.launchCommand(
            for: app,
            extraFileArguments: extraFiles,
            prefix: prefix,
            runtime: runtime,
            logLevel: settings.logLevel,
            metricsOutputURL: metricsURL
        ) else {
            return
        }

        let startedAt = Date()
        let peArch = (try? PEInspector.inspect(app.executableURL).machine.rawValue) ?? "unknown"
        let logBuffer = HeadlessLogBuffer()
        let session = LaunchSession(command: cmd)
        session.onLine = { line in
            logBuffer.append(line.text)
        }
        try? session.start()
        let finalState = session.waitUntilExit()
        let peakRam = PrefixResourceSampler.currentResidentBytes(inPrefix: prefix.path.path)

        backend.cleanupOrphanedPrefixProcessesIfIdle(prefix: prefix, runtime: runtime)

        if settings.acceptedTermsVersion >= TermsOfUse.currentVersion,
           TelemetryClient.configuredEndpoint() != nil {
            let metrics = MullionMetricsSnapshot.load(from: metricsURL)
            let analysis = CrashAnalyzer.analyze(
                logText: logBuffer.joined(),
                launchState: finalState,
                language: L10n.current
            )
            let info = ProcessInfo.processInfo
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
            let done = DispatchSemaphore(value: 0)
            Task.detached(priority: .utility) {
                await client.enqueueAndFlush(payload)
                done.signal()
            }
            _ = done.wait(timeout: .now() + 4.0)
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
}

private struct SelectedRowBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isDropTargeted = false

    private var ambientAura: BWIconAura {
        if let selected = model.selectedApp, model.section != .settings {
            return BWIconPaletteCache.aura(for: selected.iconPNGPath, kind: selected.kind)
        }
        return BWIconAura(primary: BWTheme.wine, secondary: BWTheme.ember)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 208)
            Divider()
            ZStack {
                BWAmbientBackdrop(
                    primaryGlow: ambientAura.primary,
                    secondaryGlow: ambientAura.secondary
                )
                detailContent
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .navigationTitle("BlackWine · \(model.section.pageTitle(language: model.resolvedLanguage))")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.pendingEntry == nil && model.pendingExistingEntry == nil {
                if model.isInstalling {
                    InstallationActivity(compact: true)
                        .padding(14)
                        .background(BWTheme.obsidianElevated)
                } else if let result = model.backgroundResult {
                    HStack {
                        Label(result, systemImage: "checkmark.circle")
                        Spacer()
                        if let id = model.backgroundAppID {
                            Button(model.t(en: "Show in Library", es: "Ver en Biblioteca")) {
                                model.section = .allApps
                                model.searchQuery = ""
                                model.selectedAppID = id
                                model.backgroundResult = nil
                            }
                        }
                        Button(model.t(en: "Dismiss", es: "Cerrar")) { model.backgroundResult = nil }
                    }.padding(14).background(BWTheme.obsidianElevated)
                }
            }
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if case .optimizing = model.aotState {
                    BWStatusPill(
                        text: model.t(en: "Optimizing…", es: "Optimizando…"),
                        tint: BWTheme.metalCyan,
                        icon: "sparkles",
                        isPulsing: true
                    )
                    .transition(.opacity)
                }

            }
        }
        .overlay {
            if isDropTargeted {
                DropTargetOverlay(
                    title: model.t(en: "Drop to add", es: "Soltá para agregar"),
                    subtitle: model.t(
                        en: "Folders stay where they are. Installers get their own space.",
                        es: "Las carpetas no se mueven. Los instaladores arman su propio entorno."
                    )
                )
                .transition(reduceMotion ? .opacity : .scale(scale: 0.98).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 10) {
                if let appName = model.supportNudgeAppName {
                    SupportNudgeBanner(appName: appName)
                        .environmentObject(model)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
                if let toast = model.toastMessage {
                    Text(toast)
                        .font(BWTypography.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background {
                            if reduceTransparency {
                                Capsule()
                                    .fill(BWTheme.obsidianElevated)
                            } else {
                                Capsule()
                                    .fill(.ultraThinMaterial)
                                    .overlay(Capsule().fill(BWTheme.obsidianElevated.opacity(0.84)))
                            }
                        }
                        .overlay(
                            Capsule().strokeBorder(
                                LinearGradient(
                                    colors: [
                                        BWTheme.ember.opacity(contrast == .increased ? 0.85 : 0.55),
                                        Color.white.opacity(contrast == .increased ? 0.34 : 0.14),
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: contrast == .increased ? 1.25 : 0.85
                            )
                        )
                        .shadow(color: .black.opacity(0.45), radius: 14, y: 5)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.bottom, 20)
        }
        .animation(BWMotion.gesture(reduceMotion: reduceMotion), value: isDropTargeted)
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: model.toastMessage)
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: model.supportNudgeAppName)
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: model.selectedAppID)
        .onReceive(DistributedNotificationCenter.default().publisher(for: MCPConnector.answered)) { note in
            guard let value = note.object as? String, let client = MCPConnector.Client(rawValue: value) else { return }
            model.assistantReplies[client] = Date()
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDropProviders(providers)
        }
        .sheet(isPresented: $model.showOnboarding) {
            OnboardingSheet()
                .environmentObject(model)
        }
        .sheet(item: $model.pendingEntry) { pending in
            InstallSheet(analysis: pending.analysis)
                .environmentObject(model)
        }
        .sheet(item: $model.pendingExistingEntry) { pending in
            AddExistingGameSheet(initialURL: pending.url)
                .environmentObject(model)
        }
        .sheet(isPresented: $model.showGraphicsGuide) {
            GraphicsGuideSheet()
                .environmentObject(model)
        }
        .sheet(isPresented: $model.showOpenSourceNotices) {
            OpenSourceNoticesSheet()
                .environmentObject(model)
        }
        .sheet(isPresented: $model.showTermsSheet) {
            TermsSheet()
                .environmentObject(model)
        }
        .alert(item: $model.alert) { item in
            Alert(
                title: Text(item.title),
                message: Text(item.message),
                dismissButton: .default(Text(model.t(en: "OK", es: "Entendido")))
            )
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                BWBrandMark(size: 20)
                Text("BlackWine")
                    .font(BWTypography.headline)
                    .foregroundStyle(.white)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 3) {
                        sidebarRow(.allApps, badge: model.allVisibleApps.count)
                        sidebarRow(.productivity, badge: model.allVisibleApps.filter { $0.kind == .application }.count)
                        sidebarRow(.games, badge: model.allVisibleApps.filter { $0.kind == .game }.count)
                        ForEach(model.steamClients) { client in
                            sidebarRow(.steam(client.id), badge: nil, label: client.name)
                        }
                    }

                    Divider()
                        .overlay(Color.white.opacity(0.07))
                        .padding(.horizontal, 8)

                    VStack(alignment: .leading, spacing: 3) {
                        sidebarRow(.assistants, badge: nil)
                        sidebarRow(.settings, badge: nil)
                    }
                }
                .padding(.horizontal, 10)
                .backgroundPreferenceValue(SelectedRowBounds.self) { anchor in
                    GeometryReader { proxy in
                        if let anchor {
                            let bounds = proxy[anchor]
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(BWTheme.selectionGradient)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(
                                            Color.white.opacity(contrast == .increased ? 0.28 : 0.14),
                                            lineWidth: contrast == .increased ? 1.1 : 0.75
                                        )
                                }
                                .frame(width: bounds.width, height: bounds.height)
                                .position(x: bounds.midX, y: bounds.midY)
                                .animation(reduceMotion ? nil : BWMotion.uiSpring, value: bounds.midY)
                        }
                    }
                    .allowsHitTesting(false)
                }
            }

            calmStatusFooter
        }
        .background {
            if reduceTransparency {
                BWTheme.obsidianSidebar
            } else {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay(BWTheme.obsidianSidebar.opacity(0.86))
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func sidebarRow(_ item: SidebarSection, badge: Int?, label: String? = nil) -> some View {
        let isSelected = model.section == item
        return Button {
            model.section = item
        } label: {
            HStack(spacing: 9) {
                Image(systemName: item.systemImage)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .white : Color.white.opacity(0.60))
                    .frame(width: 18)
                Text(label ?? item.title(language: model.resolvedLanguage))
                    .font(BWTypography.body)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .foregroundStyle(isSelected ? .white : Color.white.opacity(0.76))
                Spacer()
                if let badge, badge > 0 {
                    Text("\(badge)")
                        .font(BWTypography.caption)
                        .foregroundStyle(isSelected ? Color.white.opacity(0.90) : Color.white.opacity(0.45))
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .anchorPreference(key: SelectedRowBounds.self, value: .bounds) { isSelected ? $0 : nil }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(BWSidebarRowButtonStyle(isSelected: isSelected))
    }

    private var calmStatusFooter: some View {
        VStack(spacing: 0) {
            Divider()
                .overlay(Color.white.opacity(contrast == .increased ? 0.20 : 0.08))
            Button {
                model.section = .settings
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(model.isSystemReady ? BWTheme.liveGreen : BWTheme.warnAmber)
                        .frame(width: 7, height: 7)
                        .shadow(color: (model.isSystemReady ? BWTheme.liveGreen : BWTheme.warnAmber).opacity(0.75), radius: 5)
                    Text(model.isSystemReady
                        ? model.t(en: "Ready", es: "Listo")
                        : model.t(en: "Needs setup", es: "Falta configurar")
                    )
                    .font(BWTypography.caption)
                    .foregroundStyle(Color.white.opacity(0.72))
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .buttonStyle(BWSidebarRowButtonStyle(isSelected: model.section == .settings, cornerRadius: 8))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch model.section {
        case .allApps, .productivity, .games:
            LibraryView()
        case .assistants:
            AssistantsView()
        case .settings:
            SettingsView()
        case .steam(let id):
            if let client = model.apps.first(where: { $0.id == id }), let prefixID = client.prefixID,
               let prefix = model.prefixManager.prefix(id: prefixID) {
                SteamLibraryView(client: client, prefix: prefix).id(id)
            } else {
                LibraryView()
            }
        }
    }

    private func handleDropProviders(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier("public.file-url") {
            accepted = true
            provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
                let resolvedURL: URL?
                if let data = item as? Data {
                    resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                } else if let url = item as? URL {
                    resolvedURL = url
                } else {
                    resolvedURL = nil
                }
                if let resolvedURL {
                    Task { @MainActor in
                        model.handleIncomingURLs([resolvedURL])
                    }
                }
            }
        }
        return accepted
    }
}

private struct SupportNudgeBanner: View {
    let appName: String
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let primary = model.primarySupportPlatform
        let secondary = model.secondarySupportPlatform
        BWSurfaceCard(emphasis: .elevated, cornerRadius: 14, glowTint: BWTheme.crimson) {
            HStack(spacing: 12) {
                BWSupportBadgeIcon(platform: primary, size: 32)

                VStack(alignment: .leading, spacing: 3) {
                    Text(model.t(
                        en: "Did \(appName) run well?",
                        es: "¿Anduvo bien \(appName)?"
                    ))
                    .font(BWTypography.headline)
                    .foregroundStyle(.white)

                    Text(model.supportFeedback ? primary.inviteCopy(language: model.resolvedLanguage)
                        : model.t(en: "Your answer isn’t sent anywhere.", es: "Tu respuesta no se envía."))
                        .font(BWTypography.caption)
                        .lineSpacing(BWTypography.captionLineSpacing)
                        .foregroundStyle(Color.white.opacity(0.72))
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !model.supportFeedback {
                    Button(model.t(en: "It worked", es: "Funcionó bien")) { model.supportFeedback = true }
                    Button(model.t(en: "I had issues", es: "Tuve problemas")) {
                        model.dismissSupportNudge()
                        model.showGraphicsGuide = true
                    }
                } else {
                    Button {
                        NSWorkspace.shared.open(primary.url)
                        model.dismissSupportNudge()
                    } label: {
                        Label(
                            primary.primaryLabel(language: model.resolvedLanguage),
                            systemImage: primary.systemImage
                        )
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .primary))

                    Button(secondary.shortLabel(language: model.resolvedLanguage)) {
                        NSWorkspace.shared.open(secondary.url)
                        model.dismissSupportNudge()
                    }
                    .buttonStyle(BWPressButtonStyle(variant: .secondary))

                }
                Button {
                    model.dismissSupportNudge()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.65))
                }
                .buttonStyle(BWIconCircleButtonStyle(size: 24, subtle: true))
                .frame(minWidth: 24, minHeight: 24)
                .accessibilityLabel(model.t(en: "Dismiss", es: "Cerrar"))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(maxWidth: 680)
        .padding(.horizontal, 20)
    }
}

private struct DropTargetOverlay: View {
    let title: String
    let subtitle: String

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            if reduceTransparency {
                BWTheme.obsidianBase.opacity(0.94)
                    .ignoresSafeArea()
            } else {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay(BWTheme.obsidianBase.opacity(0.72))
                    .ignoresSafeArea()
            }
            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [BWTheme.ember.opacity(0.45), .clear],
                                center: .center,
                                startRadius: 0,
                                endRadius: 46
                            )
                        )
                        .frame(width: 84, height: 84)
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(BWTheme.accentGradient)
                        .frame(width: 54, height: 54)
                        .overlay(
                            Image(systemName: "arrow.down.doc.fill")
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundStyle(.white)
                        )
                        .shadow(color: BWTheme.ember.opacity(0.45), radius: 14, y: 4)
                }
                Text(title)
                    .font(BWTypography.display)
                    .tracking(BWTypography.displayTracking)
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(BWTypography.body)
                    .lineSpacing(BWTypography.bodyLineSpacing)
                    .foregroundStyle(Color.white.opacity(0.72))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            .padding(38)
            .background {
                if reduceTransparency {
                    BWTheme.obsidianElevated
                } else {
                    ZStack {
                        BWTheme.obsidianElevated.opacity(0.92)
                        RadialGradient(
                            colors: [BWTheme.wine.opacity(0.28), .clear],
                            center: .top,
                            startRadius: 10,
                            endRadius: 220
                        )
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(
                        BWTheme.emberBright.opacity(contrast == .increased ? 0.90 : 0.65),
                        style: StrokeStyle(lineWidth: contrast == .increased ? 2.2 : 1.8, dash: [8, 6])
                    )
            )
            .shadow(color: .black.opacity(0.45), radius: 28, y: 12)
        }
        .allowsHitTesting(false)
    }
}
