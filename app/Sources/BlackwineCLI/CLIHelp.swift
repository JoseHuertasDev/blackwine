// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum CLIHelp {
    static var programName: String {
        let base = URL(fileURLWithPath: CommandLine.arguments.first ?? "blackwine").lastPathComponent
        return base == "blackwinectl" ? "blackwinectl" : "blackwine"
    }

    static func wantsHelp(_ args: [String]) -> Bool {
        guard let first = args.first else { return false }
        if first == "-h" || first == "--help" || first == "help" { return true }
        // Only treat trailing --help/-h as CLI help before a `--` passthrough delimiter.
        for token in args {
            if token == "--" { return false }
            if token == "-h" || token == "--help" { return true }
        }
        return false
    }

    static func mainUsage() -> String {
        let p = programName
        return """
        \(p): Native ARM64 CLI for BlackWine (Wine 12+ ARM64/ARM64EC + FEX + Mullion/DXMT)
        Zero Rosetta 2 · Zero GPTK/D3DMetal · Shared Windows prefix by default.
        Add --json to any command for a versioned JSON envelope ({schema_version, ok, data|error}).
        Run '\(p) <command> --help' for full flags and examples.

        Architecture & System:
          \(p) explain [topic]                  How BlackWine works (repos, stack, paths, env, graphics, fex)
          \(p) runtime [--probe]                Active ARM64 runtime, capabilities, and pinned commits
          \(p) system                           Host Apple Silicon chip, RAM, macOS, disk, thermal & power
          \(p) status | requirements            Legacy aliases (status probes loader; requirements exits 1 if blocked)

        Installed Ecosystem:
          \(p) apps <list|get|add|update|remove> Manage library apps and view detected store games
          \(p) stores scan                      Scan Steam, Epic, GOG, EA, and Ubisoft manifests in prefixes
          \(p) prefixes <list|inspect>          Inspect shared/isolated prefixes, drives, DLLs, schemes & .lnk
          \(p) caches status                    Inspect FEX AOT code cache and Mullion shader caches
          \(p) inspect <file.exe|msi>           Inspect PE architecture (x64/x86/ARM64), GUI/CUI & installer type
          \(p) ps [--prefix shared|all|<id>]    List live Wine processes (PID, RAM, background vs app)

        Sessions, Logs & Metrics:
          \(p) sessions <list|get|diff|annotate|delete> Inspect live/past runs, factual diffs & verdicts
          \(p) logs [session-id|latest]         Tail, grep, or redact raw session logs
          \(p) metrics [session-id|latest]      Read Mullion frame metrics and periodic RAM/thermal samples

        Shared Agent Memory:
          \(p) memory <list|search|get|add|update|delete|context> Persistent facts, experiments & preferences

        Execution & Control:
          \(p) launch <app> [--dry-run|--detach] Preview resolved env/command or launch a library app
          \(p) run <file.exe|msi>               Run an installer or executable inside a BlackWine prefix
          \(p) wine <tool> [args...]            Run Wine tools (reg, msiexec, wineboot, cmd) in a prefix
          \(p) stop <session-id|--app|--prefix> Stop a running session, app, or prefix
          \(p) aot [status|compile]             Check or compile FEX offline AOT code cache

        Agent Integration & Utilities:
          \(p) agent <status|install-cli|mcp-config> Link CLI to ~/.local/bin or print MCP config
          \(p) version | --version              Print BlackWine version and build number
          \(p) write-notices <out.md> [--lang en|es] Write open-source license notices
          \(p) extract-icon <file.exe> <out.icns>    Extract PE icon to .icns
        """
    }

    static func commandHelp(for command: String) -> String? {
        let p = programName
        switch command {
        case "explain", "about":
            return """
            Usage: \(p) explain [topic] [--json]

            Print authoritative facts about BlackWine's architecture, repos, pinned commits,
            local paths, environment variables, prefix model, graphics/FEX rules, and limitations.

            Topics:
              all (default), overview, architecture, repos, paths, env, prefix, graphics, fex, limitations

            Examples:
              \(p) explain overview
              \(p) explain env --json
              \(p) explain repos --json
            """

        case "runtime", "status":
            return """
            Usage: \(p) runtime [--probe] [--no-probe] [--json]
                   \(p) status [--json]

            Inspect the discovered native ARM64 runtime, capabilities (FEX, DXMT, D3D12, Metal 4,
            MSync, GnuTLS, Alloy FrameGen, Wine Mono), and pinned component commits.

            Flags:
              --probe       Run 'wine --version' to verify macOS 27 cross-architecture entitlements
              --no-probe    Skip loader execution probe
              --json        Output versioned JSON envelope

            Examples:
              \(p) runtime --json
              \(p) runtime --probe
            """

        case "system", "requirements":
            return """
            Usage: \(p) system [--json]
                   \(p) requirements [--json]

            Inspect Apple Silicon chip/generation, pre-M4 tuning status, RAM, macOS version,
            free disk space, display refresh rate, thermal state, battery, and Low Power Mode.
            'requirements' exits with code 1 if any minimum requirement is blocked.
            """

        case "apps":
            return """
            Usage:
              \(p) apps list [--managed-only | --stores-only] [--json]
              \(p) apps get <app-id|name> [--json]
              \(p) apps add <exe-path> [--name NAME] [--kind game|application] [--prefix ID|shared]
                                       [--cwd DIR] [--arg ARG]... [--env KEY=VALUE]... [--notes TEXT] [--json]
              \(p) apps update <app-id|name> [--name NAME] [--kind game|application] [--exe PATH]
                                             [--cwd DIR] [--prefix ID|shared] [--notes TEXT]
                                             [--profile powerSaver|balanced|maximum]
                                             [--metal4 true|false] [--metalfx true|false]
                                             [--framegen true|false] [--metal-hud true|false]
                                             [--sync automatic|msync|off]
                                             [--arg ARG]... [--clear-args]
                                             [--set-env K=V]... [--unset-env K]... [--clear-env] [--json]
              \(p) apps remove <app-id|name> [--json]

            Manage locally registered apps (live-reloaded by BlackWine.app) and view store games.

            Examples:
              \(p) apps list --json
              \(p) apps add "/Volumes/Games/MyGame/game.exe" --name "My Game" --kind game
              \(p) apps update "My Game" --set-env MULLION_LOG_LEVEL=debug --metal-hud true
            """

        case "stores":
            return """
            Usage: \(p) stores scan [--json]

            Scan all BlackWine prefixes for installed games from Steam, Epic Games, GOG, EA App,
            and Ubisoft Connect.
            """

        case "prefixes":
            return """
            Usage:
              \(p) prefixes list [--json]
              \(p) prefixes inspect [prefix-id|name|shared] [--no-shortcuts] [--json]

            Inspect Windows prefixes (shared by default): dosdevices drive letters & free space,
            installed DLLs in system32 (FEX, Mullion, VC++, XInput), Wine Mono, registered URL
            protocol schemes, and Start Menu / Desktop .lnk shortcuts.

            Examples:
              \(p) prefixes list --json
              \(p) prefixes inspect shared --json
            """

        case "caches":
            return """
            Usage: \(p) caches status [--json]

            Inspect FEX AOT code caches (compiled caches, ready/pending codemaps, byte size)
            and Mullion/DXMT shader caches.
            """

        case "inspect":
            return """
            Usage: \(p) inspect <file.exe|msi> [--json]

            Inspect a Windows binary or installer: PE architecture (x86-64, x86, arm64, arm64ec),
            subsystem (GUI/CUI), DLL flag, icon availability, and installer classification.
            """

        case "ps":
            return """
            Usage: \(p) ps [--prefix shared|all|<prefix-id|name>] [--json]

            List live Wine processes scoped to BlackWine prefixes with PID, program name,
            command line, background-service classification, resident RAM, and start time.
            """

        case "sessions":
            return """
            Usage:
              \(p) sessions list [--app <id|name>] [--running] [--limit N] [--redact] [--json]
              \(p) sessions get [session-id|latest] [--redact] [--json]
              \(p) sessions diff <from-session-id> <to-session-id> [--redact] [--json]
              \(p) sessions annotate [session-id|latest] [--verdict works|crashed|visual|stutters|incomplete]
                                                         [--note TEXT] [--tag TAG]... [--author NAME] [--redact] [--json]
              \(p) sessions delete <session-id> [--json]

            Query live and past BlackWine sessions (recorded across GUI, shortcuts, and CLI)
            with exact runtime commits, effective environment, logs, Mullion metrics, and factual diffs.

            Examples:
              \(p) sessions list --limit 10 --json
              \(p) sessions get latest --json
              \(p) sessions diff <old-id> latest --json
              \(p) sessions annotate latest --verdict works --note "Smooth 60 FPS after cache warm-up"
            """

        case "logs":
            return """
            Usage: \(p) logs [session-id|latest] [--tail N] [--grep PATTERN] [--redact] [--json]

            Read or filter raw log lines from a live or completed session.

            Flags:
              --tail N         Return last N matching lines (default: 200)
              --grep PATTERN   Case-insensitive substring filter
              --redact         Replace macOS username/home paths and tokens
              --json           Output versioned JSON envelope

            Examples:
              \(p) logs latest --tail 100
              \(p) logs latest --grep "err:" --json
            """

        case "metrics":
            return """
            Usage: \(p) metrics [session-id|latest] [--samples] [--json]

            Read Mullion HUD-free frame metrics (FPS avg, 1% low, P95 frame time, stutters, PSO
            compiles, Metal API, resolution) and optional periodic RAM/thermal/process samples.

            Examples:
              \(p) metrics latest --samples --json
            """

        case "memory":
            return """
            Usage:
              \(p) memory list [--scope SCOPE] [--kind KIND] [--tag TAG] [--redact] [--json]
              \(p) memory search <query...> [--scope SCOPE] [--redact] [--json]
              \(p) memory get <id> [--redact] [--json]
              \(p) memory add --scope <scope> --kind <kind> --title <title> --body <body>
                              [--tag TAG]... [--session SESSION_ID]... [--author NAME] [--redact] [--json]
              \(p) memory update <id> [--scope ...] [--kind ...] [--title ...] [--body ...]
                                      [--tag TAG]... [--add-session SESSION_ID]... [--author NAME] [--redact] [--json]
              \(p) memory delete <id> [--json]
              \(p) memory context --app <id|name> [--sessions N] [--redact] [--json]

            Persistent local memory shared across AI agents and sessions.
            --redact filters personal paths and known secrets in output only. Stored notes remain unchanged.
            Recommended scopes: global, app:<uuid>, game:<slug>, prefix:<uuid>, store:<store>.
            Suggested kinds: fact, experiment, working_config, ruled_out, preference, workaround, note.

            Examples:
              \(p) memory context --app "Spider-Man" --json
              \(p) memory add --scope game:rdr2 --kind fact --title "Needs Rockstar Launcher" --body "Direct RDR2.exe exits without launcher."
              \(p) memory search "launcher" --json
            """

        case "launch":
            return """
            Usage: \(p) launch <app-id|name> [--dry-run] [--detach] [--env K=V]... [--arg ARG]...
                                             [--log-level errors|standard|verbose] [--no-aot] [--json] [files...]

            Preview (--dry-run) or launch a registered BlackWine app.

            Flags:
              --dry-run        Resolve exact command and every Wine/FEX/Mullion env var without modifying disk or launching
              --detach         Start in background and return data.sessionID, PID, and log/metrics paths immediately
              --env K=V        One-shot environment override (repeatable)
              --arg ARG        Append extra argument (repeatable)
              --log-level      errors, standard, or verbose
              --no-aot         Skip post-exit FEX offline AOT compilation

            Examples:
              \(p) launch "Spider-Man" --dry-run --json
              \(p) launch "Spider-Man" --detach --env MULLION_LOG_LEVEL=debug --json
            """

        case "run":
            return """
            Usage: \(p) run <file.exe|msi> [--prefix ID|shared] [--cwd DIR] [--env K=V]...
                                           [--log-level errors|standard|verbose] [--detach] [--json] [-- args...]

            Run an arbitrary Windows executable or MSI installer inside a BlackWine prefix
            (recording a session with logs and metrics).

            Examples:
              \(p) run ~/Downloads/vc_redist.x64.exe --prefix shared -- /install /quiet /norestart
              \(p) run /Volumes/Games/Setup.exe --detach --json
            """

        case "wine":
            return """
            Usage: \(p) wine [--prefix ID|shared] [--cwd DIR] [--env K=V]... [--detach] [--json] [--] <tool> [args...]

            Run a Wine utility (reg, msiexec, wineboot, cmd, winecfg, etc.) inside a BlackWine
            prefix using BlackWine's native ARM64 runtime.

            Examples:
              \(p) wine -- reg query "HKLM\\Software\\Microsoft\\VisualStudio"
              \(p) wine --prefix shared -- wineboot --update
            """

        case "stop":
            return """
            Usage: \(p) stop <session-id> [--force] [--json]
                   \(p) stop --app <app-id|name> [--force] [--json]
                   \(p) stop --prefix <prefix-id|name|shared> [--force] [--json]

            Gracefully stop a running session, app, or prefix (or send SIGKILL / wineserver -k9 with --force).
            """

        case "aot", "aot-compile":
            return """
            Usage: \(p) aot [status|compile] [--json]

            Check FEX AOT code cache stats or run offline compilation (FEXOfflineCompiler64.exe).
            """

        case "agent":
            return """
            Usage:
              \(p) agent status [--json]
              \(p) agent install-cli [--json]
              \(p) agent mcp-config [--json]

            Inspect bundled CLI/MCP/MCPB/Skill paths, symlink 'blackwine' and 'blackwinectl'
            into ~/.local/bin, or print ready-to-paste MCP client JSON config.
            """

        case "version", "--version", "-v":
            return """
            Usage: \(p) version [--json]
                   \(p) --version [--json]

            Print BlackWine app version, build number, and runtime provenance.
            """

        case "write-notices":
            return """
            Usage: \(p) write-notices <output.md> [--lang en|es] [--json]

            Write BlackWine's open-source license and attribution notices to a Markdown file.
            """

        case "extract-icon":
            return """
            Usage: \(p) extract-icon <file.exe> <output.icns> [--json]

            Extract the embedded PE icon from a Windows executable into a macOS .icns file.
            """

        default:
            return nil
        }
    }
}
