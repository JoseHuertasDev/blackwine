// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct FEXCacheStats: Equatable, Sendable {
    public var pendingCodeMaps: Int
    public var readyCodeMaps: Int
    public var compiledCaches: Int
    public var totalBytes: Int64

    public init(pendingCodeMaps: Int = 0, readyCodeMaps: Int = 0, compiledCaches: Int = 0, totalBytes: Int64 = 0) {
        self.pendingCodeMaps = pendingCodeMaps
        self.readyCodeMaps = readyCodeMaps
        self.compiledCaches = compiledCaches
        self.totalBytes = totalBytes
    }
}

public enum FEXAOTState: Equatable, Sendable {
    case idle
    case optimizing(String)
    case completed(compiledCount: Int, at: Date)
    case skipped(String)
    case failed(String)
}

/// Manages FEX persistent AOT code caching (`FEX_ENABLECODECACHINGWIP=1`, `FEX_TSOENABLED=1`)
/// and runs `FEXOfflineCompiler64.exe process-all` (plus `scripts/fex-preseed-pdata.py` when present)
/// in the background at low priority without blocking the user.
public actor FEXAOTService {
    public static var defaultCacheDirectory: URL {
        AppSettings.cachesDirectory.appendingPathComponent("fex", isDirectory: true)
    }

    /// Converts a macOS cache directory URL into the Windows `Z:\...\ ` path FEX expects in `FEX_APP_CACHE_LOCATION`.
    public static func windowsCachePath(for cacheDirectory: URL) -> String {
        let win = "Z:" + cacheDirectory.standardizedFileURL.path.replacingOccurrences(of: "/", with: "\\")
        return win.hasSuffix("\\") ? win : win + "\\"
    }

    public static func environment(cacheDirectory: URL = defaultCacheDirectory) -> [String: String] {
        [
            "FEX_ENABLECODECACHINGWIP": "1",
            "FEX_TSOENABLED": "1",
            "FEX_APP_CACHE_LOCATION": windowsCachePath(for: cacheDirectory),
            "FEX_APP_DATA_LOCATION": cacheDirectory.path,
        ]
    }

    public let cacheDirectory: URL
    public private(set) var state: FEXAOTState = .idle
    private var scheduledTask: Task<Void, Never>?
    private var activeProcess: Process?
    private let onStateChange: (@Sendable (FEXAOTState) -> Void)?

    public init(
        cacheDirectory: URL = FEXAOTService.defaultCacheDirectory,
        onStateChange: (@Sendable (FEXAOTState) -> Void)? = nil
    ) {
        self.cacheDirectory = cacheDirectory
        self.onStateChange = onStateChange
    }

    public nonisolated func cacheStats() -> FEXCacheStats {
        let fm = FileManager.default
        let newDir = cacheDirectory.appendingPathComponent("codemap/new")
        let readyDir = cacheDirectory.appendingPathComponent("codemap/ready")
        let cacheDir = cacheDirectory.appendingPathComponent("cache")

        let pending = ((try? fm.contentsOfDirectory(at: newDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "bin" }.count
        let ready = ((try? fm.contentsOfDirectory(at: readyDir, includingPropertiesForKeys: nil)) ?? []).count
        let cacheFiles = (try? fm.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let totalBytes = cacheFiles.reduce(Int64(0)) { acc, url in
            acc + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return FEXCacheStats(pendingCodeMaps: pending, readyCodeMaps: ready, compiledCaches: cacheFiles.count, totalBytes: totalBytes)
    }

    /// Cancels any background AOT pass cleanly (called when a foreground app starts or blackwine quits).
    public func cancelIfRunning() {
        scheduledTask?.cancel()
        scheduledTask = nil
        if let proc = activeProcess, proc.isRunning {
            proc.terminate()
        }
        activeProcess = nil
    }

    /// Schedules a debounced, low-priority AOT compilation pass after installation or app exit.
    public func scheduleCompilation(
        prefix: WinePrefix,
        runtime: WineRuntime,
        targetExecutable: URL? = nil,
        debounceSeconds: Double = 3.0,
        isAnyAppRunning: @escaping @Sendable () -> Bool = { false }
    ) {
        scheduledTask?.cancel()
        scheduledTask = Task(priority: .utility) { [weak self] in
            if debounceSeconds > 0 {
                try? await Task.sleep(for: .seconds(debounceSeconds))
            }
            guard !Task.isCancelled, let self else { return }
            if isAnyAppRunning() {
                await self.updateState(.skipped("Pospuesto mientras hay una app activa"))
                return
            }
            await self.runNow(prefix: prefix, runtime: runtime, targetExecutable: targetExecutable)
        }
    }

    public func runNow(prefix: WinePrefix, runtime: WineRuntime, targetExecutable: URL? = nil) async {
        let fm = FileManager.default
        let newCodemapDir = cacheDirectory.appendingPathComponent("codemap/new", isDirectory: true)
        try? fm.createDirectory(at: newCodemapDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: cacheDirectory.appendingPathComponent("cache"), withIntermediateDirectories: true)
        Self.importPrefixCodemaps(from: prefix, into: newCodemapDir)

        // Step 1: Optional PE `.pdata` pre-seeding script if present in the repo/bundle.
        if let exe = targetExecutable, let preseedScript = Self.locatePreseedScript() {
            updateState(.optimizing("Pre-sembrando mapa de código (.pdata) para \(exe.lastPathComponent)…"))
            _ = runLowPriority(
                executable: URL(fileURLWithPath: "/usr/bin/python3"),
                arguments: [preseedScript.path, exe.path],
                environment: Self.environment(cacheDirectory: cacheDirectory)
            )
            if Task.isCancelled { return }
        }

        // Step 2: Check whether there are pending codemaps or FEXOfflineCompiler64.exe is available.
        let statsBefore = cacheStats()
        guard let compiler = Self.locateOfflineCompiler(in: runtime) else {
            updateState(.skipped("FEXOfflineCompiler64.exe aún no está en el runtime"))
            return
        }
        guard statsBefore.pendingCodeMaps > 0 || statsBefore.readyCodeMaps > 0 else {
            updateState(.skipped("Sin nuevos mapas de código FEX por compilar"))
            return
        }

        updateState(.optimizing("Optimizando caché FEX AOT en segundo plano…"))
        var env = Self.environment(cacheDirectory: cacheDirectory)
        env["WINEPREFIX"] = prefix.path.path
        env["WINEDEBUG"] = "-all"
        if runtime.hasMSync { env["WINEMSYNC"] = "1" }

        let status = runLowPriority(
            executable: runtime.wineBinary,
            arguments: [compiler.path, "process-all"],
            environment: env
        )

        if Task.isCancelled {
            updateState(.idle)
            return
        }
        if status == 0 {
            let after = cacheStats()
            updateState(.completed(compiledCount: after.compiledCaches, at: Date()))
        } else {
            updateState(.failed("FEXOfflineCompiler finalizó con código \(status)"))
        }
    }

    /// Moves any legacy codemaps written under a prefix's `AppData/Local/fex-emu/codemap/new`
    /// (before `FEX_APP_CACHE_LOCATION` was wired) into the shared cache directory so offline AOT compiles them.
    public static func importPrefixCodemaps(from prefix: WinePrefix, into destinationDir: URL) {
        let fm = FileManager.default
        let usersDir = prefix.driveC.appendingPathComponent("users", isDirectory: true)
        guard let users = try? fm.contentsOfDirectory(at: usersDir, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        for userDir in users {
            let legacyDir = userDir.appendingPathComponent("AppData/Local/fex-emu/codemap/new", isDirectory: true)
            guard let files = try? fm.contentsOfDirectory(at: legacyDir, includingPropertiesForKeys: nil) else { continue }
            for file in files where file.pathExtension == "bin" {
                let target = destinationDir.appendingPathComponent(file.lastPathComponent)
                if !fm.fileExists(atPath: target.path) {
                    try? fm.moveItem(at: file, to: target)
                }
            }
        }
    }

    public static func locateOfflineCompiler(in runtime: WineRuntime) -> URL? {
        let fm = FileManager.default
        let candidates = [
            runtime.aarch64WindowsDir.appendingPathComponent("FEXOfflineCompiler64.exe"),
            runtime.root.appendingPathComponent("bin/FEXOfflineCompiler64.exe"),
        ]
        return candidates.first { fm.fileExists(atPath: $0.path) }
    }

    public static func locatePreseedScript() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let res = Bundle.main.resourceURL?.appendingPathComponent("scripts/fex-preseed-pdata.py") {
            candidates.append(res)
        }
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        candidates.append(cwd.appendingPathComponent("scripts/fex-preseed-pdata.py"))
        candidates.append(cwd.deletingLastPathComponent().appendingPathComponent("scripts/fex-preseed-pdata.py"))
        return candidates.first { fm.fileExists(atPath: $0.path) }
    }

    private func runLowPriority(executable: URL, arguments: [String], environment: [String: String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nice")
        process.arguments = ["-n", "15", executable.path] + arguments
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("DYLD_") && !$0.key.hasPrefix("LD_") }
        env.merge(environment) { _, new in new }
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = .utility
        activeProcess = process
        defer { activeProcess = nil }
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }

    private func updateState(_ newState: FEXAOTState) {
        state = newState
        onStateChange?(newState)
    }
}
