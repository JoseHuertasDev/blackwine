// SPDX-License-Identifier: GPL-3.0-or-later

import BlackwineCore
import Foundation

@main
struct BlackwineCLI {
    static func main() async {
        let rawArgs = Array(CommandLine.arguments.dropFirst())
        let jsonMode = rawArgs.contains("--json")
        let ctx = CLIContext(json: jsonMode)

        guard let command = rawArgs.first else {
            printUsage()
            exit(0)
        }

        let rest = Array(rawArgs.dropFirst())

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
            ReadCommands.runSystem(ctx: ctx, exitOnBlocked: false)
        case "requirements":
            ReadCommands.runSystem(ctx: ctx, exitOnBlocked: true)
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
        case "-h", "--help", "help":
            printUsage()
        default:
            CLIOutput.fail("Unknown command: \(command). Run 'blackwinectl --help' for usage.", code: "unknown_command", json: jsonMode)
        }
    }

    private static func printUsage() {
        print("""
        blackwinectl: Native ARM64 CLI for BlackWine (Wine 12+ ARM64/ARM64EC + FEX + Mullion/DXMT)
        Add --json to any command for a versioned JSON envelope ({schema_version, ok, data|error}).

        Architecture & System:
          blackwinectl explain [all|overview|architecture|repos|paths|env|prefix|graphics|fex|limitations]
          blackwinectl runtime [--probe]
          blackwinectl status
          blackwinectl system
          blackwinectl requirements

        Installed Ecosystem:
          blackwinectl apps <list|get|add|update|remove> ...
          blackwinectl stores scan
          blackwinectl prefixes <list|inspect> [id|name|shared]
          blackwinectl caches status
          blackwinectl inspect <file.exe|msi>
          blackwinectl ps [--prefix <id|name|shared|all>]

        Sessions, Logs & Metrics:
          blackwinectl sessions <list|get|diff|annotate|delete> ...
          blackwinectl logs <session-id|latest> [--tail N] [--grep PAT] [--redact]
          blackwinectl metrics <session-id|latest> [--samples]

        Shared Agent Memory:
          blackwinectl memory <list|search|get|add|update|delete|context> ...

        Execution & Control:
          blackwinectl launch <app-id|name> [--dry-run] [--detach] [--env K=V] [--arg ...] [files...]
          blackwinectl run <file.exe|msi> [--prefix <id|shared>] [--cwd <dir>] [--env K=V] [--detach] [-- args...]
          blackwinectl wine [--prefix <id|shared>] [--env K=V] [--detach] <tool> [args...]
          blackwinectl stop [<session-id>|--app <id|name>|--prefix <id|shared>] [--force]
          blackwinectl aot [status|compile]

        Utilities & Agent Integration:
          blackwinectl agent <status|install-cli|mcp-config>
          blackwinectl write-notices <output.md> [--lang en|es]
          blackwinectl extract-icon <file.exe> <output.icns>
        """)
    }

    private static func runWriteNotices(args: [String], json: Bool) {
        guard let outPath = args.first else {
            CLIOutput.fail("Usage: blackwinectl write-notices <output.md> [--lang en|es]", code: "usage", json: json)
        }
        var overrideLanguage: ResolvedLanguage?
        if args.count >= 3 && args[1] == "--lang" {
            switch args[2].lowercased() {
            case "en": overrideLanguage = .en
            case "es": overrideLanguage = .es
            default: CLIOutput.fail("Unsupported language '\(args[2])' (expected en or es).", code: "invalid_argument", json: json)
            }
        }
        let markdown = overrideLanguage.map { OpenSourceNotices.localizedNoticeMarkdown(language: $0) }
            ?? OpenSourceNotices.noticeMarkdown
        let outURL = URL(fileURLWithPath: outPath)
        do {
            try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(markdown.utf8).write(to: outURL, options: .atomic)
            CLIOutput.emit(["output_path": outURL.path], json: json) {
                "BlackWine open-source notices written to \(outURL.path)"
            }
        } catch {
            CLIOutput.fail(error.localizedDescription, code: "io_error", json: json)
        }
    }

    private static func runExtractIcon(args: [String], json: Bool) {
        guard args.count >= 2 else {
            CLIOutput.fail("Usage: blackwinectl extract-icon <file.exe> <output.icns>", code: "usage", json: json)
        }
        let exe = URL(fileURLWithPath: args[0])
        let out = URL(fileURLWithPath: args[1])
        do {
            let icon = try PEIconExtractor.writeICNS(from: exe, to: out)
            CLIOutput.emit(["output_path": out.path, "width": "\(icon.width)", "height": "\(icon.height)"], json: json) {
                "Extracted icon (\(icon.width)x\(icon.height)) -> \(out.path) (\(icon.icnsData.count) bytes)"
            }
        } catch {
            CLIOutput.fail(error.localizedDescription, code: "icon_error", json: json)
        }
    }
}
