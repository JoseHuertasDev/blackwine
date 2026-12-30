// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A fully resolved process invocation executed via `Process` (never through a shell).
public struct LaunchCommand: Equatable, Sendable {
    public var executable: URL
    public var arguments: [String]
    public var environment: [String: String]
    public var workingDirectory: URL?
    public var waitsForChildProcesses: Bool
    public var notes: [String]

    public init(
        executable: URL,
        arguments: [String],
        environment: [String: String] = [:],
        workingDirectory: URL? = nil,
        waitsForChildProcesses: Bool = false,
        notes: [String] = []
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.waitsForChildProcesses = waitsForChildProcesses
        self.notes = notes
    }
}

/// Native ARM64 Wine 12 + FEX + DXMT Metal 4 runtime discovery and command builder.
/// Zero Rosetta 2, zero x86_64 Wine builds, zero proprietary translation layers.
public struct WineBackend: Sendable {
    public var customRuntimeRoot: URL?
    public var fexCacheDirectory: URL
    public var enableFEXAOT: Bool
    public var hostSilicon: AppleSiliconGeneration

    public init(
        customRuntimeRoot: URL? = nil,
        fexCacheDirectory: URL = FEXAOTService.defaultCacheDirectory,
        enableFEXAOT: Bool = true,
        hostSilicon: AppleSiliconGeneration = .current
    ) {
        self.customRuntimeRoot = customRuntimeRoot
        self.fexCacheDirectory = fexCacheDirectory
        self.enableFEXAOT = enableFEXAOT
        self.hostSilicon = hostSilicon
    }

    // MARK: - Runtime Discovery (BLACKWINE_RUNTIME → Custom → Bundle Resources → Support Download → ~/.blackwine/runtime)

