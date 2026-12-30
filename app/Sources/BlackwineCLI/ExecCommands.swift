// SPDX-License-Identifier: GPL-3.0-or-later

import BlackwineCore
import Darwin
import Foundation

enum ExecCommands {
    struct DryRunPayload: Encodable {
        let dryRun: Bool
        let appID: UUID
        let appName: String
        let executablePath: String
        let peArchitecture: String
        let prefixPath: String
        let prefixInitialized: Bool
        let hostSilicon: String
        let runtimeRoot: String
        let commandExecutable: String
        let commandArguments: [String]
        let workingDirectory: String?
        let environment: [String: String]
        let notes: [String]
    }

    struct ExecutionResultPayload: Encodable {
        let sessionID: String
        let detached: Bool
        let pid: Int32?
        let status: String
        let exitCode: Int32?
        let signal: Int32?
        let logPath: String
        let metricsPath: String
        let samplesPath: String
    }

    /// Persisted transiently while the detached supervisor starts and monitors a `--detach` session.
    private struct SupervisorSpec: Codable {
        let sessionID: String
        let executablePath: String
        let arguments: [String]
        let environment: [String: String]
        let workingDirectoryPath: String?
        let waitsForChildProcesses: Bool
        let notes: [String]
        let prefixPath: String
        let prefixID: UUID
        let logPath: String
        let metricsPath: String
        let appExecutablePath: String
        let runAOT: Bool
    }

    // MARK: - launch

