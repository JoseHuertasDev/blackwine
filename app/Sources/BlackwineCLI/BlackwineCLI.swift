// SPDX-License-Identifier: GPL-3.0-or-later

import BlackwineCore
import Foundation

@main
struct BlackwineCLI {
    /// Extracts `--json` strictly BEFORE any `--` passthrough delimiter so Windows tool
    /// arguments after `--` (e.g. `wine -- cmd /c echo hi --json`) are never altered or hijacked.
    private static func extractGlobalJSONFlag(_ args: [String]) -> (json: Bool, remaining: [String]) {
        var json = false
        var out: [String] = []
        var passedDelimiter = false
        for tok in args {
            if !passedDelimiter && tok == "--" {
                passedDelimiter = true
                out.append(tok)
                continue
            }
            if !passedDelimiter && tok == "--json" {
                json = true
                continue
            }
            out.append(tok)
        }
        return (json, out)
    }

    static func main() async {
        let rawArgs = Array(CommandLine.arguments.dropFirst())
        let (jsonMode, args) = extractGlobalJSONFlag(rawArgs)
        let ctx = CLIContext(json: jsonMode)

        guard let command = args.first else {
            emitHelp(CLIHelp.mainUsage(), topic: "main", json: jsonMode)
            exit(0)
        }

        let rest = Array(args.dropFirst())

        if command == "-h" || command == "--help" || command == "help" {
            if let topic = rest.first, let subHelp = CLIHelp.commandHelp(for: topic) {
                emitHelp(subHelp, topic: topic, json: jsonMode)
            } else {
                emitHelp(CLIHelp.mainUsage(), topic: "main", json: jsonMode)
            }
            exit(0)
        }

        if command == "--version" || command == "-v" || command == "version" {
            runVersion(ctx: ctx)
            return
        }

        if command == "_supervise" {
            await ExecCommands.runSupervisor(args: rest, ctx: ctx)
            return
        }

        if CLIHelp.wantsHelp(rest), let subHelp = CLIHelp.commandHelp(for: command) {
            emitHelp(subHelp, topic: command, json: jsonMode)
            exit(0)
        }

        // Backwards-compatible shortcut invocation `blackwinectl --launch <UUID> [files...]`
        if command == "--launch" || command == "launch" {
            await ExecCommands.runLaunch(args: rest, ctx: ctx)
            return
        }

        switch command {
        case "explain", "about":
            ReadCommands.runExplain(args: rest, ctx: ctx)
        case "runtime":
            ReadCommands.runRuntime(args: rest, ctx: ctx, defaultProbe: false)
        case "status":
            ReadCommands.runRuntime(args: rest, ctx: ctx, defaultProbe: true)
        case "system":
            ReadCommands.runSystem(args: rest, ctx: ctx, exitOnBlocked: false)
        case "requirements":
            ReadCommands.runSystem(args: rest, ctx: ctx, exitOnBlocked: true)
        case "apps":
            ReadCommands.runApps(args: rest, ctx: ctx)
        case "stores":
            ReadCommands.runStores(args: rest, ctx: ctx)
        case "prefixes":
            ReadCommands.runPrefixes(args: rest, ctx: ctx)
        case "caches":
            ReadCommands.runCaches(args: rest, ctx: ctx)
        case "inspect":
            ReadCommands.runInspect(args: rest, ctx: ctx)
        case "ps":
            ReadCommands.runPS(args: rest, ctx: ctx)
        case "sessions":
            SessionMemoryCommands.runSessions(args: rest, ctx: ctx)
        case "logs":
            SessionMemoryCommands.runLogs(args: rest, ctx: ctx)
        case "metrics":
            SessionMemoryCommands.runMetrics(args: rest, ctx: ctx)
        case "memory":
            SessionMemoryCommands.runMemory(args: rest, ctx: ctx)
        case "run":
            await ExecCommands.runDirect(args: rest, ctx: ctx)
        case "wine":
            await ExecCommands.runWineTool(args: rest, ctx: ctx)
        case "stop":
            ExecCommands.runStop(args: rest, ctx: ctx)
        case "aot":
            await ExecCommands.runAOT(args: rest, ctx: ctx, forceCompile: false)
        case "aot-compile":
            await ExecCommands.runAOT(args: rest, ctx: ctx, forceCompile: true)
        case "agent":
            ExecCommands.runAgent(args: rest, ctx: ctx)
        case "write-notices":
            runWriteNotices(args: rest, json: jsonMode)
        case "extract-icon":
            runExtractIcon(args: rest, json: jsonMode)
        default:
            CLIOutput.fail("Unknown command: \(command). Run '\(CLIHelp.programName) --help' for usage.", code: "unknown_command", json: jsonMode)
        }
    }

    private static func emitHelp(_ text: String, topic: String, json: Bool) {
        CLIOutput.emit(["topic": topic, "usage": text], json: json) { text }
    }

    private static func runVersion(ctx: CLIContext) {
        let rt = ctx.backend.discoverRuntime(probeVersion: false)
        let prov = BlackwineArchitecture.resolveProvenance(runtime: rt)
        CLIOutput.emit(prov, json: ctx.json) {
            "BlackWine \(prov.appVersion) (build \(prov.buildNumber)) · wine=\(prov.wineCommit) fex=\(prov.fexCommit) mullion=\(prov.mullionCommit)"
        }
    }

    private static func runWriteNotices(args: [String], json: Bool) {
        do {
            let parsed = try ParsedArgs.parse(args, valueFlags: ["--lang"])
            guard let outPath = parsed.positionals.first, parsed.positionals.count == 1 else {
                CLIOutput.fail("Usage: \(CLIHelp.programName) write-notices <output.md> [--lang en|es]", code: "usage", json: json)
            }
            var overrideLanguage: ResolvedLanguage?
            if let lang = parsed.string("--lang") {
                switch lang.lowercased() {
                case "en": overrideLanguage = .en
                case "es": overrideLanguage = .es
                default:
                    throw BlackwineError.invalidArgument("Unsupported language '\(lang)' (expected en or es).")
                }
            }
            let markdown = overrideLanguage.map { OpenSourceNotices.localizedNoticeMarkdown(language: $0) }
                ?? OpenSourceNotices.noticeMarkdown
            let outURL = URL(fileURLWithPath: outPath)
            try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(markdown.utf8).write(to: outURL, options: .atomic)
            CLIOutput.emit(["output_path": outURL.path], json: json) {
                "BlackWine open-source notices written to \(outURL.path)"
            }
        } catch {
            CLIOutput.fail(error, defaultCode: "io_error", json: json)
        }
    }

    private static func runExtractIcon(args: [String], json: Bool) {
        do {
            let parsed = try ParsedArgs.parse(args)
            guard parsed.positionals.count == 2 else {
                CLIOutput.fail("Usage: \(CLIHelp.programName) extract-icon <file.exe> <output.icns>", code: "usage", json: json)
            }
            let exe = URL(fileURLWithPath: parsed.positionals[0])
            let out = URL(fileURLWithPath: parsed.positionals[1])
            let icon = try PEIconExtractor.writeICNS(from: exe, to: out)
            CLIOutput.emit(["output_path": out.path, "width": "\(icon.width)", "height": "\(icon.height)"], json: json) {
                "Extracted icon (\(icon.width)x\(icon.height)) -> \(out.path) (\(icon.icnsData.count) bytes)"
            }
        } catch {
            CLIOutput.fail(error, defaultCode: "icon_error", json: json)
        }
    }
}
