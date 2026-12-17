// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import BlackwineCore
import CoreServices
import SwiftUI

@MainActor
final class BlackwineAppDelegate: NSObject, NSApplicationDelegate {
    static let openURLsNotification = NSNotification.Name("io.blackwine.openURLs")
    static let wineWillActivateNotification = NSNotification.Name("WineAppWillActivateNotification")
    var onOpenFiles: (([URL]) -> Void)?
    var onPrepareTermination: (() async -> Void)?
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

        LSRegisterURL(Bundle.main.bundleURL as CFURL, true)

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
                "paths": urls.filter(\.isFileURL).map(\.path)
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
        // Direct headless launch mode when invoked from a generated shortcut in ~/Applications/blackwine:
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--launch"), idx + 1 < args.count,
           let appID = UUID(uuidString: args[idx + 1]) {
            let extraFiles = args.dropFirst(idx + 2).map { URL(fileURLWithPath: $0) }
            Self.runDirectShortcutLaunch(appID: appID, extraFiles: extraFiles)
            exit(0)
        }
        // Only become a visible Dock app if another blackwine instance isn't already running.
        if Self.otherRunningInstance() == nil {
            NSApplication.shared.setActivationPolicy(.regular)
        } else {
            NSApplication.shared.setActivationPolicy(.prohibited)
        }
    }

    var body: some Scene {
        Window("blackwine", id: "main") {
            ContentView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .frame(minWidth: 920, minHeight: 600)
                .onAppear {
                    delegate.onOpenFiles = { urls in
                        model.handleIncomingURLs(urls)
                    }
                    delegate.hasActiveSessions = {
                        model.tracker.hasActiveSessions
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
            CommandGroup(after: .newItem) {
                Button("Instalar o abrir programa de Windows…") {
                    model.openFilePicker()
                }
                .keyboardShortcut("o", modifiers: .command)
            }
        }
    }

    private static func runDirectShortcutLaunch(appID: UUID, extraFiles: [URL]) {
        let support = AppSettings.supportDirectory
        let settings = JSONFileStore<AppSettings>(fileURL: support.appendingPathComponent("settings.json")).load(default: AppSettings())
        let library = AppLibrary(fileURL: support.appendingPathComponent("library.json"))
        let prefixManager = PrefixManager(storageRoot: support)
        let backend = WineBackend(customRuntimeRoot: settings.customRuntimePath, enableFEXAOT: settings.enableFEXAOT)

        guard let app = library.app(id: appID),
              let runtime = backend.discoverRuntime(probeVersion: false) else {
            return
        }
        let prefix: WinePrefix?
        if let pid = app.prefixID {
            prefix = prefixManager.prefix(id: pid)
        } else {
            prefix = try? prefixManager.sharedPortablePrefix(runtimeID: runtime.id)
        }
        guard let prefix else { return }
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
        guard let cmd = try? backend.launchCommand(for: app, extraFileArguments: extraFiles, prefix: prefix, runtime: runtime, logLevel: settings.logLevel) else {
            return
        }
        let session = LaunchSession(command: cmd)
        try? session.start()
        session.waitUntilExit()

        let prefixPath = prefix.path.path
        if !PrefixProcessInspector.hasInteractiveProcess(inPrefix: prefixPath) &&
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

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDropTargeted = false

    private var ambientAura: BWIconAura {
        if let selected = model.selectedApp, model.section != .settings {
            return BWIconPaletteCache.aura(for: selected.iconPNGPath, kind: selected.kind)
        }
        return BWIconAura(primary: BWTheme.wine, secondary: BWTheme.ember)
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            ZStack {
                BWAmbientBackdrop(
                    primaryGlow: ambientAura.primary,
                    secondaryGlow: ambientAura.secondary
                )
                detailContent
            }
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if case .optimizing = model.aotState {
                    BWStatusPill(text: "Optimizando…", tint: BWTheme.metalCyan, icon: "sparkles", isPulsing: true)
                        .transition(.opacity)
                }
                Button {
                    model.openFilePicker()
                } label: {
                    Label("Instalar programa", systemImage: "plus")
                }
                .help("Elegí cualquier programa o instalador de Windows")
            }
        }
        .overlay {
            if isDropTargeted {
                DropTargetOverlay()
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.98).combined(with: .opacity))
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = model.toastMessage {
                Text(toast)
                    .font(BWTypography.headline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(BWTheme.obsidianElevated.opacity(0.92), in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(
                            LinearGradient(
                                colors: [BWTheme.ember.opacity(0.55), Color.white.opacity(0.14)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.85
                        )
                    )
                    .shadow(color: .black.opacity(0.45), radius: 14, y: 5)
                    .padding(.bottom, 20)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(BWMotion.gesture(reduceMotion: reduceMotion), value: isDropTargeted)
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: model.toastMessage)
        .animation(BWMotion.ui(reduceMotion: reduceMotion), value: model.selectedAppID)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDropProviders(providers)
        }
        .sheet(item: $model.pendingEntry) { pending in
            InstallSheet(analysis: pending.analysis)
                .environmentObject(model)
        }
        .alert(item: $model.alert) { item in
            Alert(title: Text(item.title), message: Text(item.message), dismissButton: .default(Text("Entendido")))
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                BWBrandMark(size: 20)
                Text("blackwine")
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
                        sidebarRow(.allApps, badge: model.apps.count)
                        sidebarRow(.productivity, badge: model.apps.filter { $0.kind == .application }.count)
                        sidebarRow(.games, badge: model.apps.filter { $0.kind == .game }.count)
                    }

                    Divider()
                        .overlay(Color.white.opacity(0.07))
                        .padding(.horizontal, 8)

                    sidebarRow(.settings, badge: nil)
                }
                .padding(.horizontal, 10)
            }

            calmStatusFooter
        }
        .background(BWTheme.obsidianSidebar)
        .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 256)
    }

    private func sidebarRow(_ item: SidebarSection, badge: Int?) -> some View {
        let isSelected = model.section == item
        return Button {
            withAnimation(BWMotion.ui(reduceMotion: reduceMotion)) {
                model.section = item
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: item.systemImage)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .white : Color.white.opacity(0.60))
                    .frame(width: 18)
                Text(item.title)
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
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(BWTheme.selectionGradient)
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                        )
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var calmStatusFooter: some View {
        Button {
            withAnimation(BWMotion.ui(reduceMotion: reduceMotion)) {
                model.section = .settings
            }
        } label: {
            VStack(spacing: 0) {
                Divider()
                    .overlay(Color.white.opacity(0.08))
                HStack(spacing: 8) {
                    Circle()
                        .fill(model.isSystemReady ? BWTheme.liveGreen : BWTheme.warnAmber)
                        .frame(width: 7, height: 7)
                        .shadow(color: (model.isSystemReady ? BWTheme.liveGreen : BWTheme.warnAmber).opacity(0.75), radius: 5)
                    Text(model.isSystemReady ? "Listo en tu Mac" : "Requiere atención")
                        .font(BWTypography.caption)
                        .foregroundStyle(Color.white.opacity(0.70))
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch model.section {
        case .allApps, .productivity, .games:
            LibraryView()
        case .settings:
            SettingsView()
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

private struct DropTargetOverlay: View {
    var body: some View {
        ZStack {
            BWTheme.obsidianBase.opacity(0.72)
                .background(.ultraThinMaterial)
                .ignoresSafeArea()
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
                Text("Soltá el archivo para abrirlo")
                    .font(BWTypography.display)
                    .tracking(BWTypography.displayTracking)
                    .foregroundStyle(.white)
                Text("Se instalará automáticamente y quedará listo en tus Aplicaciones.")
                    .font(BWTypography.body)
                    .foregroundStyle(Color.white.opacity(0.72))
            }
            .padding(38)
            .background {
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
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(BWTheme.emberBright.opacity(0.65), style: StrokeStyle(lineWidth: 1.8, dash: [8, 6]))
            )
            .shadow(color: .black.opacity(0.45), radius: 28, y: 12)
        }
        .allowsHitTesting(false)
    }
}