    static func runLaunch(args: [String], ctx: CLIContext) async {
        do {
            let parsed = try ParsedArgs.parse(
                args,
                valueFlags: ["--env", "--arg", "--log-level"],
                boolFlags: ["--dry-run", "--detach", "--no-aot"]
            )
            guard let appRef = parsed.positionals.first else {
                throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) launch <app-id|name> [--dry-run] [--detach] [--env K=V] [--arg ...] [--log-level errors|standard|verbose] [files...]")
            }
            let extraFiles = parsed.positionals.dropFirst().map { URL(fileURLWithPath: $0) }
            let logLevel = try parsed.strictEnum("--log-level", as: LogLevel.self) ?? ctx.settings.logLevel

            var app = try ctx.resolveApp(appRef)
            let overrides = try CLIOutput.parseEnvAssignments(parsed.strings("--env"))
            for (k, v) in overrides { app.environment[k] = v }
            let extraArgs = parsed.strings("--arg")
            if !extraArgs.isEmpty { app.arguments.append(contentsOf: extraArgs) }

            guard let runtime = ctx.backend.discoverRuntime(probeVersion: false) else {
                throw BlackwineError.runtimeUnavailable("BlackWine ARM64 runtime not found.")
            }

            if let shortcut = app.steamShortcut {
                if parsed.has("--dry-run") {
                    CLIOutput.emit([
                        "dryRun": "true",
                        "appID": app.id.uuidString,
                        "appName": app.name,
                        "route": "steam-shortcut",
                    ], json: ctx.json) {
                        "Dry run: \(app.name) routes via Steam shortcut."
                    }
                    return
                }
                let code = try shortcut.launchHeadless(
                    library: ctx.library,
                    prefixes: ctx.prefixManager,
                    backend: ctx.backend,
                    runtime: runtime,
                    logLevel: logLevel,
                    extraFiles: extraFiles
                )
                exit(code)
            }

            if parsed.has("--dry-run") {
                let prefix = try ctx.prefixManager.previewLaunchPrefix(for: app, runtimeID: runtime.id)
                let plan = try ctx.backend.resolveLaunchPlan(
                    for: app,
                    extraFileArguments: extraFiles,
                    prefix: prefix,
                    runtime: runtime,
                    logLevel: logLevel,
                    requireInitializedPrefix: false,
                    ensureHostHelpers: false
                )
                let payload = DryRunPayload(
                    dryRun: true,
                    appID: app.id,
                    appName: app.name,
                    executablePath: app.executableURL.path,
                    peArchitecture: plan.peArchitecture,
                    prefixPath: plan.prefixPath,
                    prefixInitialized: plan.prefixInitialized,
                    hostSilicon: plan.hostSilicon.rawValue,
                    runtimeRoot: plan.runtimeRoot,
                    commandExecutable: plan.command.executable.path,
                    commandArguments: plan.command.arguments,
                    workingDirectory: plan.command.workingDirectory?.path,
                    environment: plan.command.environment,
                    notes: plan.command.notes
                )
                CLIOutput.emit(payload, json: ctx.json) {
                    var lines: [String] = [
                        "Dry run for \(app.name) (\(app.id.uuidString))",
                        "  Executable: \(payload.executablePath) (PE \(payload.peArchitecture))",
                        "  Prefix: \(payload.prefixPath) (initialized=\(payload.prefixInitialized ? "yes" : "no"))",
                        "  Command: \(payload.commandExecutable) \(payload.commandArguments.joined(separator: " "))",
                        "  CWD: \(payload.workingDirectory ?? "(inherit)")",
                        "  Notes: \(payload.notes.joined(separator: " | "))",
                        "  Environment (\(payload.environment.count) vars):",
                    ]
                    for (k, v) in payload.environment.sorted(by: { $0.key < $1.key }) {
                        lines.append("    \(k)=\(v)")
                    }
                    return lines.joined(separator: "\n")
                }
                return
            }

            let prefix = try ctx.prefixManager.launchPrefix(for: app, runtimeID: runtime.id)
            try await ctx.backend.ensurePrefixReady(prefix, runtime: runtime)
            PrefixManager.ensureFontSmoothingDefaults(in: prefix)

            let sessionID = SessionStore.makeSessionID(for: app.name)
            let paths = ctx.sessionStore.artifactPaths(for: sessionID)
            let metricsURL = URL(fileURLWithPath: paths.metricsPath)
            let logURL = URL(fileURLWithPath: paths.logPath)
            let cmd = try ctx.backend.launchCommand(
                for: app,
                extraFileArguments: extraFiles,
                prefix: prefix,
                runtime: runtime,
                logLevel: logLevel,
                metricsOutputURL: metricsURL
            )
            let peArch = (try? PEInspector.inspect(app.executableURL).machine.rawValue) ?? "unknown"
            let runAOT = ctx.settings.enableFEXAOT && !parsed.has("--no-aot")

            if parsed.has("--detach") {
                let result = try spawnDetachedSupervised(
                    sessionID: sessionID,
                    origin: .cli,
                    app: app,
                    peArch: peArch,
                    prefix: prefix,
                    runtime: runtime,
                    command: cmd,
                    logLevel: logLevel,
                    paths: paths,
                    runAOT: runAOT,
                    ctx: ctx
                )
                CLIOutput.emit(result, json: ctx.json) {
                    "Launched \(app.name) detached · session=\(result.sessionID) pid=\(result.pid ?? 0) status=\(result.status) log=\(result.logPath)"
                }
                return
            }

            let result = try await runForeground(
                sessionID: sessionID,
                origin: .cli,
                app: app,
                peArch: peArch,
                prefix: prefix,
                runtime: runtime,
                command: cmd,
                logLevel: logLevel,
                logURL: logURL,
                metricsURL: metricsURL,
                streamOutput: !ctx.json,
                runAOT: runAOT,
                ctx: ctx
            )
            if ctx.json {
                CLIOutput.emit(result, json: true) { "" }
            }
            if let code = result.exitCode { exit(code) }
            if let sig = result.signal { exit(128 + sig) }
        } catch {
            CLIOutput.fail(error, defaultCode: "launch_error", json: ctx.json)
        }
    }

    // MARK: - run

    static func runDirect(args: [String], ctx: CLIContext) async {
        do {
            let parsed = try ParsedArgs.parse(
                args,
                valueFlags: ["--prefix", "--cwd", "--env", "--log-level"],
                boolFlags: ["--detach"]
            )
            guard let rawExe = parsed.positionals.first else {
                throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) run <file.exe|msi> [--prefix <id|shared>] [--cwd <dir>] [--env K=V] [--detach] [-- args...]")
            }
            let extraArgs = Array(parsed.positionals.dropFirst()) + parsed.passthrough
            let logLevel = try parsed.strictEnum("--log-level", as: LogLevel.self) ?? ctx.settings.logLevel

            let exe = URL(fileURLWithPath: rawExe).standardizedFileURL
            guard FileManager.default.fileExists(atPath: exe.path) else {
                throw BlackwineError.executableNotFound(path: exe.path)
            }
            guard let runtime = ctx.backend.discoverRuntime(probeVersion: false) else {
                throw BlackwineError.runtimeUnavailable("BlackWine ARM64 runtime not found.")
            }
            let prefix = try ctx.resolvePrefix(parsed.string("--prefix"), runtimeID: runtime.id, createSharedIfMissing: true)
            try await ctx.backend.ensurePrefixReady(prefix, runtime: runtime)
            PrefixManager.ensureFontSmoothingDefaults(in: prefix)

            let envOverrides = try CLIOutput.parseEnvAssignments(parsed.strings("--env"))
            let cwd = parsed.string("--cwd").map { URL(fileURLWithPath: $0).standardizedFileURL }

            let isMSI = exe.pathExtension.lowercased() == "msi"
            let sessionID = SessionStore.makeSessionID(for: WindowsEntryClassifier.suggestedName(for: exe))
            let paths = ctx.sessionStore.artifactPaths(for: sessionID)
            let metricsURL = URL(fileURLWithPath: paths.metricsPath)
            let logURL = URL(fileURLWithPath: paths.logPath)

            let temp = WindowsApp(
                name: WindowsEntryClassifier.suggestedName(for: exe),
                kind: .application,
                folder: exe.deletingLastPathComponent(),
                executableRelativePath: exe.lastPathComponent,
                prefixID: prefix.id,
                arguments: extraArgs,
                workingDirectory: cwd,
                environment: envOverrides
            )

            let cmd: LaunchCommand
            if isMSI {
                var toolCmd = try ctx.backend.wineToolCommand(
                    ["msiexec", "/i", WineBackend.windowsPath(for: exe)] + extraArgs,
                    prefix: prefix,
                    runtime: runtime
                )
                for (k, v) in envOverrides { toolCmd.environment[k] = v }
                if let cwd { toolCmd.workingDirectory = cwd }
                cmd = toolCmd
            } else {
                cmd = try ctx.backend.launchCommand(
                    for: temp,
                    prefix: prefix,
                    runtime: runtime,
                    logLevel: logLevel,
                    metricsOutputURL: metricsURL
                )
            }

            let peArch = isMSI ? "msi" : ((try? PEInspector.inspect(exe).machine.rawValue) ?? "unknown")
            if parsed.has("--detach") {
                let result = try spawnDetachedSupervised(
                    sessionID: sessionID,
                    origin: .cli,
                    app: temp,
                    peArch: peArch,
                    prefix: prefix,
                    runtime: runtime,
                    command: cmd,
                    logLevel: logLevel,
                    paths: paths,
                    runAOT: false,
                    ctx: ctx
                )
                CLIOutput.emit(result, json: ctx.json) {
                    "Started \(temp.name) detached · session=\(result.sessionID) pid=\(result.pid ?? 0) status=\(result.status) log=\(result.logPath)"
                }
                return
            }

            let result = try await runForeground(
                sessionID: sessionID,
                origin: .cli,
                app: temp,
                peArch: peArch,
                prefix: prefix,
                runtime: runtime,
                command: cmd,
                logLevel: logLevel,
                logURL: logURL,
                metricsURL: metricsURL,
                streamOutput: !ctx.json,
                runAOT: false,
                ctx: ctx
            )
            if ctx.json {
                CLIOutput.emit(result, json: true) { "" }
            }
            if let code = result.exitCode { exit(code) }
            if let sig = result.signal { exit(128 + sig) }
        } catch {
            CLIOutput.fail(error, defaultCode: "run_error", json: ctx.json)
        }
    }

    // MARK: - wine (run reg, msiexec, wineboot, cmd, winecfg, etc. inside the managed prefix)

    static func runWineTool(args: [String], ctx: CLIContext) async {
        do {
            // Parse BlackWine flags up to `--` or the first positional (the Wine tool name);
            // everything after the tool name belongs to the Wine tool itself.
            var bwArgs: [String] = []
            var toolArgs: [String] = []
            let valueFlags: Set<String> = ["--prefix", "--cwd", "--env"]
            let boolFlags: Set<String> = ["--detach"]

            var i = 0
            while i < args.count {
                let tok = args[i]
                if tok == "--" {
                    toolArgs.append(contentsOf: args[(i + 1)...])
                    break
                }
                if toolArgs.isEmpty && tok.hasPrefix("-") {
                    if let eq = tok.firstIndex(of: "=") {
                        let key = String(tok[..<eq])
                        guard valueFlags.contains(key) else {
                            throw BlackwineError.invalidArgument("Unknown option before Wine tool: \(key)")
                        }
                        bwArgs.append(tok)
                        i += 1
                        continue
                    }
                    if valueFlags.contains(tok) {
                        guard i + 1 < args.count else {
                            throw BlackwineError.invalidArgument("Missing value for option: \(tok)")
                        }
                        bwArgs.append(tok)
                        bwArgs.append(args[i + 1])
                        i += 2
                        continue
                    }
                    if boolFlags.contains(tok) {
                        bwArgs.append(tok)
                        i += 1
                        continue
                    }
                    throw BlackwineError.invalidArgument("Unknown option before Wine tool: \(tok). Pass '--' before Wine tool flags.")
                }
                toolArgs.append(tok)
                i += 1
            }

            let parsed = try ParsedArgs.parse(bwArgs, valueFlags: valueFlags, boolFlags: boolFlags)
            guard let tool = toolArgs.first, !tool.isEmpty else {
                throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) wine [--prefix <id|shared>] [--env K=V] [--cwd <dir>] [--detach] [--] <tool> [args...]")
            }

            guard let runtime = ctx.backend.discoverRuntime(probeVersion: false) else {
                throw BlackwineError.runtimeUnavailable("BlackWine ARM64 runtime not found.")
            }
            let prefix = try ctx.resolvePrefix(parsed.string("--prefix"), runtimeID: runtime.id, createSharedIfMissing: true)
            try await ctx.backend.ensurePrefixReady(prefix, runtime: runtime)
            var cmd = try ctx.backend.wineToolCommand(toolArgs, prefix: prefix, runtime: runtime, waitsForChildren: false)
            let overrides = try CLIOutput.parseEnvAssignments(parsed.strings("--env"))
            for (k, v) in overrides { cmd.environment[k] = v }
            if let cwd = parsed.string("--cwd") {
                cmd.workingDirectory = URL(fileURLWithPath: cwd).standardizedFileURL
            }

            let sessionID = SessionStore.makeSessionID(for: "wine-\(tool)")
            let paths = ctx.sessionStore.artifactPaths(for: sessionID)
            let logURL = URL(fileURLWithPath: paths.logPath)
            let metricsURL = URL(fileURLWithPath: paths.metricsPath)
            let tempApp = WindowsApp(
                name: "wine \(tool)",
                kind: .application,
                folder: prefix.driveC,
                executableRelativePath: tool,
                prefixID: prefix.id,
                arguments: Array(toolArgs.dropFirst()),
                environment: overrides
            )

            if parsed.has("--detach") {
                let result = try spawnDetachedSupervised(
                    sessionID: sessionID,
                    origin: .cli,
                    app: tempApp,
                    peArch: "tool",
                    prefix: prefix,
                    runtime: runtime,
                    command: cmd,
                    logLevel: ctx.settings.logLevel,
                    paths: paths,
                    runAOT: false,
                    ctx: ctx
                )
                CLIOutput.emit(result, json: ctx.json) {
                    "Started wine \(tool) detached · session=\(result.sessionID) pid=\(result.pid ?? 0) status=\(result.status)"
                }
                return
            }

            let result = try await runForeground(
                sessionID: sessionID,
                origin: .cli,
                app: tempApp,
                peArch: "tool",
                prefix: prefix,
                runtime: runtime,
                command: cmd,
                logLevel: ctx.settings.logLevel,
                logURL: logURL,
                metricsURL: metricsURL,
                streamOutput: !ctx.json,
                runAOT: false,
                ctx: ctx
            )
            if ctx.json {
                CLIOutput.emit(result, json: true) { "" }
            }
            if let code = result.exitCode { exit(code) }
            if let sig = result.signal { exit(128 + sig) }
        } catch {
            CLIOutput.fail(error, defaultCode: "wine_tool_error", json: ctx.json)
        }
    }

    // MARK: - stop

    struct StopResult: Encodable {
        let target: String
        let stoppedPIDs: [Int32]
        let remainingPIDs: [Int32]
        let forced: Bool
    }

    private static func isPIDAlive(_ pid: Int32) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
    }

    private static func waitForPIDsToExit(_ pids: [Int32], timeout: TimeInterval) -> (stopped: [Int32], remaining: [Int32]) {
        guard !pids.isEmpty else { return ([], []) }
        let deadline = Date().addingTimeInterval(max(0.05, timeout))
        while Date() < deadline {
            if pids.allSatisfy({ !isPIDAlive($0) }) {
                break
            }
            Thread.sleep(forTimeInterval: 0.03)
        }
        let remaining = pids.filter { isPIDAlive($0) }
        let stopped = pids.filter { !isPIDAlive($0) }
        return (stopped, remaining)
    }

    private static func signalSession(_ record: SessionRecord, force: Bool, ctx: CLIContext) throws -> Int32 {
        guard record.status == .running else {
            throw BlackwineError.notFound("Session \(record.sessionID) is no longer running.")
        }
        // A supervisor can be waiting on child processes. It is never a substitute for the app.
        guard let pid = record.verifiedRunningPID else {
            throw BlackwineError.notFound("Cannot verify the running process for session \(record.sessionID). Check 'ps'.")
        }
        ctx.sessionStore.markStopRequested(for: record.sessionID)
        guard record.verifiedRunningPID == pid, kill(pid, force ? SIGKILL : SIGTERM) == 0 else {
            throw BlackwineError.launchFailed("Could not stop process \(pid) for session \(record.sessionID).")
        }
        return pid
    }

    static func runStop(args: [String], ctx: CLIContext) {
        do {
            let parsed = try ParsedArgs.parse(args, valueFlags: ["--app", "--prefix"], boolFlags: ["--force"])
            let force = parsed.has("--force")
            let targetCount = (parsed.positionals.isEmpty ? 0 : 1)
                + parsed.strings("--app").count
                + parsed.strings("--prefix").count
            guard targetCount == 1 else {
                throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) stop [<session-id>|--app <id|name>|--prefix <id|shared>] [--force]")
            }

            if let sessionRef = parsed.positionals.first {
                guard parsed.positionals.count == 1 else {
                    throw BlackwineError.invalidArgument("Unexpected extra argument: \(parsed.positionals[1])")
                }
                let record = try ctx.sessionStore.get(sessionID: sessionRef)
                let pid = try signalSession(record, force: force, ctx: ctx)
                let outcome = waitForPIDsToExit([pid], timeout: force ? 1.0 : 2.0)
                let result = StopResult(
                    target: "session:\(record.sessionID)",
                    stoppedPIDs: outcome.stopped,
                    remainingPIDs: outcome.remaining,
                    forced: force
                )
                CLIOutput.emit(result, json: ctx.json) {
                    "Sent \(force ? "SIGKILL" : "SIGTERM") to session \(record.sessionID) (stopped: \(outcome.stopped), remaining: \(outcome.remaining))."
                }
                return
            }

            if let prefixRef = parsed.string("--prefix") {
                guard !prefixRef.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw BlackwineError.invalidArgument("Specify a prefix ID, name, or shared.")
                }
                let prefix = try ctx.resolvePrefix(prefixRef)
                let runningSessions = ctx.sessionStore.list(runningOnly: true, limit: 50, reconcileRunning: false)
                    .filter { $0.prefixPath == prefix.path.path }
                for rec in runningSessions {
                    ctx.sessionStore.markStopRequested(for: rec.sessionID)
                }
                // Re-check membership after each wait. GUI hosts can lack WINEPREFIX, so verify
                // those against their recorded process birth instead of trusting a saved PID.
                func currentPIDs() -> Set<Int32> {
                    Set(PrefixProcessInspector.processes(inPrefix: prefix.path.path).map(\.pid))
                        .union(runningSessions.compactMap(\.verifiedRunningPID))
                }
                let initialPIDs = currentPIDs().sorted()

                if let runtime = ctx.backend.discoverRuntime(probeVersion: false) {
                    if force {
                        let forceKill = LaunchSession(command: ctx.backend.forceStopPrefixCommand(prefix: prefix, runtime: runtime))
                        try? forceKill.start()
                        _ = forceKill.waitUntilExit(timeout: 2.5)
                    } else {
                        // 1. Try graceful Windows session shutdown so GUI apps can flush state.
                        let endSession = LaunchSession(command: ctx.backend.endSessionCommand(prefix: prefix, runtime: runtime))
                        try? endSession.start()
                        _ = endSession.waitUntilExit(timeout: 2.5)

                        // 2. If processes remain (e.g. console apps or apps without a WM_ENDSESSION loop),
                        //    ask wineserver to terminate the prefix cleanly (`wineserver -k`).
                        if !currentPIDs().isEmpty {
                            let stopCmd = LaunchSession(command: ctx.backend.stopPrefixCommand(prefix: prefix, runtime: runtime))
                            try? stopCmd.start()
                            _ = stopCmd.waitUntilExit(timeout: 2.5)
                        }
                    }
                }

                if force {
                    PrefixProcessInspector.terminateRemainingProcesses(inPrefix: prefix.path.path, grace: 1.0)
                    for pid in currentPIDs() {
                        _ = kill(pid, SIGKILL)
                    }
                    _ = waitForPIDsToExit(initialPIDs, timeout: 1.0)
                } else {
                    // 3. Send graceful SIGTERM to any remaining prefix processes that survived wineserver -k.
                    let survivors = currentPIDs()
                    if !survivors.isEmpty {
                        for pid in survivors {
                            _ = kill(pid, SIGTERM)
                        }
                        _ = waitForPIDsToExit(Array(survivors), timeout: 2.0)
                    }
                }

                let stillAliveSet = currentPIDs()
                let stoppedPIDs = initialPIDs.filter { !stillAliveSet.contains($0) }
                let remainingPIDs = Array(stillAliveSet).sorted()

                let result = StopResult(
                    target: "prefix:\(prefix.name)",
                    stoppedPIDs: stoppedPIDs,
                    remainingPIDs: remainingPIDs,
                    forced: force
                )
                CLIOutput.emit(result, json: ctx.json) {
                    "Stopped prefix \(prefix.name) (force=\(force ? "yes" : "no"), stopped=\(stoppedPIDs.count), remaining=\(remainingPIDs.count))."
                }
                return
            }

            if let appRef = parsed.string("--app") {
                let app = try ctx.resolveApp(appRef)
                let running = ctx.sessionStore.list(appID: app.id, runningOnly: true, limit: 10)
                let signaled = try running.map { try signalSession($0, force: force, ctx: ctx) }
                let outcome = waitForPIDsToExit(signaled, timeout: force ? 1.0 : 2.0)
                let result = StopResult(
                    target: "app:\(app.name)",
                    stoppedPIDs: outcome.stopped,
                    remainingPIDs: outcome.remaining,
                    forced: force
                )
                CLIOutput.emit(result, json: ctx.json) {
                    "Stopped \(outcome.stopped.count) running session(s) for \(app.name) (remaining: \(outcome.remaining.count))."
                }
                return
            }
        } catch {
            CLIOutput.fail(error, defaultCode: "stop_error", json: ctx.json)
        }
    }

    // MARK: - aot

    struct AOTPayload: Encodable {
        let state: String
        let compiledCaches: Int
        let readyCodeMaps: Int
        let pendingCodeMaps: Int
        let totalBytes: Int64
    }

    static func runAOT(args: [String], ctx: CLIContext, forceCompile: Bool = false) async {
        do {
            let parsed = try ParsedArgs.parse(args)
            guard parsed.positionals.count <= 1 else {
                throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) aot [status|compile] [--json]")
            }
            let sub = forceCompile ? "compile" : (parsed.positionals.first ?? "status")
            guard sub == "status" || sub == "compile" else {
                throw BlackwineError.invalidArgument("Unknown aot subcommand '\(sub)' (expected status or compile).")
            }
            let service = FEXAOTService()
            if sub == "compile" {
                guard let runtime = ctx.backend.discoverRuntime(probeVersion: false) else {
                    throw BlackwineError.runtimeUnavailable("BlackWine ARM64 runtime not found.")
                }
                let prefixes = try ctx.prefixManager.loadStrict()
                guard let prefix = prefixes.first(where: { $0.isInitialized() }) else {
                    let stats = service.cacheStats()
                    let payload = AOTPayload(state: "no_initialized_prefix", compiledCaches: stats.compiledCaches, readyCodeMaps: stats.readyCodeMaps, pendingCodeMaps: stats.pendingCodeMaps, totalBytes: stats.totalBytes)
                    CLIOutput.emit(payload, json: ctx.json) { "No initialized BlackWine environments yet." }
                    return
                }
                await service.runNow(prefix: prefix, runtime: runtime)
            }
            let stats = service.cacheStats()
            let stateStr = "\(await service.state)"
            let payload = AOTPayload(
                state: stateStr,
                compiledCaches: stats.compiledCaches,
                readyCodeMaps: stats.readyCodeMaps,
                pendingCodeMaps: stats.pendingCodeMaps,
                totalBytes: stats.totalBytes
            )
            CLIOutput.emit(payload, json: ctx.json) {
                "FEX AOT state: \(stateStr) · compiled=\(stats.compiledCaches) ready=\(stats.readyCodeMaps) pending=\(stats.pendingCodeMaps) size=\(CLIOutput.formatBytes(stats.totalBytes))"
            }
        } catch {
            CLIOutput.fail(error, defaultCode: "aot_error", json: ctx.json)
        }
    }

    // MARK: - agent

    struct MCPConfigPayload: Encodable {
        struct ServerEntry: Encodable {
            let command: String
            let args: [String]
        }
        let mcpServers: [String: ServerEntry]
        let mcpConfigJSON: String

        enum CodingKeys: String, CodingKey {
            case mcpServers
            case mcpConfigJSON = "mcp_config_json"
        }
    }

    static func runAgent(args: [String], ctx: CLIContext) {
        do {
            let parsed = try ParsedArgs.parse(args)
            guard parsed.positionals.count <= 1 else {
                throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) agent <status|install-cli|mcp-config> [--json]")
            }
            let sub = parsed.positionals.first ?? "status"
            switch sub {
            case "status":
                let status = AgentIntegrationInstaller.status()
                CLIOutput.emit(status, json: ctx.json) {
                    """
                    CLI bundled: \(status.bundledCLIPath ?? "not found")
                    MCP bundled: \(status.bundledMCPPath ?? "not found")
                    MCPB bundled: \(status.bundledMCPBPath ?? "not found")
                    Skill bundled: \(status.bundledSkillPath ?? "not found")
                    CLI links: \(status.installedAliasPath) & \(status.installedSymlinkPath) (installed=\(status.isInstalledOnPath ? "yes" : "no"))
                    """
                }
            case "install-cli":
                let link = try AgentIntegrationInstaller.installCLISymlink()
                let status = AgentIntegrationInstaller.status()
                CLIOutput.emit(status, json: ctx.json) {
                    "Installed 'blackwine' and 'blackwinectl' symlinks in \(link.deletingLastPathComponent().path). Ensure ~/.local/bin is in your PATH."
                }
            case "mcp-config":
                let binary = AgentIntegrationInstaller.locateBinary(named: "blackwine-mcp")?.path
                    ?? "/Applications/BlackWine.app/Contents/MacOS/blackwine-mcp"
                let config = AgentIntegrationInstaller.mcpClientConfigJSON(mcpBinaryPath: binary)
                let payload = MCPConfigPayload(
                    mcpServers: ["blackwine": MCPConfigPayload.ServerEntry(command: binary, args: [])],
                    mcpConfigJSON: config
                )
                CLIOutput.emit(payload, json: ctx.json) { config }
            default:
                throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) agent <status|install-cli|mcp-config> [--json]")
            }
        } catch {
            CLIOutput.fail(error, defaultCode: "agent_error", json: ctx.json)
        }
    }

    // MARK: - Detached Supervisor (`_supervise <session-id>`)

    static func runSupervisor(args: [String], ctx: CLIContext) async {
        guard let sessionID = args.first, !sessionID.isEmpty else { exit(2) }
        let specURL = ctx.sessionStore.sessionDirectory(for: sessionID).appendingPathComponent(".supervisor.json")
        defer { try? FileManager.default.removeItem(at: specURL) }
        guard let data = try? Data(contentsOf: specURL),
              let spec = try? JSONDecoder().decode(SupervisorSpec.self, from: data) else {
            exit(1)
        }
        ctx.sessionStore.updateSupervisorPID(ProcessInfo.processInfo.processIdentifier, for: sessionID)

        let cmd = LaunchCommand(
            executable: URL(fileURLWithPath: spec.executablePath),
            arguments: spec.arguments,
            environment: spec.environment,
            workingDirectory: spec.workingDirectoryPath.map { URL(fileURLWithPath: $0) },
            waitsForChildProcesses: spec.waitsForChildProcesses,
            notes: spec.notes
        )
        let logURL = URL(fileURLWithPath: spec.logPath)
        let metricsURL = URL(fileURLWithPath: spec.metricsPath)
        let startedAt = Date()

        let session = LaunchSession(command: cmd, logFile: logURL)
        session.onStateChange = { state in
            if case .running(let pid) = state, pid > 0 {
                ctx.sessionStore.updatePID(pid, for: sessionID)
            }
        }

        let prefixPath = spec.prefixPath
        let sampler = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                let processes = PrefixProcessInspector.processes(inPrefix: prefixPath)
                let residentBytes = PrefixResourceSampler.currentResidentBytes(for: processes)
                let info = ProcessInfo.processInfo
                ctx.sessionStore.appendSample(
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
                    to: sessionID
                )
                try? await Task.sleep(for: .seconds(5))
            }
        }

        do {
            try session.start()
        } catch {
            sampler.cancel()
            _ = try? ctx.sessionStore.finishSession(
                sessionID: sessionID,
                launchState: .failed(error.localizedDescription),
                stopRequested: false
            )
            exit(1)
        }

        let finalState = await session.waitForExit()
        sampler.cancel()

        let runtime = ctx.backend.discoverRuntime(probeVersion: false)
        let prefix = ctx.prefixManager.prefix(id: spec.prefixID)
        if let prefix, let runtime {
            ctx.backend.cleanupOrphanedPrefixProcessesIfIdle(prefix: prefix, runtime: runtime)
        }

        let metrics = MullionMetricsSnapshot.load(from: metricsURL)
        let rawLogText = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        let persistedStopRequested = (try? ctx.sessionStore.get(sessionID: sessionID, reconcileRunning: false).stopRequested) ?? false
        let stopWasRequested = session.stopWasRequested || persistedStopRequested
        let analysis = CrashAnalyzer.analyze(
            logText: rawLogText,
            launchState: finalState,
            stopWasRequested: stopWasRequested
        )
        let info = ProcessInfo.processInfo
        let peakRam = PrefixResourceSampler.currentResidentBytes(inPrefix: prefixPath)
        _ = try? ctx.sessionStore.finishSession(
            sessionID: sessionID,
            launchState: finalState,
            stopRequested: stopWasRequested,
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

        if spec.runAOT, let prefix, let runtime {
            let aot = FEXAOTService()
            await aot.runNow(prefix: prefix, runtime: runtime, targetExecutable: URL(fileURLWithPath: spec.appExecutablePath))
        }
    }

    // MARK: - Session helpers

    private static func spawnDetachedSupervised(
        sessionID: String,
        origin: SessionOrigin,
        app: WindowsApp,
        peArch: String,
        prefix: WinePrefix,
        runtime: WineRuntime,
        command: LaunchCommand,
        logLevel: LogLevel,
        paths: SessionArtifactPaths,
        runAOT: Bool,
        ctx: CLIContext
    ) throws -> ExecutionResultPayload {
        let fm = FileManager.default
        let dirURL = URL(fileURLWithPath: paths.sessionDirectory, isDirectory: true)
        try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)

        _ = try ctx.sessionStore.beginSession(
            sessionID: sessionID,
            origin: origin,
            app: app,
            peArch: peArch,
            prefix: prefix,
            runtime: runtime,
            command: command,
            logLevel: logLevel,
            pid: nil,
            existingLogURL: URL(fileURLWithPath: paths.logPath)
        )

        let spec = SupervisorSpec(
            sessionID: sessionID,
            executablePath: command.executable.path,
            arguments: command.arguments,
            environment: command.environment,
            workingDirectoryPath: command.workingDirectory?.path,
            waitsForChildProcesses: command.waitsForChildProcesses,
            notes: command.notes,
            prefixPath: prefix.path.path,
            prefixID: prefix.id,
            logPath: paths.logPath,
            metricsPath: paths.metricsPath,
            appExecutablePath: app.executableURL.path,
            runAOT: runAOT
        )
        let specURL = dirURL.appendingPathComponent(".supervisor.json")
        try JSONEncoder().encode(spec).write(to: specURL, options: .atomic)

        let selfBinary = Bundle.main.executableURL?.resolvingSymlinksInPath()
            ?? URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let supervisor = Process()
        supervisor.executableURL = selfBinary
        supervisor.arguments = ["_supervise", sessionID]
        supervisor.environment = ProcessInfo.processInfo.environment
        supervisor.standardInput = FileHandle.nullDevice
        supervisor.standardOutput = FileHandle.nullDevice
        supervisor.standardError = FileHandle.nullDevice
        try supervisor.run()
        ctx.sessionStore.updateSupervisorPID(supervisor.processIdentifier, for: sessionID)

        // Wait briefly for the supervisor to populate the child PID (or complete for short-lived commands).
        let deadline = Date().addingTimeInterval(1.5)
        var observed = try ctx.sessionStore.get(sessionID: sessionID, reconcileRunning: false)
        while observed.pid == nil && observed.status == .running && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.03)
            if let fresh = try? ctx.sessionStore.get(sessionID: sessionID, reconcileRunning: false) {
                observed = fresh
            }
        }

        return ExecutionResultPayload(
            sessionID: observed.sessionID,
            detached: true,
            pid: observed.pid ?? supervisor.processIdentifier,
            status: observed.status.rawValue,
            exitCode: observed.exitCode,
            signal: observed.signal,
            logPath: paths.logPath,
            metricsPath: paths.metricsPath,
            samplesPath: paths.samplesPath
        )
    }

    private static func runForeground(
        sessionID: String,
        origin: SessionOrigin,
        app: WindowsApp,
        peArch: String,
        prefix: WinePrefix,
        runtime: WineRuntime,
        command: LaunchCommand,
        logLevel: LogLevel,
        logURL: URL,
        metricsURL: URL,
        streamOutput: Bool,
        runAOT: Bool,
        ctx: CLIContext
    ) async throws -> ExecutionResultPayload {
        let startedAt = Date()
        _ = try ctx.sessionStore.beginSession(
            sessionID: sessionID,
            origin: origin,
            app: app,
            peArch: peArch,
            prefix: prefix,
            runtime: runtime,
            command: command,
            logLevel: logLevel,
            supervisorPID: ProcessInfo.processInfo.processIdentifier,
            existingLogURL: logURL,
            startedAt: startedAt
        )

        let session = LaunchSession(command: command, logFile: logURL)
        session.onLine = { line in
            if streamOutput && line.stream != .blackwine {
                print(line.text)
            }
        }
        session.onStateChange = { state in
            if case .running(let pid) = state, pid > 0 {
                ctx.sessionStore.updatePID(pid, for: sessionID)
            }
        }

        let prefixPath = prefix.path.path
        let sampler = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                let processes = PrefixProcessInspector.processes(inPrefix: prefixPath)
                let residentBytes = PrefixResourceSampler.currentResidentBytes(for: processes)
                let info = ProcessInfo.processInfo
                ctx.sessionStore.appendSample(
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
                    to: sessionID
                )
                try? await Task.sleep(for: .seconds(5))
            }
        }

        do {
            try session.start()
        } catch {
            sampler.cancel()
            _ = try? ctx.sessionStore.finishSession(
                sessionID: sessionID,
                launchState: .failed(error.localizedDescription),
                stopRequested: false
            )
            throw error
        }

        let finalState = await session.waitForExit()
        sampler.cancel()

        ctx.backend.cleanupOrphanedPrefixProcessesIfIdle(prefix: prefix, runtime: runtime)
        let metrics = MullionMetricsSnapshot.load(from: metricsURL)
        let rawLogText = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        let persistedStopRequested = (try? ctx.sessionStore.get(sessionID: sessionID, reconcileRunning: false).stopRequested) ?? false
        let stopWasRequested = session.stopWasRequested || persistedStopRequested
        let analysis = CrashAnalyzer.analyze(
            logText: rawLogText,
            launchState: finalState,
            stopWasRequested: stopWasRequested
        )
        let info = ProcessInfo.processInfo
        let peakRam = PrefixResourceSampler.currentResidentBytes(inPrefix: prefixPath)
        let finished = try ctx.sessionStore.finishSession(
            sessionID: sessionID,
            launchState: finalState,
            stopRequested: stopWasRequested,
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

        if runAOT {
            let aot = FEXAOTService()
            await aot.runNow(prefix: prefix, runtime: runtime, targetExecutable: app.executableURL)
        }

        return ExecutionResultPayload(
            sessionID: finished.sessionID,
            detached: false,
            pid: finished.pid,
            status: finished.status.rawValue,
            exitCode: finished.exitCode,
            signal: finished.signal,
            logPath: finished.paths.logPath,
            metricsPath: finished.paths.metricsPath,
            samplesPath: finished.paths.samplesPath
        )
    }
}
