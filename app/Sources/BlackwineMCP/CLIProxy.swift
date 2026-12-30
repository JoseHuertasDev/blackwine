// SPDX-License-Identifier: GPL-3.0-or-later

import BlackwineCore
import Foundation
import Synchronization

struct ProxyConfig: Sendable {
    let cliURL: URL
    let allowWritesOverride: Bool?
    let redactLogsOverride: Bool?

    func currentSettings() -> AppSettings {
        let url = AppSettings.supportDirectory.appendingPathComponent("settings.json")
        return JSONFileStore<AppSettings>(fileURL: url).load(default: AppSettings())
    }

    var allowWrites: Bool {
        if let allowWritesOverride { return allowWritesOverride }
        if ProcessInfo.processInfo.environment["BLACKWINE_MCP_ALLOW_WRITES"] == "1" { return true }
        return currentSettings().mcpAllowWrites
    }

    var redactLogs: Bool {
        if let redactLogsOverride { return redactLogsOverride }
        if ProcessInfo.processInfo.environment["BLACKWINE_MCP_NO_REDACT"] == "1" { return false }
        return currentSettings().mcpRedactLogs
    }
}

struct ProxyResult: Sendable {
    let exitCode: Int32
    let output: String
    let isError: Bool
}

enum CLIProxy {
    static func resolveCLI(explicitPath: String? = nil) -> URL? {
        let fm = FileManager.default
        if let explicitPath, !explicitPath.isEmpty, fm.isExecutableFile(atPath: explicitPath) {
            return URL(fileURLWithPath: explicitPath)
        }
        if let envPath = ProcessInfo.processInfo.environment["BLACKWINE_CTL"],
           !envPath.isEmpty,
           fm.isExecutableFile(atPath: envPath) {
            return URL(fileURLWithPath: envPath)
        }
        // Prefer sibling binary next to `blackwine-mcp` (works both in `.build/` and inside `BlackWine.app/Contents/MacOS/`).
        if let exec = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            let sibling = exec.deletingLastPathComponent().appendingPathComponent("blackwinectl")
            if fm.isExecutableFile(atPath: sibling.path) {
                return sibling
            }
        }
        return AgentIntegrationInstaller.locateBinary(named: "blackwinectl")
    }

    /// Invokes `blackwinectl` directly via `Process` (never a shell) and returns its stdout JSON.
    static func run(config: ProxyConfig, arguments: [String], timeoutSeconds: Double = 60) -> ProxyResult {
        for arg in arguments where arg.contains("\0") {
            return ProxyResult(exitCode: 2, output: #"{"ok":false,"error":{"code":"invalid_argument","message":"Arguments cannot contain NUL bytes."}}"#, isError: true)
        }

        let process = Process()
        process.executableURL = config.cliURL
        // Always place global --json BEFORE any subcommand or `--` passthrough delimiter.
        process.arguments = ["--json"] + arguments
        process.environment = ProcessInfo.processInfo.environment
        process.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do {
            try process.run()
        } catch {
            return ProxyResult(
                exitCode: 1,
                output: "Failed to launch blackwinectl at \(config.cliURL.path): \(error.localizedDescription)",
                isError: true
            )
        }

        // Drain both pipes as the CLI runs. Waiting for exit first deadlocks
        // when a session history or memory response fills the pipe buffer.
        let readers = DispatchGroup()
        let stdoutData = Mutex(Data())
        let stderrData = Mutex(Data())
        DispatchQueue.global().async(group: readers) {
            let bytes = outPipe.fileHandleForReading.readDataToEndOfFile()
            stdoutData.withLock { $0 = bytes }
        }
        DispatchQueue.global().async(group: readers) {
            let bytes = errPipe.fileHandleForReading.readDataToEndOfFile()
            stderrData.withLock { $0 = bytes }
        }
        DispatchQueue.global().async(group: readers) { process.waitUntilExit() }
        if readers.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            if process.isRunning { process.terminate() }
            return ProxyResult(
                exitCode: 124,
                output: "blackwinectl timed out after \(Int(timeoutSeconds))s.",
                isError: true
            )
        }

        let stdout = stdoutData.withLock { String(decoding: $0, as: UTF8.self) }.trimmingCharacters(in: .whitespacesAndNewlines)
        let stderr = stderrData.withLock { String(decoding: $0, as: UTF8.self) }.trimmingCharacters(in: .whitespacesAndNewlines)

        let body = stdout.isEmpty ? stderr : stdout
        return ProxyResult(
            exitCode: process.terminationStatus,
            output: body.isEmpty ? "{}" : body,
            isError: process.terminationStatus != 0
        )
    }
}
