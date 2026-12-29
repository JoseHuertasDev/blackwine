// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import os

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

    private static let logger = Logger(subsystem: "io.blackwine.app", category: "FEXAOTService")

    public let cacheDirectory: URL
    public let compilerTimeoutSeconds: Double
    public private(set) var state: FEXAOTState = .idle
    public private(set) var lastPreseedError: String?
    private var scheduledTask: Task<Void, Never>?
    private var activeProcess: ProcessBox?
    private var runGeneration: UInt64 = 0
    private let pythonExecutable: URL?
    private let pythonSearchCandidates: [URL]
    private let preseedScriptURL: URL?
    private let onStateChange: (@Sendable (FEXAOTState) -> Void)?

    public init(
        cacheDirectory: URL = FEXAOTService.defaultCacheDirectory,
        compilerTimeoutSeconds: Double = 120.0,
        pythonExecutable: URL? = nil,
        pythonSearchCandidates: [URL] = FEXAOTService.defaultPython3Candidates,
        preseedScriptURL: URL? = nil,
        onStateChange: (@Sendable (FEXAOTState) -> Void)? = nil
    ) {
        self.cacheDirectory = cacheDirectory
        self.compilerTimeoutSeconds = compilerTimeoutSeconds
        self.pythonExecutable = pythonExecutable
        self.pythonSearchCandidates = pythonSearchCandidates
        self.preseedScriptURL = preseedScriptURL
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
        runGeneration &+= 1
        scheduledTask?.cancel()
        scheduledTask = nil
        if let proc = activeProcess {
            activeProcess = nil
            proc.terminate()
        }
        if case .optimizing = state {
            updateState(.idle)
        }
    }

    private func isRunCancelled(_ generation: UInt64) -> Bool {
        Task.isCancelled || runGeneration != generation
    }

    private func finishIfCancelled(_ generation: UInt64) -> Bool {
        guard isRunCancelled(generation) else { return false }
        if runGeneration == generation {
            updateState(.idle)
        }
        return true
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
        if let priorProcess = activeProcess {
            activeProcess = nil
            priorProcess.terminate()
        }
        runGeneration &+= 1
        let generation = runGeneration
        lastPreseedError = nil

        guard let compiler = Self.locateOfflineCompiler(in: runtime) else {
            updateState(.skipped("FEXOfflineCompiler64.exe aún no está en el runtime"))
            return
        }

        let fileManager = FileManager.default
        let newCodemapDir = cacheDirectory.appendingPathComponent("codemap/new", isDirectory: true)
        try? fileManager.createDirectory(at: newCodemapDir, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: cacheDirectory.appendingPathComponent("cache"), withIntermediateDirectories: true)
        Self.importPrefixCodemaps(from: prefix, into: newCodemapDir)

        // Step 1: Optional PE64 `.pdata` pre-seeding script before offline AOT compilation.
        if let executable = targetExecutable {
            let isNonX64PE = (try? PEInspector.inspect(executable)).map { $0.machine != .x64 } ?? false
            if !isNonX64PE {
                if let preseedScript = preseedScriptURL ?? Self.locatePreseedScript() {
                    if let python = pythonExecutable ?? Self.locatePython3(candidates: pythonSearchCandidates) {
                        if finishIfCancelled(generation) { return }
                        updateState(.optimizing("Pre-sembrando mapa de código (.pdata) para \(executable.lastPathComponent)…"))
                        let preseedResult = await runLowPriority(
                            executable: python,
                            arguments: Self.preseedArguments(
                                script: preseedScript,
                                executable: executable,
                                prefix: prefix,
                                cacheDirectory: cacheDirectory
                            ),
                            environment: Self.environment(cacheDirectory: cacheDirectory),
                            timeoutSeconds: compilerTimeoutSeconds,
                            generation: generation
                        )
                        if finishIfCancelled(generation) { return }
                        if preseedResult.exitCode != 0 {
                            let message = Self.formatProcessFailure(prefix: "FEX .pdata pre-seed failed", result: preseedResult)
                            lastPreseedError = message
                            Self.logger.error("\(message, privacy: .public)")
                        }
                    } else {
                        Self.logger.notice("Python 3 not found; skipping optional FEX .pdata pre-seeding")
                    }
                } else {
                    Self.logger.notice("FEX .pdata pre-seed script not found; skipping optional pre-seeding")
                }
            }
        }

        if finishIfCancelled(generation) { return }

        // Step 2: Compile pending or ready codemaps with FEXOfflineCompiler64.exe.
        let statsBefore = cacheStats()
        guard statsBefore.pendingCodeMaps > 0 || statsBefore.readyCodeMaps > 0 else {
            if let preseedError = lastPreseedError {
                updateState(.failed(preseedError))
            } else {
                updateState(.skipped("Sin nuevos mapas de código FEX por compilar"))
            }
            return
        }

        updateState(.optimizing("Optimizando caché FEX AOT en segundo plano…"))
        var compilerEnvironment = Self.environment(cacheDirectory: cacheDirectory)
        compilerEnvironment["WINEPREFIX"] = prefix.path.path
        compilerEnvironment["WINEDEBUG"] = "-all"
        compilerEnvironment["WINE_NO_WAIT_WINDOW"] = "1"
        compilerEnvironment["BLACKWINE_NO_DOCK"] = "1"
        if runtime.hasMSync { compilerEnvironment["WINEMSYNC"] = "1" }

        let compilerResult = await runLowPriority(
            executable: runtime.wineBinary,
            arguments: [compiler.path, "process-all"],
            environment: compilerEnvironment,
            timeoutSeconds: compilerTimeoutSeconds,
            generation: generation
        )

        if finishIfCancelled(generation) { return }
        if compilerResult.exitCode == 0 {
            let after = cacheStats()
            updateState(.completed(compiledCount: after.compiledCaches, at: Date()))
        } else {
            let message = Self.formatProcessFailure(prefix: "FEXOfflineCompiler failed", result: compilerResult)
            Self.logger.error("\(message, privacy: .public)")
            updateState(.failed(message))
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

    public static func preseedArguments(
        script: URL,
        executable: URL,
        prefix: WinePrefix,
        cacheDirectory: URL
    ) -> [String] {
        [
            script.path,
            "--prefix", prefix.path.path,
            "--cache-dir", cacheDirectory.path,
            executable.path,
        ]
    }

    public static func locatePreseedScript(
        resourceURL: URL? = Bundle.main.resourceURL,
        executableURL: URL? = Bundle.main.executableURL,
        parentAppPath: String? = Bundle.main.object(forInfoDictionaryKey: "BlackwineParentAppPath") as? String,
        currentDirectoryURL: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
        fallbackAppURLs: [URL] = [
            URL(fileURLWithPath: "/Applications/BlackWine.app", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/BlackWine.app", isDirectory: true),
        ]
    ) -> URL? {
        let fileManager = FileManager.default
        let scriptRelativePath = "scripts/fex-preseed-pdata.py"
        var candidates: [URL] = []
        if let resourceURL {
            candidates.append(resourceURL.appendingPathComponent(scriptRelativePath))
        }
        if let executableURL {
            // Supports CLI tools inside Contents/MacOS/ (e.g. blackwinectl) where Bundle.main.resourceURL is Contents/MacOS.
            let siblingResources = executableURL
                .resolvingSymlinksInPath()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Resources/\(scriptRelativePath)")
            candidates.append(siblingResources)
        }
        if let parentAppPath, !parentAppPath.isEmpty {
            let parentScript = URL(fileURLWithPath: parentAppPath, isDirectory: true)
                .appendingPathComponent("Contents/Resources/\(scriptRelativePath)")
            candidates.append(parentScript)
        }
        candidates.append(currentDirectoryURL.appendingPathComponent(scriptRelativePath))
        candidates.append(currentDirectoryURL.deletingLastPathComponent().appendingPathComponent(scriptRelativePath))
        for appURL in fallbackAppURLs {
            candidates.append(appURL.appendingPathComponent("Contents/Resources/\(scriptRelativePath)"))
        }
        return candidates.first { fileManager.fileExists(atPath: $0.path) }
    }

    // Deliberately excludes `/usr/bin/python3`, which on clean macOS is an `xcrun` shim that pops up a CLT install dialog.
    public static let defaultPython3Candidates: [URL] = [
        URL(fileURLWithPath: "/opt/homebrew/bin/python3"),
        URL(fileURLWithPath: "/usr/local/bin/python3"),
        URL(fileURLWithPath: "/Library/Frameworks/Python.framework/Versions/Current/bin/python3"),
        URL(fileURLWithPath: "/Library/Developer/CommandLineTools/usr/bin/python3"),
        URL(fileURLWithPath: "/Applications/Xcode.app/Contents/Developer/usr/bin/python3"),
    ]

    public static func locatePython3(
        candidates: [URL] = FEXAOTService.defaultPython3Candidates
    ) -> URL? {
        let fileManager = FileManager.default
        return candidates.first { fileManager.isExecutableFile(atPath: $0.path) }
    }

    private struct ProcessResult: Sendable {
        let exitCode: Int32
        let standardError: String
    }

    private static func formatProcessFailure(prefix: String, result: ProcessResult) -> String {
        let detail = result.standardError
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .last { !$0.isEmpty }
        if let detail {
            return "\(prefix) (exit \(result.exitCode)): \(detail)"
        }
        return "\(prefix) (exit \(result.exitCode))"
    }

    private final class ProcessBox: @unchecked Sendable {
        let process: Process

        init(_ process: Process) {
            self.process = process
        }

        func terminate() {
            guard process.isRunning else { return }
            let pid = process.processIdentifier
            process.terminate()
            Task.detached(priority: .utility) { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                if let proc = self?.process, proc.isRunning, pid > 0 {
                    kill(pid, SIGKILL)
                }
            }
        }
    }

    private func runLowPriority(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        timeoutSeconds: Double,
        generation: UInt64
    ) async -> ProcessResult {
        if isRunCancelled(generation) { return ProcessResult(exitCode: -1, standardError: "") }

        let fileManager = FileManager.default
        let standardErrorURL = fileManager.temporaryDirectory.appendingPathComponent("bw-fex-aot-stderr-\(UUID().uuidString).log")
        fileManager.createFile(atPath: standardErrorURL.path, contents: nil)
        defer { try? fileManager.removeItem(at: standardErrorURL) }
        let standardErrorHandle = try? FileHandle(forWritingTo: standardErrorURL)

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        var mergedEnvironment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("DYLD_") && !$0.key.hasPrefix("LD_") }
        mergedEnvironment.merge(environment) { _, new in new }
        process.environment = mergedEnvironment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = standardErrorHandle ?? FileHandle.nullDevice
        process.qualityOfService = .utility

        let box = ProcessBox(process)
        activeProcess = box
        defer {
            if activeProcess === box {
                activeProcess = nil
            }
        }

        let watchdog: Task<Void, Never>? = timeoutSeconds > 0 ? Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            guard !Task.isCancelled else { return }
            box.terminate()
        } : nil
        defer { watchdog?.cancel() }

        let resumed = OSAllocatedUnfairLock(initialState: false)
        let exitCode = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let finish: @Sendable (Int32) -> Void = { code in
                    let shouldResume = resumed.withLock { already in
                        if already { return false }
                        already = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(returning: code)
                    }
                }

                process.terminationHandler = { finishedProcess in
                    finish(finishedProcess.terminationStatus)
                }

                do {
                    try process.run()
                    try? standardErrorHandle?.close()
                    if Task.isCancelled {
                        box.terminate()
                    }
                } catch {
                    try? standardErrorHandle?.close()
                    process.terminationHandler = nil
                    finish(-1)
                }
            }
        } onCancel: {
            box.terminate()
        }

        let standardErrorText: String
        if let readHandle = try? FileHandle(forReadingFrom: standardErrorURL),
           let data = try? readHandle.read(upToCount: 4096) {
            try? readHandle.close()
            standardErrorText = String(decoding: data, as: UTF8.self)
        } else {
            standardErrorText = ""
        }
        return ProcessResult(exitCode: exitCode, standardError: standardErrorText)
    }

    private func updateState(_ newState: FEXAOTState) {
        state = newState
        onStateChange?(newState)
    }
}
