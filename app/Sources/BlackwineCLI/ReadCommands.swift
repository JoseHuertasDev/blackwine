// SPDX-License-Identifier: GPL-3.0-or-later

import BlackwineCore
import Foundation

enum ReadCommands {
    // MARK: - explain

    /// Match the Markdown topic selection without changing the full architecture resource.
    private struct Explanation: Encodable {
        let topic: BlackwineArchitecture.Topic
        let doc: BlackwineArchitecture.Document

        enum Keys: String, CodingKey {
            case topic, summary, notWhatYouMightAssume, stack, repositories, provenance, paths
            case environmentVariables, prefixModel, graphicsModel, fexModel, limitations
        }

        func encode(to encoder: Encoder) throws {
            if topic == .all { return try doc.encode(to: encoder) }
            var output = encoder.container(keyedBy: Keys.self)
            try output.encode(topic, forKey: .topic)
            try output.encode(doc.summary, forKey: .summary)
            switch topic {
            case .all: break
            case .overview: try output.encode(doc.notWhatYouMightAssume, forKey: .notWhatYouMightAssume)
            case .architecture: try output.encode(doc.stack, forKey: .stack)
            case .repos:
                try output.encode(doc.repositories, forKey: .repositories)
                try output.encode(doc.provenance, forKey: .provenance)
            case .paths: try output.encode(doc.paths, forKey: .paths)
            case .env: try output.encode(doc.environmentVariables, forKey: .environmentVariables)
            case .prefix: try output.encode(doc.prefixModel, forKey: .prefixModel)
            case .graphics: try output.encode(doc.graphicsModel, forKey: .graphicsModel)
            case .fex: try output.encode(doc.fexModel, forKey: .fexModel)
            case .limitations: try output.encode(doc.limitations, forKey: .limitations)
            }
        }
    }