    public func candidateRoots() -> [(source: RuntimeSource, url: URL)] {
        #if STEAM_LAB
        let bundle: Bundle
        if Bundle.main.bundleIdentifier == SteamLabMode.bundleID {
            bundle = .main
        } else if let path = Bundle.main.object(forInfoDictionaryKey: "BlackwineParentAppPath") as? String,
                  let parent = Bundle(path: path), parent.bundleIdentifier == SteamLabMode.bundleID {
            bundle = parent
        } else {
            return []
        }
        guard let resources = bundle.resourceURL else { return [] }
        return [(.bundled, resources.appendingPathComponent("runtime", isDirectory: true))]
        #else
        var candidates: [(RuntimeSource, URL)] = []
        if let envPath = ProcessInfo.processInfo.environment["BLACKWINE_RUNTIME"], !envPath.isEmpty {
            candidates.append((.environment, URL(fileURLWithPath: envPath, isDirectory: true)))
        }
        if let custom = customRuntimeRoot {
            candidates.append((.custom, custom))
        }
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("runtime", isDirectory: true) {
            candidates.append((.bundled, bundled))
        }
        if let parentBundle = Bundle.main.object(forInfoDictionaryKey: "BlackwineParentAppPath") as? String,
           !parentBundle.isEmpty {
            let parentRuntime = URL(fileURLWithPath: parentBundle, isDirectory: true)
                .appendingPathComponent("Contents/Resources/runtime", isDirectory: true)
            candidates.append((.bundled, parentRuntime))
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        for appURL in [
            URL(fileURLWithPath: "/Applications/BlackWine.app", isDirectory: true),
            home.appendingPathComponent("Applications/BlackWine.app", isDirectory: true),
        ] {
            candidates.append((.bundled, appURL.appendingPathComponent("Contents/Resources/runtime", isDirectory: true)))
        }
        let downloaded = AppSettings.supportDirectory.appendingPathComponent("runtime", isDirectory: true)
        candidates.append((.downloaded, downloaded))
        let devHome = home.appendingPathComponent(".blackwine/runtime", isDirectory: true)
        candidates.append((.devHome, devHome))
        return candidates
        #endif
    }

    public func discoverRuntime(probeVersion: Bool = true) -> WineRuntime? {
        let fm = FileManager.default
        var seen = Set<String>()
        for (source, root) in candidateRoots() {
            let bundledLoader = root.appendingPathComponent("lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine")
            let fallbackLoader = root.appendingPathComponent("bin/wine")
            let binary: URL
            if fm.isExecutableFile(atPath: bundledLoader.path) {
                binary = bundledLoader
            } else if fm.isExecutableFile(atPath: fallbackLoader.path) {
                binary = fallbackLoader
            } else {
                continue
            }
            let canonical = binary.resolvingSymlinksInPath().path
            guard seen.insert(canonical).inserted else { continue }
            let runtime = inspectRuntime(source: source, root: root, binary: binary, probeVersion: probeVersion)
            // Enforce strict zero-Rosetta rule: reject non-ARM64 Wine binaries.
            guard runtime.isNativeArm64 else { continue }
            return runtime
        }
        return nil
    }

    public func inspectRuntime(source: RuntimeSource, root: URL, binary: URL, probeVersion: Bool = true) -> WineRuntime {
        let fm = FileManager.default
        let archs: [HostArchitecture]
        if case .machO(let detected) = MachOInspector.inspect(binary) {
            archs = detected
        } else {
            archs = []
        }

        let unixDir = root.appendingPathComponent("lib/wine/aarch64-unix")
        let winDir = root.appendingPathComponent("lib/wine/aarch64-windows")

        let hasFEXArm64EC = fm.fileExists(atPath: winDir.appendingPathComponent("libarm64ecfex.dll").path)
            && fm.fileExists(atPath: unixDir.appendingPathComponent("libarm64ecfex.so").path)
        let hasFEXWoW64 = fm.fileExists(atPath: winDir.appendingPathComponent("libwow64fex.dll").path)
            && fm.fileExists(atPath: unixDir.appendingPathComponent("libwow64fex.so").path)
        let hasFEXOfflineCompiler = fm.fileExists(atPath: winDir.appendingPathComponent("FEXOfflineCompiler64.exe").path)
            || fm.fileExists(atPath: root.appendingPathComponent("bin/FEXOfflineCompiler64.exe").path)

        let winemetalSO = unixDir.appendingPathComponent("winemetal.so")
        let winemetalDLL = winDir.appendingPathComponent("winemetal.dll")
        let hasDXMT = fm.fileExists(atPath: winemetalDLL.path) && fm.fileExists(atPath: winemetalSO.path)

        let d3d12Data = (try? Data(contentsOf: winDir.appendingPathComponent("d3d12.dll"), options: .alwaysMapped)) ?? Data()
        let d3d12CoreData = (try? Data(contentsOf: winDir.appendingPathComponent("d3d12core.dll"), options: .alwaysMapped)) ?? Data()
        let hasDXMTD3D12 = hasDXMT && (
            d3d12Data.range(of: Data("winemetal.dll".utf8)) != nil
            || d3d12CoreData.range(of: Data("winemetal.dll".utf8)) != nil
            || d3d12CoreData.range(of: Data("dxmt.".utf8)) != nil
            || d3d12CoreData.range(of: Data("MULLION_D3D12_METAL4".utf8)) != nil
        )

        let winemetalData = (try? Data(contentsOf: winemetalSO, options: .alwaysMapped)) ?? Data()
        let hasMetal4 = hasDXMT && (
            winemetalData.range(of: Data("MTL4CommandBuffer".utf8)) != nil
            || winemetalData.range(of: Data("DXMT_ENABLE_METAL4".utf8)) != nil
            || d3d12CoreData.range(of: Data("MULLION_D3D12_METAL4".utf8)) != nil
        )

        let openglData = (try? Data(contentsOf: unixDir.appendingPathComponent("opengl32.so"), options: .alwaysMapped)) ?? Data()
        let hasWineMetalGL = openglData.range(of: Data("WineMetalGL".utf8)) != nil
            || openglData.range(of: Data("MTLCreateSystemDefaultDevice".utf8)) != nil

        let ntdllData = (try? Data(contentsOf: unixDir.appendingPathComponent("ntdll.so"), options: .alwaysMapped)) ?? Data()
        let hasGnuTLS = ["bcrypt.so", "secur32.so", "crypt32.so"].contains { name in
            let data = (try? Data(contentsOf: unixDir.appendingPathComponent(name), options: .alwaysMapped)) ?? Data()
            return data.range(of: Data("libgnutls".utf8)) != nil
        }
        let hasWineMono = Self.wineMonoSupportMSI(in: root) != nil
        let hasWineGecko = Self.hasWineGeckoBundle(in: root)
        let ffxData = (try? Data(contentsOf: winDir.appendingPathComponent("amd_fidelityfx_dx12.dll"), options: .alwaysMapped)) ?? Data()
        let slData = (try? Data(contentsOf: winDir.appendingPathComponent("sl.interposer.dll"), options: .alwaysMapped)) ?? Data()
        let frameGenDir = root.appendingPathComponent("lib/frame-gen")
        let hasAlloyFrameGen = fm.fileExists(atPath: frameGenDir.appendingPathComponent("libAlloyFrameGen.dylib").path)
            && fm.fileExists(atPath: frameGenDir.appendingPathComponent("libAlloyFrameGenCore.dylib").path)

        let version: String?
        if probeVersion, case .ok(let v) = Self.probeLoaderEntitlements(binary) {
            version = v
        } else {
            version = nil
        }

        return WineRuntime(
            source: source,
            root: root,
            wineBinary: binary,
            version: version,
            architectures: archs,
            hasFEXArm64EC: hasFEXArm64EC,
            hasFEXWoW64: hasFEXWoW64,
            hasFEXOfflineCompiler: hasFEXOfflineCompiler,
            hasDXMT: hasDXMT,
            hasDXMTD3D12: hasDXMTD3D12,
            hasMetal4: hasMetal4,
            hasWineMetalGL: hasWineMetalGL,
            hasMSync: ntdllData.range(of: Data("WINEMSYNC".utf8)) != nil,
            hasGnuTLS: hasGnuTLS,
            hasFidelityFXStandIn: hasDXMTD3D12 && !ffxData.isEmpty,
            hasStreamlineStandIn: hasDXMTD3D12 && !slData.isEmpty,
            hasAlloyFrameGen: hasAlloyFrameGen,
            hasWineMono: hasWineMono,
            hasWineGecko: hasWineGecko
        )
    }

    /// Runs `wine --version` to verify macOS 27 cross-architecture entitlements / AMFI allow execution.
    public static func probeLoaderEntitlements(_ binary: URL) -> EntitlementProbeResult {
        let process = Process()
        process.executableURL = binary
        process.arguments = ["--version"]
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            return .failed(error.localizedDescription)
        }
        let deadline = Date().addingTimeInterval(8)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.04)
        }
        if process.isRunning {
            process.terminate()
            return .failed("Timeout esperando respuesta del cargador Wine ARM64.")
        }
        if process.terminationReason == .uncaughtSignal && process.terminationStatus == 9 {
            return .blockedByAMFI(exitSignal: 9)
        }
        let output = String(decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let firstLine = output.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        if process.terminationStatus == 0 {
            let parsed = firstLine.hasPrefix("wine-") ? String(firstLine.dropFirst(5)) : (firstLine.isEmpty ? "12.0" : firstLine)
            return .ok(wineVersion: parsed)
        }
        let errText = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(errText.isEmpty ? "Código de salida \(process.terminationStatus)" : String(errText.prefix(240)))
    }

    // MARK: - Command Builders

    public func baseEnvironment(
        prefix: WinePrefix,
        runtime: WineRuntime,
        logLevel: LogLevel = .standard,
        ensureHostHelpers: Bool = true
    ) -> [String: String] {
        var env: [String: String] = [
            "WINEPREFIX": prefix.path.path,
            "WINEDEBUG": logLevel.wineDebug,
            "FEX_TSOENABLED": "1",
            "WINE_4K_PAGES": "1",
        ]
        #if STEAM_LAB
        let home = AppSettings.supportDirectory.appendingPathComponent("WineHome", isDirectory: true)
        if ensureHostHelpers {
            try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        }
        env["HOME"] = home.path
        env["CFFIXED_USER_HOME"] = home.path
        env["XDG_CONFIG_HOME"] = home.appendingPathComponent(".config").path
        env["XDG_CACHE_HOME"] = home.appendingPathComponent(".cache").path
        #endif
        if runtime.hasMSync {
            env["WINEMSYNC"] = "1"
        }
        if !runtime.hasWineGecko {
            // Wine Gecko is omitted from BlackWine; disable mshtml so installers never open
            // a blocking "Wine Gecko Installer" modal prompt.
            env["WINEDLLOVERRIDES"] = "mshtml="
        }
        if enableFEXAOT {
            env.merge(FEXAOTService.environment(cacheDirectory: fexCacheDirectory)) { _, new in new }
        }
        // URLs opened by Windows apps or services (winebrowser → xdg-open) go through BlackWine's macOS URL opener.
        if ensureHostHelpers {
            if let helpers = HostIntegration.ensureURLOpener() {
                env["PATH"] = HostIntegration.path(prepending: helpers, to: ProcessInfo.processInfo.environment["PATH"])
            }
        } else {
            env["PATH"] = HostIntegration.path(
                prepending: HostIntegration.defaultHelpersDirectory,
                to: ProcessInfo.processInfo.environment["PATH"]
            )
        }
        return env
    }

    public func initializePrefixCommand(prefix: WinePrefix, runtime: WineRuntime) throws -> LaunchCommand {
        guard runtime.isNativeArm64 else { throw BlackwineError.runtimeNotArm64(path: runtime.wineBinary.path) }
        var env = baseEnvironment(prefix: prefix, runtime: runtime, logLevel: .standard)
        env["WINEDLLOVERRIDES"] = runtime.hasWineGecko ? "mscoree=" : "mscoree,mshtml="
        env["WINE_NO_WAIT_WINDOW"] = "1"
        return LaunchCommand(
            executable: runtime.wineBinary,
            arguments: ["wineboot", "--init"],
            environment: env,
            notes: ["Inicializando contenedor Windows ARM64 + FEX"]
        )
    }

    /// Locates `share/wine/mono/wine-mono-*/support/winemono-support.msi` inside `runtimeRoot`.
    public static func wineMonoSupportMSI(in runtimeRoot: URL, fileManager: FileManager = .default) -> URL? {
        let monoDir = runtimeRoot.appendingPathComponent("share/wine/mono", isDirectory: true)
        guard let entries = try? fileManager.contentsOfDirectory(
            at: monoDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        let sorted = entries.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for entry in sorted {
            let msi = entry.appendingPathComponent("support/winemono-support.msi")
            if fileManager.fileExists(atPath: msi.path) {
                return msi
            }
        }
        return nil
    }

    /// Returns `true` when Wine Gecko is bundled inside `runtimeRoot/share/wine/gecko`.
    public static func hasWineGeckoBundle(in runtimeRoot: URL, fileManager: FileManager = .default) -> Bool {
        let geckoDir = runtimeRoot.appendingPathComponent("share/wine/gecko", isDirectory: true)
        guard let entries = try? fileManager.contentsOfDirectory(
            at: geckoDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        return entries.contains { $0.lastPathComponent.hasPrefix("wine-gecko-") }
    }

    /// Installs the Wine Mono `.NET` registry & `mscorlib.dll` support MSI silently into `prefix`.
    /// Runs after `wineboot --init` so Wine's boot step can still suppress `mscoree` without triggering
    /// an interactive Wine Mono download dialog when `mscoree_private.h` version differs from `11.3.0`.
    public func installWineMonoSupportCommand(prefix: WinePrefix, runtime: WineRuntime) -> LaunchCommand? {
        guard runtime.isNativeArm64,
              let msiURL = Self.wineMonoSupportMSI(in: runtime.root) else {
            return nil
        }
        var env = baseEnvironment(prefix: prefix, runtime: runtime, logLevel: .standard)
        env["WINE_NO_WAIT_WINDOW"] = "1"
        return LaunchCommand(
            executable: runtime.wineBinary,
            arguments: ["msiexec", "/i", Self.windowsPath(for: msiURL), "/qn"],
            environment: env,
            notes: ["Instalando soporte .NET (Wine Mono) en el contenedor"]
        )
    }

    /// Ensures `prefix` is initialized (`system.reg`) and has Wine Mono `.NET` registry/GAC support
    /// (`mscorlib.dll`) installed, optionally draining `wineserver` afterwards so installers start clean.
    public func ensurePrefixReady(
        _ prefix: WinePrefix,
        runtime: WineRuntime,
        stopServicesAfterInit: Bool = false,
        run: ((LaunchCommand, String) async throws -> LaunchState)? = nil
    ) async throws {
        let execute: (LaunchCommand, String) async throws -> LaunchState = run ?? { command, _ in
            let session = LaunchSession(command: command)
            try session.start()
            return await session.waitForExit()
        }

        var didMutate = false
        if !prefix.isInitialized() || prefix.needsRuntimeUpdate(for: runtime) {
            let initCmd = try initializePrefixCommand(prefix: prefix, runtime: runtime)
            let initState = try await execute(initCmd, "init-\(prefix.name)")
            guard initState == .exited(code: 0), prefix.waitUntilInitialized() else {
                throw BlackwineError.installFailed("No se pudo preparar la instalación de \(prefix.name).")
            }
            didMutate = true
        }

        if !prefix.hasWineMonoSupport(), let monoCmd = installWineMonoSupportCommand(prefix: prefix, runtime: runtime) {
            _ = try await execute(monoCmd, "mono-\(prefix.name)")
            didMutate = true
        }

        Self.syncCoreRuntimeDLLs(into: prefix, from: runtime)
        PrefixManager.syncExternalVolumes(in: prefix)

        if stopServicesAfterInit && didMutate {
            let stopInit = LaunchSession(command: stopPrefixCommand(prefix: prefix, runtime: runtime))
            try? stopInit.start()
            _ = stopInit.waitUntilExit(timeout: 5)
            let waitInit = LaunchSession(command: waitPrefixServerCommand(prefix: prefix, runtime: runtime))
            try? waitInit.start()
            _ = waitInit.waitUntilExit(timeout: 5)
        }
    }

    /// Finds the initialized prefix that registers `Software\Classes\<scheme>\shell\open\command`,
    /// preferring prefixes in `preferredPrefixIDs` (e.g. apps in the user's library).
    public static func prefixHandlingProtocolScheme(
        _ scheme: String,
        in prefixes: [WinePrefix],
        preferredPrefixIDs: [UUID] = []
    ) -> WinePrefix? {
        let cleanScheme = scheme.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleanScheme.isEmpty else { return nil }
        let targetKey = "[software\\\\classes\\\\\(cleanScheme)\\\\shell\\\\open\\\\command]"
        let preferredOrder = Dictionary(uniqueKeysWithValues: preferredPrefixIDs.enumerated().map { ($1, $0) })
        let ordered = prefixes.filter { $0.isInitialized() }.sorted { lhs, rhs in
            let li = preferredOrder[lhs.id] ?? Int.max
            let ri = preferredOrder[rhs.id] ?? Int.max
            if li != ri { return li < ri }
            return lhs.createdAt > rhs.createdAt
        }
        return ordered.first { prefix in
            for regName in ["system.reg", "user.reg"] {
                let regURL = prefix.path.appendingPathComponent(regName)
                guard let content = try? String(contentsOf: regURL, encoding: .utf8) else { continue }
                if content.lowercased().contains(targetKey) {
                    return true
                }
            }
            return false
        }
    }

    /// Dispatches a custom URI scheme (e.g. `link2ea://…`, `origin2://…`, `ea://…`) into `prefix`
    /// via Wine's `start.exe`, which invokes `ShellExecuteExW` without `cmd.exe` splitting `&` tokens.
    public func openProtocolURLCommand(
        _ url: URL,
        prefix: WinePrefix,
        runtime: WineRuntime,
        logLevel: LogLevel = .standard
    ) throws -> LaunchCommand {
        guard runtime.isNativeArm64 else { throw BlackwineError.runtimeNotArm64(path: runtime.wineBinary.path) }
        guard prefix.isInitialized() else { throw BlackwineError.prefixNotInitialized(name: prefix.name) }
        PrefixManager.syncExternalVolumes(in: prefix)
        var env = baseEnvironment(prefix: prefix, runtime: runtime, logLevel: logLevel)
        env["WINE_NO_WAIT_WINDOW"] = "1"
        return LaunchCommand(
            executable: runtime.wineBinary,
            arguments: ["start", url.absoluteString],
            environment: env,
            waitsForChildProcesses: false,
            notes: ["Abriendo enlace \(url.scheme ?? ""):// en \(prefix.name)"]
        )
    }

    public func wineToolCommand(
        _ arguments: [String],
        prefix: WinePrefix,
        runtime: WineRuntime,
        waitsForChildren: Bool = true,
        appName: String? = nil,
        appCategory: String = "public.app-category.utilities",
        iconICNSURL: URL? = nil
    ) throws -> LaunchCommand {
        guard runtime.isNativeArm64 else { throw BlackwineError.runtimeNotArm64(path: runtime.wineBinary.path) }
        guard prefix.isInitialized() else { throw BlackwineError.prefixNotInitialized(name: prefix.name) }
        PrefixManager.syncExternalVolumes(in: prefix)
        var env = baseEnvironment(prefix: prefix, runtime: runtime, logLevel: .standard)
        env["WINE_NO_WAIT_WINDOW"] = "1"
        if let appName, !appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            env["BLACKWINE_APP_NAME"] = appName
            env["BLACKWINE_APP_CATEGORY"] = appCategory
        }
        if let iconICNSURL, FileManager.default.fileExists(atPath: iconICNSURL.path) {
            env["BLACKWINE_APP_ICON"] = iconICNSURL.path
        }
        return LaunchCommand(
            executable: runtime.wineBinary,
            arguments: arguments,
            environment: env,
            waitsForChildProcesses: waitsForChildren
        )
    }

    public func stopPrefixCommand(prefix: WinePrefix, runtime: WineRuntime) -> LaunchCommand {
        LaunchCommand(
            executable: runtime.wineserver,
            arguments: ["-k"],
            environment: ["WINEPREFIX": prefix.path.path]
        )
    }

    public func forceStopPrefixCommand(prefix: WinePrefix, runtime: WineRuntime) -> LaunchCommand {
        LaunchCommand(
            executable: runtime.wineserver,
            arguments: ["-k9"],
            environment: ["WINEPREFIX": prefix.path.path]
        )
    }

    /// Requests a graceful Wine session shutdown (`wineboot --end-session --shutdown`) so running
    /// Windows apps receive `WM_ENDSESSION` and flush state/temp markers before termination.
    public func endSessionCommand(prefix: WinePrefix, runtime: WineRuntime, force: Bool = false) -> LaunchCommand {
        var args = ["wineboot", "--end-session", "--shutdown"]
        if force {
            args.append("--force")
        }
        return LaunchCommand(
            executable: runtime.wineBinary,
            arguments: args,
            environment: [
                "WINEPREFIX": prefix.path.path,
                "WINEDEBUG": "-all",
            ],
            waitsForChildProcesses: false
        )
    }

    public func waitPrefixServerCommand(prefix: WinePrefix, runtime: WineRuntime) -> LaunchCommand {
        LaunchCommand(
            executable: runtime.wineserver,
            arguments: ["-w"],
            environment: ["WINEPREFIX": prefix.path.path]
        )
    }

    /// Pure, side-effect-free launch resolution used by both `launchCommand(...)` and
    /// `blackwinectl launch --dry-run`. Does not copy DLLs or mutate `dosdevices/`.
    public struct LaunchPlan: Equatable, Sendable {
        public var command: LaunchCommand
        public var peArchitecture: String
        public var prefixPath: String
        public var prefixInitialized: Bool
        public var hostSilicon: AppleSiliconGeneration
        public var runtimeRoot: String
    }

    public func resolveLaunchPlan(
        for app: WindowsApp,
        extraFileArguments: [URL] = [],
        prefix: WinePrefix,
        runtime: WineRuntime,
        logLevel: LogLevel = .standard,
        metricsOutputURL: URL? = nil,
        hostPID: Int32? = nil,
        requireInitializedPrefix: Bool = true,
        ensureHostHelpers: Bool = false
    ) throws -> LaunchPlan {
        // A linked game must be handed to Steam before entering this direct path.
        guard app.steamShortcut == nil else { throw SteamShortcut.Issue.unavailable }
        guard runtime.isNativeArm64 else { throw BlackwineError.runtimeNotArm64(path: runtime.wineBinary.path) }
        guard FileManager.default.isExecutableFile(atPath: runtime.wineBinary.path) else {
            throw BlackwineError.runtimeUnavailable("No se encontró \(runtime.wineBinary.path).")
        }
        let initialized = prefix.isInitialized()
        if requireInitializedPrefix {
            guard initialized else { throw BlackwineError.prefixNotInitialized(name: prefix.name) }
        }

        let exe = app.executableURL
        guard FileManager.default.fileExists(atPath: exe.path) else {
            throw BlackwineError.executableNotFound(path: exe.path)
        }
        let pe = try PEInspector.inspect(exe)
        guard !pe.isDLL else { throw BlackwineError.notAWindowsExecutable(path: exe.lastPathComponent) }
        guard pe.machine.isSupportedByBlackwine else {
            throw BlackwineError.unsupportedExecutableArchitecture(pe.machine.rawValue)
        }

        try Self.validateUserEnvironment(app.environment)

        var env = baseEnvironment(
            prefix: prefix,
            runtime: runtime,
            logLevel: logLevel,
            ensureHostHelpers: ensureHostHelpers
        )
        var notes: [String] = ["Runtime ARM64 nativo (0 % Rosetta) · PE \(pe.machine.rawValue)"]

        switch app.graphics.syncMode {
        case .automatic:
            if runtime.hasMSync { env["WINEMSYNC"] = "1" }
        case .msync:
            if runtime.hasMSync { env["WINEMSYNC"] = "1" }
        case .off:
            env.removeValue(forKey: "WINEMSYNC")
        }

        if runtime.hasDXMT {
            env["MULLION_LOG_LEVEL"] = logLevel.mullionLogLevel
            let preM4 = hostSilicon.usesPreM4Tuning
            if runtime.hasMetal4 {
                let useMetal4 = !preM4 && app.graphics.preferMetal4 && app.graphics.profile != .powerSaver
                env["DXMT_ENABLE_METAL4"] = useMetal4 ? "1" : "0"
                env["MULLION_D3D12_METAL4"] = useMetal4 ? "1" : "0"
                if useMetal4 {
                    notes.append("DXMT Metal 4 activo")
                } else if preM4 {
                    notes.append("DXMT Metal 3 optimizado para \(hostSilicon.displayName)")
                }
            }
            if runtime.hasDXMTD3D12 {
                if app.kind == .game {
                    // Preserve the D3D12 pipeline replay recipe list across shader cache version
                    // bumps on both Metal 3 (pre-M4) and Metal 4 (M4+).
                    env["MULLION_D3D12_RECIPE_CACHE"] = "1"
                }
                let hostEnv = ProcessInfo.processInfo.environment
                env["MULLION_D3D12_HOIST_ARRAY_INDEX"] = hostEnv["MULLION_D3D12_HOIST_ARRAY_INDEX"] ?? "1"
                env["MULLION_D3D12_CONVERT_GUARDS"] = hostEnv["MULLION_D3D12_CONVERT_GUARDS"] ?? "1"
            }
            if preM4 {
                env["MULLION_D3D12_RAYTRACING"] = "0"
                if app.kind == .game, runtime.hasDXMTD3D12 {
                    env["MULLION_D3D12_SINGLE_INSTANCE"] = "prepass"
                    env["MULLION_M3_MARKER_JOIN"] = "1"
                    env["MULLION_D3D12_PREDECODE_BUFFER_SRVS"] = "1"
                    env["MULLION_D3D12_PARALLEL_COMMANDS"] = "512"
                    env["MULLION_D3D12_ENCODE_THREADS"] = "4"
                    env["MULLION_D3D12_SPARSE_MASK"] = "1"
                    env["MULLION_D3D12_MASK_WEIGHTS"] = "1"
                    env["MULLION_D3D12_SIMD_SPHERE_BOUNDS"] = "1"
                    env["MULLION_M3_TAIL_STAMPS"] = "1"
                    env["MULLION_PIPELINE_REPLAY_THREADS"] = "1"
                    env["MULLION_M3_DEPTH_BATCH"] = "1"
                    env["MULLION_M3_ARCHIVE_IDLE"] = "1"
                    env["MULLION_D3D12_UNIFORM_CASES"] = "1"
                    env["MULLION_D3D12_REUSE_TEXEL_ROWS"] = "1"
                    env["MULLION_D3D12_INTERVAL_BOUNDS"] = "1"
                }
            }
            if runtime.hasFidelityFXStandIn {
                env["WINEDLLOVERRIDES"] = Self.mergeDLLOverrides(
                    env["WINEDLLOVERRIDES"],
                    adding: "amd_fidelityfx_dx12=b;amd_fidelityfx_upscaler_dx12=b"
                )
                notes.append("FSR 3.1 → MetalFX Temporal activo")
            }
            if app.graphics.metalFXUpscaling {
                env["MULLION_METALFX_SPATIAL_SWAPCHAIN"] = "1"
            }
            let frameGenDebugDisabled =
                app.environment["BLACKWINE_DISABLE_FRAMEGEN"] == "1" ||
                app.environment["ALLOY_FRAMEGEN"] == "0" ||
                ProcessInfo.processInfo.environment["BLACKWINE_DISABLE_FRAMEGEN"] == "1"
            // Alloy FrameGen is opt-in only for now due to visual glitches; keep OFF by default
            // even for existing library entries that stored frameGeneration: true.
            let frameGenOptIn =
                app.environment["BLACKWINE_ENABLE_FRAMEGEN"] == "1" ||
                app.environment["ALLOY_FRAMEGEN"] == "1" ||
                ProcessInfo.processInfo.environment["BLACKWINE_ENABLE_FRAMEGEN"] == "1"
            let wantsFrameGen = !frameGenDebugDisabled && frameGenOptIn
            // Pace immediate presents only. Frame generation supplies its own cadence.
            // Per-app environment overrides are applied below.
            if preM4, app.kind == .game, runtime.hasDXMTD3D12, !wantsFrameGen {
                env["MULLION_FRAME_PACING"] = "1"
            }
            if wantsFrameGen {
                if runtime.hasAlloyFrameGen {
                    let fgPath = runtime.alloyFrameGenDylib.path
                    if let existing = env["DYLD_INSERT_LIBRARIES"], !existing.isEmpty {
                        env["DYLD_INSERT_LIBRARIES"] = "\(existing):\(fgPath)"
                    } else {
                        env["DYLD_INSERT_LIBRARIES"] = fgPath
                    }
                    env["ALLOY_FRAMEGEN"] = "1"
                    notes.append("Frame Generation activo (Alloy Metal)")
                } else if runtime.hasFidelityFXStandIn {
                    env["MULLION_CONFIG"] = "d3d12.enableFrameGeneration=True"
                }
            }
            if runtime.hasDXMTD3D12, let keepMB = Self.recommendedKeepMemoryMB(profile: app.graphics.profile) {
                env["BLACKWINE_KEEP_MEMORY_MB"] = String(keepMB)
            }
        }

        if app.graphics.metalHUD {
            env["MTL_HUD_ENABLED"] = "1"
            env["MTL_HUD_EXTRA_ELEMENTS"] = "layerscale"
        }

        // Present the Windows app in the macOS Dock, Cmd+Tab, and Menu Bar with its own name & icon.
        env["WINE_NO_WAIT_WINDOW"] = "1"
        env["BLACKWINE_APP_NAME"] = app.name
        env["BLACKWINE_APP_CATEGORY"] = app.kind == .game
            ? "public.app-category.games"
            : "public.app-category.utilities"
        env["BLACKWINE_CHILD_CATEGORY"] = "public.app-category.games"
        if let icns = Self.resolveAppIconICNS(for: app) {
            env["BLACKWINE_APP_ICON"] = icns.path
        }
        if let hostPID {
            env["BLACKWINE_NO_DOCK"] = "1"
            env["BLACKWINE_HOST_DOCK"] = "1"
            env["BLACKWINE_HOST_PID"] = String(hostPID)
        }
        if let metricsOutputURL {
            env["BLACKWINE_METRICS_OUT"] = metricsOutputURL.path
        }

        for (k, v) in app.environment {
            if k == "WINEDLLOVERRIDES" {
                var merged = v
                if !runtime.hasWineGecko, !merged.lowercased().contains("mshtml") {
                    merged = Self.mergeDLLOverrides(merged, adding: "mshtml=")
                }
                if runtime.hasFidelityFXStandIn, !merged.lowercased().contains("amd_fidelityfx_dx12") {
                    merged = Self.mergeDLLOverrides(merged, adding: "amd_fidelityfx_dx12=b")
                }
                if runtime.hasFidelityFXStandIn, !merged.lowercased().contains("amd_fidelityfx_upscaler_dx12") {
                    merged = Self.mergeDLLOverrides(merged, adding: "amd_fidelityfx_upscaler_dx12=b")
                }
                env[k] = merged
            } else {
                env[k] = v
            }
        }

        var appArgs = app.arguments
        for fileURL in extraFileArguments {
            appArgs.append(Self.windowsPath(for: fileURL))
        }
        let compat = AppCompatibility.adjust(arguments: appArgs, executable: exe)
        notes.append(contentsOf: compat.notes)

        // Launch via `start /wait /unix` so the entitled wine.app loader spawns the target
        // Windows executable via ntdll's spawn_loader() with 4 KiB pages (posix_spawnattr_set_4k_page_size_np).
        // Running the target directly in the initial 16 KiB wine.app process fails on PE binaries
        // with 4 KiB IMAGE_SCN_MEM_SHARED|IMAGE_SCN_MEM_WRITE sections (e.g. Spider-Man Remastered).
        let command = LaunchCommand(
            executable: runtime.wineBinary,
            arguments: ["start", "/wait", "/unix", exe.path] + compat.arguments,
            environment: env,
            workingDirectory: Self.resolvedWorkingDirectory(for: app),
            waitsForChildProcesses: compat.waitsForChildProcesses,
            notes: notes
        )
        return LaunchPlan(
            command: command,
            peArchitecture: pe.machine.rawValue,
            prefixPath: prefix.path.path,
            prefixInitialized: initialized,
            hostSilicon: hostSilicon,
            runtimeRoot: runtime.root.path
        )
    }

    public func launchCommand(
        for app: WindowsApp,
        extraFileArguments: [URL] = [],
        prefix: WinePrefix,
        runtime: WineRuntime,
        logLevel: LogLevel = .standard,
        metricsOutputURL: URL? = nil,
        hostPID: Int32? = nil
    ) throws -> LaunchCommand {
        let plan = try resolveLaunchPlan(
            for: app,
            extraFileArguments: extraFileArguments,
            prefix: prefix,
            runtime: runtime,
            logLevel: logLevel,
            metricsOutputURL: metricsOutputURL,
            hostPID: hostPID,
            requireInitializedPrefix: true,
            ensureHostHelpers: true
        )
        Self.syncCoreRuntimeDLLs(into: prefix, from: runtime)
        PrefixManager.syncExternalVolumes(in: prefix)
        return plan.command
    }

    /// The `.lnk` working directory when it still exists, otherwise the executable's folder
    /// (Wine maps the Unix cwd inside `drive_c` to the Windows current directory).
    public static func resolvedWorkingDirectory(for app: WindowsApp) -> URL {
        var isDir: ObjCBool = false
        if let wd = app.workingDirectory,
           FileManager.default.fileExists(atPath: wd.path, isDirectory: &isDir), isDir.boolValue {
            return wd
        }
        return app.executableURL.deletingLastPathComponent()
    }

    public func cleanupOrphanedPrefixProcessesIfIdle(prefix: WinePrefix, runtime: WineRuntime) {
        let prefixPath = prefix.path.path
        guard prefix.sharedWindows != true,
              !PrefixProcessInspector.hasInteractiveProcess(inPrefix: prefixPath),
              !PrefixProcessInspector.processes(inPrefix: prefixPath).isEmpty else {
            return
        }
        let killSession = LaunchSession(command: stopPrefixCommand(prefix: prefix, runtime: runtime))
        try? killSession.start()
        killSession.waitUntilExit(timeout: 2.0)
        if !PrefixProcessInspector.processes(inPrefix: prefixPath).isEmpty {
            let forceKill = LaunchSession(command: forceStopPrefixCommand(prefix: prefix, runtime: runtime))
            try? forceKill.start()
            forceKill.waitUntilExit(timeout: 1.5)
            PrefixProcessInspector.terminateRemainingProcesses(inPrefix: prefixPath, grace: 1.0)
        }
        PrefixManager.clearStaleCrashMarkers(in: prefix)
    }

    public static func resolveAppIconICNS(for app: WindowsApp) -> URL? {
        let fm = FileManager.default
        if let shortcut = app.shortcutAppPath {
            let icns = shortcut.appendingPathComponent("Contents/Resources/AppIcon.icns")
            if fm.fileExists(atPath: icns.path) { return icns }
        }
        let cached = AppSettings.cachesDirectory.appendingPathComponent("icons/\(app.id.uuidString).icns")
        if fm.fileExists(atPath: cached.path) { return cached }
        return Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
    }

    /// Returns the default Mullion memory-keeper budget (in MiB), or `nil` to keep it disabled.
    /// Pinning gigabytes with `mlock` by default on <= 16 GiB unified-memory Macs competes directly
    /// with Metal's GPU working set and can exhaust wired RAM under heavy D3D12 titles; users can
    /// still opt in per app via `BLACKWINE_KEEP_MEMORY_MB`.
    public static func recommendedKeepMemoryMB(
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory,
        profile: PerformanceProfile
    ) -> Int? {
        _ = (physicalMemoryBytes, profile)
        return nil
    }

    /// Syncs core FEX and Mullion/DXMT PE DLLs from the active runtime into an existing prefix's
    /// `drive_c/windows/system32` when missing, different size, or newer — so runtime updates
    /// (like FEX or Mullion fixes) take effect immediately without a full `wineboot --init`.
    @discardableResult
    public static func syncCoreRuntimeDLLs(
        into prefix: WinePrefix,
        from runtime: WineRuntime,
        fileManager: FileManager = .default
    ) -> Int {
        let system32 = prefix.system32
        guard fileManager.fileExists(atPath: system32.path) else { return 0 }
        let coreDLLs = [
            "libarm64ecfex.dll",
            "libwow64fex.dll",
            "d3d12core.dll",
            "d3d12.dll",
            "d3d11.dll",
            "d3d10core.dll",
            "dxgi.dll",
            "amd_fidelityfx_dx12.dll",
            "amd_fidelityfx_upscaler_dx12.dll",
            "nvapi64.dll",
        ]
        var updated = 0
        for name in coreDLLs {
            let src = runtime.aarch64WindowsDir.appendingPathComponent(name)
            guard let srcAttrs = try? fileManager.attributesOfItem(atPath: src.path),
                  let srcSize = srcAttrs[.size] as? NSNumber,
                  let srcMtime = srcAttrs[.modificationDate] as? Date else { continue }
            let dst = system32.appendingPathComponent(name)
            if let dstAttrs = try? fileManager.attributesOfItem(atPath: dst.path),
               let dstSize = dstAttrs[.size] as? NSNumber,
               let dstMtime = dstAttrs[.modificationDate] as? Date,
               dstSize == srcSize,
               abs(dstMtime.timeIntervalSince(srcMtime)) < 1.0 {
                continue
            }
            let tmp = system32.appendingPathComponent(".\(name).\(UUID().uuidString).tmp")
            do {
                try fileManager.copyItem(at: src, to: tmp)
                _ = try fileManager.replaceItemAt(dst, withItemAt: tmp)
                updated += 1
            } catch {
                try? fileManager.removeItem(at: tmp)
            }
        }
        return updated
    }

    public static func mergeDLLOverrides(_ existing: String?, adding entry: String) -> String {
        guard let existing, !existing.isEmpty else { return entry }
        return "\(existing);\(entry)"
    }

    public static func windowsPath(for url: URL) -> String {
        "Z:" + url.standardizedFileURL.path.replacingOccurrences(of: "/", with: "\\")
    }

    public static func validateUserEnvironment(_ environment: [String: String]) throws {
        let blocked = ["DYLD_", "LD_"]
        let managed: Set<String> = ["WINEPREFIX", "WINEDEBUG", "BLACKWINE_METRICS_OUT"]
        for key in environment.keys {
            guard key.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil else {
                throw BlackwineError.invalidEnvironmentKey(key)
            }
            if blocked.contains(where: { key.uppercased().hasPrefix($0) }) || managed.contains(key) {
                throw BlackwineError.blockedEnvironmentKey(key)
            }
        }
    }
}
