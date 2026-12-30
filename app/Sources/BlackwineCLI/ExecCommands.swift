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

    // MARK: - launch

    static func runLaunch(args: [String], ctx: CLIContext) async {
        let parsed = ParsedArgs(
            args,
            valueFlags: ["--env", "--arg", "--log-level"],
            boolFlags: ["--json", "--dry-run", "--detach", "--no-aot"]
        )
        guard let appRef = parsed.positionals.first else {
            CLIOutput.fail("Usage: blackwinectl launch <app-id|name> [--dry-run] [--detach] [--env K=V] [--arg ...] [--log-level errors|standard|verbose] [files...]", code: "usage", json: ctx.json)
        }
        let extraFiles = parsed.positionals.dropFirst().map { URL(fileURLWithPath: $0) }

        do {
            var app = try ctx.resolveApp(appRef)
            let overrides = try CLIOutput.parseEnvAssignments(parsed.strings("--env"))
            for (k, v) in overrides { app.environment[k] = v }
            let extraArgs = parsed.strings("--arg")
            if !extraArgs.isEmpty { app.arguments.append(contentsOf: extraArgs) }
            let logLevel = parsed.string("--log-level").flatMap(LogLevel.init(rawValue:)) ?? ctx.settings.logLevel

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

            let prefix = try ctx.prefixManager.launchPrefix(for: app, runtimeID: runtime.id)

            if parsed.has("--dry-run") {
                let plan = try ctx.backend.resolveLaunchPlan(
                    for: app,
                    extraFileArguments: extraFiles,
                    prefix: prefix,
                    runtime: runtime,
                    logLevel: logLevel,
                    requireInitializedPrefix: false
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

            if parsed.has("--detach") {
                let result = try spawnDetached(
                    sessionID: sessionID,
                    origin: .cli,
                    app: app,
                    peArch: peArch,
                    prefix: prefix,
                    runtime: runtime,
                    command: cmd,
                    logLevel: logLevel,
                    paths: paths,
                    ctx: ctx
                )
                CLIOutput.emit(result, json: ctx.json) {
                    "Launched \(app.name) detached · session=\(result.sessionID) pid=\(result.pid ?? 0) log=\(result.logPath)"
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
                runAOT: ctx.settings.enableFEXAOT && !parsed.has("--no-aot"),
                ctx: ctx
            )
            if ctx.json {
                CLIOutput.emit(result, json: true) { "" }
            }
            if let code = result.exitCode { exit(code) }
            if let sig = result.signal { exit(128 + sig) }
        } catch {
            CLIOutput.fail(error.localizedDescription, code: "launch_error", json: ctx.json)
        }
    }

    // MARK: - run

    static func runDirect(args: [String], ctx: CLIContext) async {
        let parsed = ParsedArgs(
            args,
            valueFlags: ["--prefix", "--cwd", "--env", "--log-level"],
            boolFlags: ["--json", "--detach"]
        )
        guard let rawExe = parsed.positionals.first else {
            CLIOutput.fail("Usage: blackwinectl run <file.exe|msi> [--prefix <id|shared>] [--cwd <dir>] [--env K=V] [--detach] [-- args...]", code: "usage", json: ctx.json)
        }
        let extraArgs = Array(parsed.positionals.dropFirst()) + parsed.passthrough

        do {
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
            let logLevel = parsed.string("--log-level").flatMap(LogLevel.init(rawValue:)) ?? ctx.settings.logLevel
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
                let result = try spawnDetached(
                    sessionID: sessionID,
                    origin: .cli,
                    app: temp,
                    peArch: peArch,
                    prefix: prefix,
                    runtime: runtime,
                    command: cmd,
                    logLevel: logLevel,
                    paths: paths,
                    ctx: ctx
                )
                CLIOutput.emit(result, json: ctx.json) {
                    "Started \(temp.name) detached · session=\(result.sessionID) pid=\(result.pid ?? 0) log=\(result.logPath)"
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
            CLIOutput.fail(error.localizedDescription, code: "run_error", json: ctx.json)
        }
    }

    // MARK: - wine (run reg, msiexec, wineboot, cmd, winecfg, etc. inside the managed prefix)

    static func runWineTool(args: [String], ctx: CLIContext) async {
        // Parse BlackWine flags up to the first positional (the Wine tool name);
        // everything after the tool name belongs to the Wine tool itself.
        var bwArgs: [String] = []
        var toolArgs: [String] = []
        let valueFlags: Set<String> = ["--prefix", "--cwd", "--env"]
        let boolFlags: Set<String> = ["--json", "--detach"]

        var i = 0
        while i < args.count {
            let tok = args[i]
            if tok == "--" {
                toolArgs.append(contentsOf: args[(i + 1)...])
                break
            }
            if toolArgs.isEmpty && tok.hasPrefix("--") {
                if let eq = tok.firstIndex(of: "=") {
                    let key = String(tok[..<eq])
                    if valueFlags.contains(key) || boolFlags.contains(key) {
                        bwArgs.append(tok)
                        i += 1
                        continue
                    }
                }
                if valueFlags.contains(tok), i + 1 < args.count {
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
            }
            toolArgs.append(tok)
            i += 1
        }

        let parsed = ParsedArgs(bwArgs, valueFlags: valueFlags, boolFlags: boolFlags)
        guard let tool = toolArgs.first, !tool.isEmpty else {
            CLIOutput.fail("Usage: blackwinectl wine [--prefix <id|shared>] [--env K=V] [--cwd <dir>] [--detach] <tool> [args...]", code: "usage", json: ctx.json)
        }

        do {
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
                let result = try spawnDetached(
                    sessionID: sessionID,
                    origin: .cli,
                    app: tempApp,
                    peArch: "tool",
                    prefix: prefix,
                    runtime: runtime,
                    command: cmd,
                    logLevel: ctx.settings.logLevel,
                    paths: paths,
                    ctx: ctx
                )
                CLIOutput.emit(result, json: ctx.json) {
                    "Started wine \(tool) detached · session=\(result.sessionID) pid=\(result.pid ?? 0)"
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
            CLIOutput.fail(error.localizedDescription, code: "wine_tool_error", json: ctx.json)
        }
    }

    // MARK: - stop

    struct StopResult: Encodable {
        let target: String
        let stoppedPIDs: [Int32]
        let forced: Bool
    }

    static func runStop(args: [String], ctx: CLIContext) {
        let parsed = ParsedArgs(args, valueFlags: ["--app", "--prefix"], boolFlags: ["--json", "--force"])
        let force = parsed.has("--force")

        do {
            if let sessionRef = parsed.positionals.first {
                let record = try ctx.sessionStore.get(sessionID: sessionRef)
                var stopped: [Int32] = []
                if let pid = record.pid, pid > 0, (kill(pid, 0) == 0 || errno == EPERM) {
                    _ = kill(pid, force ? SIGKILL : SIGTERM)
                    stopped.append(pid)
                }
                let result = StopResult(target: "session:\(record.sessionID)", stoppedPIDs: stopped, forced: force)
                CLIOutput.emit(result, json: ctx.json) {
                    "Sent \(force ? "SIGKILL" : "SIGTERM") to session \(record.sessionID) (pids: \(stopped))."
                }
                return
            }

            if let prefixRef = parsed.string("--prefix") {
                let prefix = try ctx.resolvePrefix(prefixRef)
                let procs = PrefixProcessInspector.processes(inPrefix: prefix.path.path)
                if let runtime = ctx.backend.discoverRuntime(probeVersion: false) {
                    let cmd = force
                        ? ctx.backend.forceStopPrefixCommand(prefix: prefix, runtime: runtime)
                        : ctx.backend.endSessionCommand(prefix: prefix, runtime: runtime)
                    let session = LaunchSession(command: cmd)
                    try? session.start()
                    _ = session.waitUntilExit(timeout: 4.0)
                }
                if force {
                    PrefixProcessInspector.terminateRemainingProcesses(inPrefix: prefix.path.path, grace: 1.0)
                }
                let result = StopResult(target: "prefix:\(prefix.name)", stoppedPIDs: procs.map(\.pid), forced: force)
                CLIOutput.emit(result, json: ctx.json) {
                    "Stopped prefix \(prefix.name) (force=\(force ? "yes" : "no"))."
                }
                return
            }

            if let appRef = parsed.string("--app") {
                let app = try ctx.resolveApp(appRef)
                let running = ctx.sessionStore.list(appID: app.id, runningOnly: true, limit: 10)
                var stopped: [Int32] = []
                for rec in running {
                    if let pid = rec.pid, pid > 0 {
                        _ = kill(pid, force ? SIGKILL : SIGTERM)
                        stopped.append(pid)
                    }
                }
                let result = StopResult(target: "app:\(app.name)", stoppedPIDs: stopped, forced: force)
                CLIOutput.emit(result, json: ctx.json) {
                    "Stopped \(stopped.count) running session(s) for \(app.name)."
                }
                return
            }

            CLIOutput.fail("Usage: blackwinectl stop [<session-id>|--app <id|name>|--prefix <id|shared>] [--force]", code: "usage", json: ctx.json)
        } catch {
            CLIOutput.fail(error.localizedDescription, code: "stop_error", json: ctx.json)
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
        let sub = forceCompile ? "compile" : (args.first ?? "status")
        let service = FEXAOTService()
        if sub == "compile" {
            guard let runtime = ctx.backend.discoverRuntime(probeVersion: false) else {
                CLIOutput.fail("BlackWine ARM64 runtime not found.", code: "runtime_missing", json: ctx.json)
            }
            guard let prefix = ctx.prefixManager.allPrefixes.first(where: { $0.isInitialized() }) else {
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
    }

    // MARK: - agent

    static func runAgent(args: [String], ctx: CLIContext) {
        let sub = args.first ?? "status"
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
            do {
                let link = try AgentIntegrationInstaller.installCLISymlink()
                let status = AgentIntegrationInstaller.status()
                CLIOutput.emit(status, json: ctx.json) {
                    "Installed 'blackwine' and 'blackwinectl' symlinks in \(link.deletingLastPathComponent().path). Ensure ~/.local/bin is in your PATH."
                }
            } catch {
                CLIOutput.fail(error.localizedDescription, code: "install_error", json: ctx.json)
            }
        case "mcp-config":
            let config = AgentIntegrationInstaller.mcpClientConfigJSON()
            if ctx.json {
                CLIOutput.emit(["mcp_config_json": config], json: true) { config }
            } else {
                print(config)
            }
        default:
            CLIOutput.fail("Usage: blackwinectl agent <status|install-cli|mcp-config> [--json]", code: "usage", json: ctx.json)
        }
    }

    // MARK: - Session helpers

    private static func spawnDetached(
        sessionID: String,
        origin: SessionOrigin,
        app: WindowsApp,
        peArch: String,
        prefix: WinePrefix,
        runtime: WineRuntime,
        command: LaunchCommand,
        logLevel: LogLevel,
        paths: SessionArtifactPaths,
        ctx: CLIContext
    ) throws -> ExecutionResultPayload {
        let fm = FileManager.default
        try fm.createDirectory(at: URL(fileURLWithPath: paths.sessionDirectory, isDirectory: true), withIntermediateDirectories: true)
        fm.createFile(atPath: paths.logPath, contents: nil)
        let logHandle = try FileHandle(forWritingTo: URL(fileURLWithPath: paths.logPath))

        let process = Process()
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.currentDirectoryURL = command.workingDirectory
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("DYLD_") && !$0.key.hasPrefix("LD_") }
        env.merge(command.environment) { _, new in new }
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = logHandle
        process.standardError = logHandle

        try process.run()
        try? logHandle.close()
        let pid = process.processIdentifier

        _ = try ctx.sessionStore.beginSession(
            sessionID: sessionID,
            origin: origin,
            app: app,
            peArch: peArch,
            prefix: prefix,
            runtime: runtime,
            command: command,
            logLevel: logLevel,
            pid: pid,
            existingLogURL: URL(fileURLWithPath: paths.logPath)
        )

        return ExecutionResultPayload(
            sessionID: sessionID,
            detached: true,
            pid: pid,
            status: "running",
            exitCode: nil,
            signal: nil,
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
                let procs = PrefixProcessInspector.processes(inPrefix: prefixPath)
                let ram = PrefixResourceSampler.currentResidentBytes(inPrefix: prefixPath)
                let info = ProcessInfo.processInfo
                ctx.sessionStore.appendSample(
                    SessionSample(
                        elapsedSec: max(0, Date().timeIntervalSince(startedAt)),
                        residentBytes: ram,
                        thermalState: SessionTelemetryPayload.thermalStateName(info.thermalState),
                        lowPowerMode: info.isLowPowerModeEnabled,
                        onBattery: MacConditions.isRunningOnBattery(),
                        processCount: procs.count,
                        interactiveProcesses: procs.filter { !PrefixProcessInspector.isBackgroundService($0) }.map(\.programName)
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
        let analysis = CrashAnalyzer.analyze(
            logText: rawLogText,
            launchState: finalState,
            stopWasRequested: session.stopWasRequested
        )
        let info = ProcessInfo.processInfo
        let peakRam = PrefixResourceSampler.currentResidentBytes(inPrefix: prefixPath)
        let finished = try ctx.sessionStore.finishSession(
            sessionID: sessionID,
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