    static func runExplain(args: [String], ctx: CLIContext) {
        do {
            let parsed = try ParsedArgs.parse(args)
            guard parsed.positionals.count <= 1 else {
                throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) explain [topic]")
            }
            let topicRaw = parsed.positionals.first?.lowercased() ?? "all"
            guard let topic = BlackwineArchitecture.Topic(rawValue: topicRaw) else {
                let valid = BlackwineArchitecture.Topic.allCases.map(\.rawValue).joined(separator: ", ")
                throw BlackwineError.invalidArgument("Unknown explain topic '\(topicRaw)'. Valid topics: \(valid)")
            }
            let runtime = ctx.backend.discoverRuntime(probeVersion: false)
            let doc = BlackwineArchitecture.build(
                topic: topic,
                supportDirectory: ctx.supportDirectory,
                cachesDirectory: AppSettings.cachesDirectory,
                shortcutsDirectory: AppSettings.shortcutsDirectory,
                runtime: runtime
            )
            CLIOutput.emit(Explanation(topic: topic, doc: doc), json: ctx.json) {
                BlackwineArchitecture.renderMarkdown(doc, topic: topic)
            }
        } catch {
            CLIOutput.fail(error, json: ctx.json)
        }
    }

    // MARK: - runtime / status

    struct RuntimeReport: Encodable {
        let found: Bool
        let runtime: WineRuntime?
        let provenance: BlackwineArchitecture.RuntimeProvenance
        let loaderProbeStatus: String?
        let loaderProbeOK: Bool?
        let loaderProbeSummary: String?
        let hostSilicon: String
        let usesPreM4Tuning: Bool
    }

    static func runRuntime(args: [String], ctx: CLIContext, defaultProbe: Bool) {
        let parsed: ParsedArgs
        do {
            parsed = try ParsedArgs.parse(args, boolFlags: ["--probe", "--no-probe"])
            guard parsed.positionals.isEmpty else {
                throw BlackwineError.invalidArgument("Unexpected argument: \(parsed.positionals[0])")
            }
        } catch {
            CLIOutput.fail(error, json: ctx.json)
        }

        let shouldProbe = parsed.has("--no-probe") ? false : (parsed.has("--probe") || defaultProbe)
        let rt = ctx.backend.discoverRuntime(probeVersion: false)
        let provenance = BlackwineArchitecture.resolveProvenance(runtime: rt)
        let hostSilicon = AppleSiliconGeneration.current

        guard let rt else {
            let report = RuntimeReport(
                found: false,
                runtime: nil,
                provenance: provenance,
                loaderProbeStatus: nil,
                loaderProbeOK: nil,
                loaderProbeSummary: nil,
                hostSilicon: hostSilicon.rawValue,
                usesPreM4Tuning: hostSilicon.usesPreM4Tuning
            )
            if ctx.json {
                CLIOutput.emit(report, json: true) { "" }
                exit(1)
            }
            print(L10n.t(en: "BlackWine ARM64 Runtime: NOT FOUND", es: "Runtime ARM64 de BlackWine: NO ENCONTRADO"))
            exit(1)
        }

        let probe: EntitlementProbeResult? = shouldProbe ? WineBackend.probeLoaderEntitlements(rt.wineBinary) : nil
        let probeStatus: String?
        switch probe {
        case .ok: probeStatus = "ok"
        case .blockedByAMFI: probeStatus = "blocked_by_amfi"
        case .failed: probeStatus = "failed"
        case nil: probeStatus = nil
        }

        var enrichedRuntime = rt
        if case .ok(let v) = probe {
            enrichedRuntime.version = v
        }

        let report = RuntimeReport(
            found: true,
            runtime: enrichedRuntime,
            provenance: provenance,
            loaderProbeStatus: probeStatus,
            loaderProbeOK: probe?.isOK,
            loaderProbeSummary: probe?.summary,
            hostSilicon: hostSilicon.rawValue,
            usesPreM4Tuning: hostSilicon.usesPreM4Tuning
        )
        CLIOutput.emit(report, json: ctx.json) {
            var lines: [String] = [
                "BlackWine Runtime: \(enrichedRuntime.root.path) (\(enrichedRuntime.source.displayName))",
                "Architectures: \(enrichedRuntime.architectures.map(\.rawValue).joined(separator: ", ")) (0% Rosetta)",
                "Host Silicon: \(hostSilicon.displayName) (pre-M4 tuning: \(hostSilicon.usesPreM4Tuning ? "yes" : "no"))",
            ]
            if let probe {
                lines.append("Loader macOS 27: \(probe.summary)")
            }
            lines.append("FEX ARM64EC: \(enrichedRuntime.hasFEXArm64EC ? "yes" : "no") | FEX WoW64: \(enrichedRuntime.hasFEXWoW64 ? "yes" : "no") | FEXOfflineCompiler: \(enrichedRuntime.hasFEXOfflineCompiler ? "yes" : "no")")
            lines.append("DXMT: \(enrichedRuntime.hasDXMT ? "yes" : "no") | D3D12: \(enrichedRuntime.hasDXMTD3D12 ? "yes" : "no") | Metal 4: \(enrichedRuntime.hasMetal4 ? "yes" : "no") | WineMetalGL: \(enrichedRuntime.hasWineMetalGL ? "yes" : "no")")
            lines.append("MSync: \(enrichedRuntime.hasMSync ? "yes" : "no") | GnuTLS: \(enrichedRuntime.hasGnuTLS ? "yes" : "no") | Alloy FrameGen: \(enrichedRuntime.hasAlloyFrameGen ? "yes" : "no") | Wine Mono: \(enrichedRuntime.hasWineMono ? "yes" : "no")")
            lines.append("Commits: wine=\(provenance.wineCommit) fex=\(provenance.fexCommit) mullion=\(provenance.mullionCommit) alloy=\(provenance.alloyCommit)")
            return lines.joined(separator: "\n")
        }
    }

    // MARK: - system / requirements

    struct SystemReportJSON: Encodable {
        struct Item: Encodable {
            let id: String
            let title: String
            let detail: String
            let status: String
        }
        let chipName: String
        let siliconGeneration: String
        let usesPreM4Tuning: Bool
        let ramGB: Int
        let macOSVersion: String
        let freeDiskGB: Double
        let displayHz: Int
        let thermalState: String
        let lowPowerMode: Bool
        let onBattery: Bool
        let isBlocked: Bool
        let hasWarnings: Bool
        let items: [Item]
    }

    static func runSystem(args: [String], ctx: CLIContext, exitOnBlocked: Bool) {
        do {
            let parsed = try ParsedArgs.parse(args)
            guard parsed.positionals.isEmpty else {
                throw BlackwineError.invalidArgument("Unexpected argument: \(parsed.positionals[0])")
            }
        } catch {
            CLIOutput.fail(error, json: ctx.json)
        }

        let report = SystemRequirements.current()
        let info = ProcessInfo.processInfo
        let silicon = AppleSiliconGeneration.current
        let payload = SystemReportJSON(
            chipName: report.chipName,
            siliconGeneration: silicon.rawValue,
            usesPreM4Tuning: silicon.usesPreM4Tuning,
            ramGB: report.ramGB,
            macOSVersion: report.macOSVersion,
            freeDiskGB: (report.freeDiskGB * 10).rounded() / 10,
            displayHz: MacConditions.currentRefreshRate(),
            thermalState: SessionTelemetryPayload.thermalStateName(info.thermalState),
            lowPowerMode: info.isLowPowerModeEnabled,
            onBattery: MacConditions.isRunningOnBattery(),
            isBlocked: report.isBlocked,
            hasWarnings: report.hasWarnings,
            items: report.items.map {
                SystemReportJSON.Item(id: $0.id, title: $0.title, detail: $0.detail, status: $0.status.rawValue)
            }
        )
        CLIOutput.emit(payload, json: ctx.json) {
            let diskString = String(format: "%.1f GB", report.freeDiskGB)
            var out: [String] = [
                "BlackWine System: \(report.chipName) (\(silicon.rawValue)), \(report.ramGB) GB RAM, macOS \(report.macOSVersion), \(diskString) free, \(payload.displayHz) Hz",
                "Conditions: thermal=\(payload.thermalState) lowPower=\(payload.lowPowerMode ? "yes" : "no") onBattery=\(payload.onBattery ? "yes" : "no")",
            ]
            for item in report.items {
                let tag: String
                switch item.status {
                case .ok: tag = "[OK]"
                case .warning: tag = "[WARN]"
                case .blocked: tag = "[BLOCKED]"
                }
                out.append("  \(tag) \(item.title): \(item.detail)")
            }
            return out.joined(separator: "\n")
        }
        if exitOnBlocked && report.isBlocked {
            exit(1)
        }
    }

    // MARK: - apps

    struct AppListItem: Encodable {
        let id: UUID
        let name: String
        let kind: String
        let origin: String
        let executablePath: String
        let workingDirectory: String?
        let prefixID: UUID?
        let arguments: [String]
        let environment: [String: String]
        let graphics: GraphicsSettings
        let notes: String
        let lastOpened: Date?

        static func from(_ app: WindowsApp) -> AppListItem {
            let origin: String
            if let store = app.detectedStore {
                origin = "store:\(store.rawValue)"
            } else if app.steamShortcut != nil {
                origin = "steam-shortcut"
            } else {
                origin = "managed"
            }
            return AppListItem(
                id: app.id,
                name: app.name,
                kind: app.kind.rawValue,
                origin: origin,
                executablePath: app.executableURL.path,
                workingDirectory: app.workingDirectory?.path,
                prefixID: app.prefixID,
                arguments: app.arguments,
                environment: app.environment,
                graphics: app.graphics,
                notes: app.notes,
                lastOpened: app.lastOpened
            )
        }
    }

    static func runApps(args: [String], ctx: CLIContext) {
        guard let sub = args.first else {
            CLIOutput.fail("Usage: \(CLIHelp.programName) apps <list|get|add|update|remove> ...", code: "usage", json: ctx.json)
        }
        let rest = Array(args.dropFirst())
        do {
            switch sub {
            case "list":
                let parsed = try ParsedArgs.parse(rest, boolFlags: ["--managed-only", "--stores-only"])
                guard parsed.positionals.isEmpty else {
                    throw BlackwineError.invalidArgument("Unexpected argument: \(parsed.positionals[0])")
                }
                if parsed.has("--managed-only") && parsed.has("--stores-only") {
                    throw BlackwineError.invalidArgument("Cannot combine --managed-only and --stores-only.")
                }
                let saved = try ctx.library.loadStrict()
                let prefixes = try ctx.prefixManager.loadStrict()
                let discovered = StoreLibraryScanner.scan(prefixes: prefixes).map { $0.asWindowsApp() }
                let combined: [WindowsApp]
                if parsed.has("--managed-only") {
                    combined = saved
                } else if parsed.has("--stores-only") {
                    combined = discovered
                } else {
                    combined = AppLibrary.visible(saved: saved, discovered: discovered)
                }
                let items = combined.map(AppListItem.from)
                CLIOutput.emit(items, json: ctx.json) {
                    if items.isEmpty { return "No applications installed in BlackWine." }
                    return items.map { item in
                        "[\(item.origin)] \(item.name) · \(item.id.uuidString) · \(item.executablePath)"
                    }.joined(separator: "\n")
                }

            case "get":
                let parsed = try ParsedArgs.parse(rest)
                guard parsed.positionals.count == 1 else {
                    throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) apps get <app-id|name>")
                }
                let app = try ctx.resolveApp(parsed.positionals[0])
                let item = AppListItem.from(app)
                CLIOutput.emit(item, json: ctx.json) {
                    """
                    Name: \(item.name)
                    ID: \(item.id.uuidString)
                    Origin: \(item.origin) · Kind: \(item.kind)
                    Executable: \(item.executablePath)
                    WorkingDir: \(item.workingDirectory ?? "(executable folder)")
                    PrefixID: \(item.prefixID?.uuidString ?? "(shared default)")
                    Arguments: \(item.arguments.isEmpty ? "(none)" : item.arguments.joined(separator: " "))
                    Environment: \(item.environment.isEmpty ? "(none)" : item.environment.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ", "))
                    Graphics: profile=\(item.graphics.profile.rawValue) metal4=\(item.graphics.preferMetal4) metalfx=\(item.graphics.metalFXUpscaling) framegen=\(item.graphics.frameGeneration) hud=\(item.graphics.metalHUD) sync=\(item.graphics.syncMode.rawValue)
                    """
                }

            case "add":
                let parsed = try ParsedArgs.parse(
                    rest,
                    valueFlags: ["--name", "--kind", "--prefix", "--cwd", "--arg", "--env", "--notes"]
                )
                guard parsed.positionals.count == 1 else {
                    throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) apps add <exe-path> [--name ...] [--kind game|application] [--prefix <id|shared>] [--cwd ...] [--arg ...] [--env K=V]")
                }
                let exeURL = URL(fileURLWithPath: parsed.positionals[0]).standardizedFileURL
                guard FileManager.default.fileExists(atPath: exeURL.path) else {
                    throw BlackwineError.executableNotFound(path: exeURL.path)
                }
                let pe = try PEInspector.inspect(exeURL)
                guard !pe.isDLL else {
                    throw BlackwineError.notAWindowsExecutable(path: exeURL.lastPathComponent)
                }
                guard pe.machine.isSupportedByBlackwine else {
                    throw BlackwineError.unsupportedExecutableArchitecture(pe.machine.rawValue)
                }
                let kind = try parsed.strictEnum("--kind", as: AppKind.self) ?? .game
                let envMap = try CLIOutput.parseEnvAssignments(parsed.strings("--env"))
                try WineBackend.validateUserEnvironment(envMap)
                let runtime = ctx.backend.discoverRuntime(probeVersion: false)
                let prefix = try ctx.resolvePrefix(parsed.string("--prefix"), runtimeID: runtime?.id, createSharedIfMissing: true)
                let name = parsed.string("--name") ?? WindowsEntryClassifier.suggestedName(for: exeURL)
                let cwd = parsed.string("--cwd").map { URL(fileURLWithPath: $0).standardizedFileURL }
                let app = WindowsApp(
                    name: name,
                    kind: kind,
                    folder: exeURL.deletingLastPathComponent(),
                    executableRelativePath: exeURL.lastPathComponent,
                    prefixID: prefix.id,
                    arguments: parsed.strings("--arg"),
                    workingDirectory: cwd,
                    environment: envMap,
                    graphics: GraphicsSettings(profile: ctx.settings.defaultProfile),
                    notes: parsed.string("--notes") ?? ""
                )
                try ctx.library.add(app)
                let item = AppListItem.from(app)
                CLIOutput.emit(item, json: ctx.json) {
                    "Added \(app.name) (\(app.id.uuidString)) -> \(app.executableURL.path)"
                }

            case "update":
                let parsed = try ParsedArgs.parse(
                    rest,
                    valueFlags: [
                        "--name", "--kind", "--exe", "--cwd", "--prefix", "--notes",
                        "--profile", "--metal4", "--metalfx", "--framegen", "--metal-hud", "--sync",
                        "--set-env", "--unset-env", "--arg",
                    ],
                    boolFlags: ["--clear-args", "--clear-env"]
                )
                guard parsed.positionals.count == 1 else {
                    throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) apps update <app-id|name> [options]")
                }
                var app = try ctx.resolveApp(parsed.positionals[0], includeStores: false)
                if let name = parsed.string("--name") {
                    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw BlackwineError.invalidArgument("--name cannot be empty.")
                    }
                    app.name = name
                }
                if let kind = try parsed.strictEnum("--kind", as: AppKind.self) { app.kind = kind }
                if let exeRaw = parsed.string("--exe") {
                    let exeURL = URL(fileURLWithPath: exeRaw).standardizedFileURL
                    guard FileManager.default.fileExists(atPath: exeURL.path) else {
                        throw BlackwineError.executableNotFound(path: exeURL.path)
                    }
                    let pe = try PEInspector.inspect(exeURL)
                    guard !pe.isDLL else {
                        throw BlackwineError.notAWindowsExecutable(path: exeURL.lastPathComponent)
                    }
                    guard pe.machine.isSupportedByBlackwine else {
                        throw BlackwineError.unsupportedExecutableArchitecture(pe.machine.rawValue)
                    }
                    app.folder = exeURL.deletingLastPathComponent()
                    app.executableRelativePath = exeURL.lastPathComponent
                }
                if let cwdRaw = parsed.string("--cwd") {
                    app.workingDirectory = cwdRaw.isEmpty ? nil : URL(fileURLWithPath: cwdRaw).standardizedFileURL
                }
                if let prefixRef = parsed.string("--prefix") {
                    let prefix = try ctx.resolvePrefix(prefixRef, createSharedIfMissing: true)
                    app.prefixID = prefix.id
                }
                if let notes = parsed.string("--notes") { app.notes = notes }
                if let prof = try parsed.strictEnum("--profile", as: PerformanceProfile.self) {
                    app.graphics.profile = prof
                }
                if let v = try parsed.strictBool("--metal4") { app.graphics.preferMetal4 = v }
                if let v = try parsed.strictBool("--metalfx") { app.graphics.metalFXUpscaling = v }
                if let v = try parsed.strictBool("--framegen") { app.graphics.frameGeneration = v }
                if let v = try parsed.strictBool("--metal-hud") { app.graphics.metalHUD = v }
                if let sync = try parsed.strictEnum("--sync", as: SyncMode.self) {
                    app.graphics.syncMode = sync
                }
                if parsed.has("--clear-args") { app.arguments = [] }
                let newArgs = parsed.strings("--arg")
                if !newArgs.isEmpty { app.arguments = newArgs }
                if parsed.has("--clear-env") { app.environment = [:] }
                for key in parsed.strings("--unset-env") {
                    app.environment.removeValue(forKey: key)
                }
                let setEnv = try CLIOutput.parseEnvAssignments(parsed.strings("--set-env"))
                for (k, v) in setEnv { app.environment[k] = v }
                try WineBackend.validateUserEnvironment(app.environment)

                try ctx.library.update(app)
                let item = AppListItem.from(app)
                CLIOutput.emit(item, json: ctx.json) {
                    "Updated \(app.name) (\(app.id.uuidString))"
                }

            case "remove":
                let parsed = try ParsedArgs.parse(rest)
                guard parsed.positionals.count == 1 else {
                    throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) apps remove <app-id|name>")
                }
                let app = try ctx.resolveApp(parsed.positionals[0], includeStores: false)
                try ctx.library.remove(id: app.id)
                CLIOutput.emit(["removed_id": app.id.uuidString, "name": app.name], json: ctx.json) {
                    "Removed \(app.name) (\(app.id.uuidString)) from library."
                }

            default:
                CLIOutput.fail("Unknown apps subcommand: \(sub)", code: "usage", json: ctx.json)
            }
        } catch {
            CLIOutput.fail(error, defaultCode: "apps_error", json: ctx.json)
        }
    }

    // MARK: - stores

    struct StoreGameJSON: Encodable {
        let id: String
        let stableUUID: UUID
        let store: String
        let storeGameID: String
        let name: String
        let prefixID: UUID
        let installDirectory: String
        let launchExecutable: String
        let launchArguments: [String]
    }

    static func runStores(args: [String], ctx: CLIContext) {
        let sub = args.first ?? "scan"
        let rest = args.isEmpty ? [] : Array(args.dropFirst())
        do {
            switch sub {
            case "scan":
                let parsed = try ParsedArgs.parse(rest)
                guard parsed.positionals.isEmpty else {
                    throw BlackwineError.invalidArgument("Unexpected argument: \(parsed.positionals[0])")
                }
                let prefixes = try ctx.prefixManager.loadStrict()
                let games = StoreLibraryScanner.scan(prefixes: prefixes)
                let payload = games.map {
                    StoreGameJSON(
                        id: $0.id,
                        stableUUID: $0.stableUUID,
                        store: $0.store.rawValue,
                        storeGameID: $0.storeGameID,
                        name: $0.name,
                        prefixID: $0.prefixID,
                        installDirectory: $0.installDirectory.path,
                        launchExecutable: $0.launchExecutable.path,
                        launchArguments: $0.launchArguments
                    )
                }
                CLIOutput.emit(payload, json: ctx.json) {
                    if payload.isEmpty { return "No store games detected across BlackWine prefixes." }
                    return payload.map { "[\($0.store)] \($0.name) (\($0.storeGameID)) · \($0.installDirectory)" }
                        .joined(separator: "\n")
                }
            default:
                CLIOutput.fail("Usage: \(CLIHelp.programName) stores scan [--json]", code: "usage", json: ctx.json)
            }
        } catch {
            CLIOutput.fail(error, defaultCode: "stores_error", json: ctx.json)
        }
    }

    // MARK: - prefixes

    struct PrefixSummary: Encodable {
        let id: UUID
        let name: String
        let path: String
        let sharedWindows: Bool
        let initialized: Bool
        let hasWineMono: Bool
        let runningProcesses: Int
    }

    static func runPrefixes(args: [String], ctx: CLIContext) {
        guard let sub = args.first else {
            CLIOutput.fail("Usage: \(CLIHelp.programName) prefixes <list|inspect> ...", code: "usage", json: ctx.json)
        }
        let rest = Array(args.dropFirst())
        do {
            switch sub {
            case "list":
                let parsed = try ParsedArgs.parse(rest)
                guard parsed.positionals.isEmpty else {
                    throw BlackwineError.invalidArgument("Unexpected argument: \(parsed.positionals[0])")
                }
                let prefixes = try ctx.prefixManager.loadStrict()
                let items = prefixes.map { p in
                    PrefixSummary(
                        id: p.id,
                        name: p.name,
                        path: p.path.path,
                        sharedWindows: p.sharedWindows == true,
                        initialized: p.isInitialized(),
                        hasWineMono: p.hasWineMonoSupport(),
                        runningProcesses: PrefixProcessInspector.processes(inPrefix: p.path.path).count
                    )
                }
                CLIOutput.emit(items, json: ctx.json) {
                    if items.isEmpty { return "No BlackWine prefixes initialized yet." }
                    return items.map { p in
                        let role = p.sharedWindows ? "shared" : "isolated"
                        return "[\(role)] \(p.name) · \(p.id.uuidString) · init=\(p.initialized ? "yes" : "no") · mono=\(p.hasWineMono ? "yes" : "no") · procs=\(p.runningProcesses) · \(p.path)"
                    }.joined(separator: "\n")
                }

            case "inspect":
                let parsed = try ParsedArgs.parse(rest, boolFlags: ["--no-shortcuts"])
                guard parsed.positionals.count <= 1 else {
                    throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) prefixes inspect [prefix-id|name|shared] [--no-shortcuts]")
                }
                let prefix = try ctx.resolvePrefix(parsed.positionals.first)
                let runtime = ctx.backend.discoverRuntime(probeVersion: false)
                let details = EcosystemInspector.inspectPrefix(
                    prefix,
                    runtime: runtime,
                    includeShortcuts: !parsed.has("--no-shortcuts")
                )
                CLIOutput.emit(details, json: ctx.json) {
                    var lines: [String] = [
                        "Prefix: \(details.name) (\(details.id.uuidString))",
                        "Path: \(details.path)",
                        "Mode: \(details.sharedWindows ? "shared Windows" : "isolated") · Initialized: \(details.initialized ? "yes" : "no") · Mono: \(details.hasWineMono ? "yes" : "no") · Running procs: \(details.runningProcessCount)",
                        "Drives:",
                    ]
                    for d in details.drives {
                        let free = d.freeGB.map { String(format: " (%.1f GB free)", $0) } ?? ""
                        lines.append("  \(d.letter) -> \(d.targetPath) [exists=\(d.exists ? "yes" : "no")\(free)]")
                    }
                    if !details.registeredSchemes.isEmpty {
                        lines.append("Registered URL schemes: \(details.registeredSchemes.joined(separator: ", "))")
                    }
                    let presentDLLs = details.keyDLLs.filter(\.exists).map(\.name)
                    let missingDLLs = details.keyDLLs.filter { !$0.exists }.map(\.name)
                    lines.append("Key DLLs present (\(presentDLLs.count)): \(presentDLLs.joined(separator: ", "))")
                    if !missingDLLs.isEmpty {
                        lines.append("Key DLLs absent (\(missingDLLs.count)): \(missingDLLs.joined(separator: ", "))")
                    }
                    if !details.shortcuts.isEmpty {
                        lines.append("Shortcuts (\(details.shortcuts.count)):")
                        for s in details.shortcuts.prefix(20) {
                            lines.append("  \(s.displayName) -> \(s.targetWindowsPath)")
                        }
                    }
                    return lines.joined(separator: "\n")
                }

            default:
                CLIOutput.fail("Usage: \(CLIHelp.programName) prefixes <list|inspect> ...", code: "usage", json: ctx.json)
            }
        } catch {
            CLIOutput.fail(error, defaultCode: "prefix_error", json: ctx.json)
        }
    }

    // MARK: - caches

    static func runCaches(args: [String], ctx: CLIContext) {
        let sub = args.first ?? "status"
        let rest = args.isEmpty ? [] : Array(args.dropFirst())
        do {
            switch sub {
            case "status":
                let parsed = try ParsedArgs.parse(rest)
                guard parsed.positionals.isEmpty else {
                    throw BlackwineError.invalidArgument("Unexpected argument: \(parsed.positionals[0])")
                }
                let status = EcosystemInspector.cacheStatus()
                CLIOutput.emit(status, json: ctx.json) {
                    """
                    FEX AOT cache: \(status.fexCacheDirectory)
                      compiled=\(status.fexCompiledCaches) ready=\(status.fexReadyCodeMaps) pending=\(status.fexPendingCodeMaps) size=\(CLIOutput.formatBytes(status.fexTotalBytes))
                    Mullion/DXMT caches:
                      files=\(status.mullionCacheFiles) size=\(CLIOutput.formatBytes(status.mullionCacheBytes))
                    """
                }
            default:
                CLIOutput.fail("Usage: \(CLIHelp.programName) caches status [--json]", code: "usage", json: ctx.json)
            }
        } catch {
            CLIOutput.fail(error, defaultCode: "caches_error", json: ctx.json)
        }
    }

    // MARK: - inspect

    struct InspectReport: Encodable {
        let path: String
        let fileName: String
        let kind: String
        let reason: String
        let suggestedName: String
        let peMachine: String?
        let peSubsystem: String?
        let isDLL: Bool?
        let supportedByBlackwine: Bool?
        let hasIcon: Bool
    }

    static func runInspect(args: [String], ctx: CLIContext) {
        do {
            let parsed = try ParsedArgs.parse(args)
            guard parsed.positionals.count == 1 else {
                throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) inspect <file.exe|msi> [--json]")
            }
            let url = URL(fileURLWithPath: parsed.positionals[0]).standardizedFileURL
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
                throw BlackwineError.notFound("File not found: \(url.path)")
            }
            if url.pathExtension.lowercased() == "exe" {
                _ = try PEInspector.inspect(url)
            }
            let analysis = WindowsEntryClassifier.classify(url)
            let icon = url.pathExtension.lowercased() == "exe" ? (try? PEIconExtractor.extract(from: url)) : nil
            let report = InspectReport(
                path: url.path,
                fileName: url.lastPathComponent,
                kind: analysis.kind.rawValue,
                reason: analysis.reason,
                suggestedName: analysis.suggestedName,
                peMachine: analysis.peInfo?.machine.rawValue,
                peSubsystem: analysis.peInfo?.subsystem.rawValue,
                isDLL: analysis.peInfo?.isDLL,
                supportedByBlackwine: analysis.peInfo?.machine.isSupportedByBlackwine,
                hasIcon: icon != nil
            )
            CLIOutput.emit(report, json: ctx.json) {
                var lines = [
                    "File: \(url.lastPathComponent)",
                    "Kind: \(analysis.kind.rawValue) (\(analysis.reason))",
                    "Suggested name: \(analysis.suggestedName)",
                ]
                if let pe = analysis.peInfo {
                    lines.append("PE: \(pe.machine.rawValue) · \(pe.subsystem.rawValue) · DLL=\(pe.isDLL) · supported=\(pe.machine.isSupportedByBlackwine)")
                }
                if let icon {
                    lines.append("PE icon: yes (\(icon.width)x\(icon.height), icns \(icon.icnsData.count) bytes)")
                }
                return lines.joined(separator: "\n")
            }
        } catch {
            CLIOutput.fail(error, defaultCode: "inspect_error", json: ctx.json)
        }
    }

    // MARK: - ps

    static func runPS(args: [String], ctx: CLIContext) {
        let processes: [EcosystemInspector.LiveProcessInfo]
        do {
            let parsed = try ParsedArgs.parse(args, valueFlags: ["--prefix"])
            guard parsed.positionals.isEmpty else {
                throw BlackwineError.invalidArgument("Unexpected argument: \(parsed.positionals[0])")
            }
            let prefixRef = parsed.string("--prefix")
            if let prefixRef, prefixRef.lowercased() != "all" {
                let prefix = try ctx.resolvePrefix(prefixRef)
                processes = EcosystemInspector.liveProcesses(inPrefixPath: prefix.path.path)
            } else {
                let prefixes = try ctx.prefixManager.loadStrict()
                processes = EcosystemInspector.liveProcesses(inPrefixes: prefixes)
            }
        } catch {
            CLIOutput.fail(error, defaultCode: "prefix_error", json: ctx.json)
        }

        CLIOutput.emit(processes, json: ctx.json) {
            if processes.isEmpty { return "No active Wine processes in BlackWine prefixes." }
            return processes.map { p in
                let kind = p.isBackgroundService ? "bg" : "app"
                let mb = String(format: "%.1f MB", Double(p.residentBytes) / 1_048_576.0)
                return "PID \(p.pid) [\(kind)] \(p.programName) · \(mb) · \(p.commandLine)"
            }.joined(separator: "\n")
        }
    }
}
