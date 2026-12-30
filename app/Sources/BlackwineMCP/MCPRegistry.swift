// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

struct MCPResourceSpec: @unchecked Sendable {
    let uri: String
    let name: String
    let description: String
    let cliArgs: @Sendable (_ config: ProxyConfig) -> [String]
}

struct MCPToolSpec: @unchecked Sendable {
    let name: String
    let description: String
    let isWrite: Bool
    let isDestructive: Bool
    let isIdempotent: Bool
    let inputSchema: [String: Any]
    let buildArgs: (_ args: [String: Any], _ config: ProxyConfig) throws -> [String]
}

enum MCPValidationError: Error, LocalizedError {
    case missingParameter(String)
    case invalidParameter(String, String)

    var errorDescription: String? {
        switch self {
        case .missingParameter(let k): return "Missing required parameter '\(k)'."
        case .invalidParameter(let k, let detail): return "Invalid parameter '\(k)': \(detail)"
        }
    }
}

enum MCPRegistry {
    static let serverInstructions = """
    BlackWine is a native ARM64 Windows compatibility layer for Apple Silicon (macOS 27+):
    - Native ARM64/ARM64EC Wine 12+ (0% Rosetta 2)
    - FEX x86/x64 CPU translator with Hardware TSO + persistent AOT cache
    - Mullion/DXMT for Direct3D 10/11/12 -> Apple Metal 4 (M4+) / Metal 3.2 (M1–M3), NOT Apple GPTK/D3DMetal and NOT MoltenVK
    - Shared Windows prefix by default (NOT isolated CrossOver bottles per app)

    Before assuming anything about the stack or paths, read `blackwine://architecture` or call `bw_explain`.
    These tools expose raw local facts, installed apps/prefixes/processes, persistent session history (logs, Mullion metrics, samples), shared agent memory, dry-run launch resolution, and explicit execution primitives — use them to reason and experiment directly.
    Check `bw_memory_context` / `bw_memory_list` and `bw_sessions_list` before making changes, and record useful findings or ruled-out hypotheses in `bw_memory_add`.
    """

    static let resources: [MCPResourceSpec] = [
        MCPResourceSpec(
            uri: "blackwine://architecture",
            name: "BlackWine Architecture & Grounding",
            description: "Authoritative overview of BlackWine's native ARM64+FEX+Mullion stack, repos, commits, local paths, env vars, and prefix model.",
            cliArgs: { _ in ["explain", "all"] }
        ),
        MCPResourceSpec(
            uri: "blackwine://runtime",
            name: "Active BlackWine Runtime",
            description: "Detected ARM64 runtime path, capabilities (FEX, DXMT, D3D12, Metal 4, MSync, Alloy, Wine Mono), and pinned component commits.",
            cliArgs: { _ in ["runtime"] }
        ),
        MCPResourceSpec(
            uri: "blackwine://system",
            name: "Host Mac System & Conditions",
            description: "Apple Silicon chip/generation, RAM, macOS version, free disk, refresh rate, thermal state, battery, and Low Power Mode.",
            cliArgs: { _ in ["system"] }
        ),
        MCPResourceSpec(
            uri: "blackwine://library",
            name: "Installed Apps & Store Games",
            description: "All locally managed BlackWine apps and auto-detected PC store games (Steam, Epic, GOG, EA, Ubisoft).",
            cliArgs: { _ in ["apps", "list"] }
        ),
        MCPResourceSpec(
            uri: "blackwine://prefixes",
            name: "BlackWine Prefixes",
            description: "Shared Windows prefix and any isolated prefixes, initialization state, Wine Mono status, and active process counts.",
            cliArgs: { _ in ["prefixes", "list"] }
        ),
        MCPResourceSpec(
            uri: "blackwine://sessions/recent",
            name: "Recent Sessions",
            description: "Most recent live and completed BlackWine launch sessions (configs, outcomes, metrics, log paths).",
            cliArgs: { cfg in
                var a = ["sessions", "list", "--limit", "15"]
                if cfg.redactLogs { a.append("--redact") }
                return a
            }
        ),
        MCPResourceSpec(
            uri: "blackwine://memory",
            name: "Shared Agent Memory",
            description: "Persistent local notes, facts, experiments, working configs, and ruled-out paths shared across agents and sessions.",
            cliArgs: { cfg in ["memory", "list"] + redactionFlags(cfg) }
        ),
    ]

    static let tools: [MCPToolSpec] = [
        // MARK: Architecture & system
        MCPToolSpec(
            name: "bw_explain",
            description: "Return BlackWine's factual architecture, repositories, pinned commits, local paths, env vars, prefix model, graphics/FEX rules, and limitations. Call before assuming Rosetta, GPTK, or CrossOver bottles.",
            isWrite: false, isDestructive: false, isIdempotent: true,
            inputSchema: schema(
                properties: [
                    "topic": prop("string", "Topic: all, overview, architecture, repos, paths, env, prefix, graphics, fex, limitations (default: all).")
                ]
            ),
            buildArgs: { args, _ in
                ["explain", optionalString(args, "topic") ?? "all"]
            }
        ),
        MCPToolSpec(
            name: "bw_runtime",
            description: "Inspect the installed BlackWine ARM64 runtime, capabilities, and pinned Wine/FEX/Mullion/Alloy commits.",
            isWrite: false, isDestructive: false, isIdempotent: true,
            inputSchema: schema(
                properties: [
                    "probe": prop("boolean", "If true, runs wine --version to verify macOS 27 cross-architecture loader entitlements.")
                ]
            ),
            buildArgs: { args, _ in
                optionalBool(args, "probe") == true ? ["runtime", "--probe"] : ["runtime"]
            }
        ),
        MCPToolSpec(
            name: "bw_system",
            description: "Inspect host Apple Silicon chip/generation, RAM, macOS version, free disk, thermal state, battery, and Low Power Mode.",
            isWrite: false, isDestructive: false, isIdempotent: true,
            inputSchema: schema(properties: [:]),
            buildArgs: { _, _ in ["system"] }
        ),

        // MARK: Ecosystem
        MCPToolSpec(
            name: "bw_apps_list",
            description: "List installed Windows apps and games in BlackWine (managed library and auto-detected store titles).",
            isWrite: false, isDestructive: false, isIdempotent: true,
            inputSchema: schema(
                properties: [
                    "managed_only": prop("boolean", "Only list locally managed entries from library.json."),
                    "stores_only": prop("boolean", "Only list auto-detected store games."),
                ]
            ),
            buildArgs: { args, _ in
                var cmd = ["apps", "list"]
                if optionalBool(args, "managed_only") == true { cmd.append("--managed-only") }
                if optionalBool(args, "stores_only") == true { cmd.append("--stores-only") }
                return cmd
            }
        ),
        MCPToolSpec(
            name: "bw_apps_get",
            description: "Get full configuration (executable, cwd, prefix, arguments, environment, graphics) for one app by UUID or name.",
            isWrite: false, isDestructive: false, isIdempotent: true,
            inputSchema: schema(
                properties: ["app": prop("string", "App UUID or name.")],
                required: ["app"]
            ),
            buildArgs: { args, _ in
                ["apps", "get", try requireString(args, "app")]
            }
        ),
        MCPToolSpec(
            name: "bw_apps_add",
            description: "Register an installed Windows executable in BlackWine's library.",
            isWrite: true, isDestructive: false, isIdempotent: false,
            inputSchema: schema(
                properties: [
                    "executable_path": prop("string", "Absolute macOS path to the .exe file."),
                    "name": prop("string", "Display name."),
                    "kind": prop("string", "game or application."),
                    "prefix": prop("string", "Prefix UUID, name, or 'shared'."),
                    "cwd": prop("string", "Optional working directory."),
                    "arguments": arrayProp("string", "Optional command-line arguments."),
                    "environment": dictProp("Optional KEY:VALUE environment overrides."),
                    "notes": prop("string", "Optional notes."),
                ],
                required: ["executable_path"]
            ),
            buildArgs: { args, _ in
                var cmd = ["apps", "add", try requireString(args, "executable_path")]
                if let v = optionalString(args, "name") { cmd += ["--name", v] }
                if let v = optionalString(args, "kind") { cmd += ["--kind", v] }
                if let v = optionalString(args, "prefix") { cmd += ["--prefix", v] }
                if let v = optionalString(args, "cwd") { cmd += ["--cwd", v] }
                if let v = optionalString(args, "notes") { cmd += ["--notes", v] }
                for a in optionalStringArray(args, "arguments") { cmd += ["--arg", a] }
                for (k, v) in optionalStringMap(args, "environment") { cmd += ["--env", "\(k)=\(v)"] }
                return cmd
            }
        ),
        MCPToolSpec(
            name: "bw_apps_update",
            description: "Update a locally managed BlackWine app's executable, working directory, arguments, environment, or graphics settings.",
            isWrite: true, isDestructive: false, isIdempotent: true,
            inputSchema: schema(
                properties: [
                    "app": prop("string", "App UUID or name."),
                    "name": prop("string", "New display name."),
                    "executable_path": prop("string", "New absolute macOS path to executable."),
                    "cwd": prop("string", "New working directory."),
                    "profile": prop("string", "Performance profile: powerSaver, balanced, maximum."),
                    "prefer_metal4": prop("boolean", "Prefer Metal 4 on M4+."),
                    "metalfx": prop("boolean", "Enable MetalFX spatial swapchain upscaling."),
                    "framegen": prop("boolean", "Store frame generation toggle on the app entry."),
                    "metal_hud": prop("boolean", "Enable Metal Performance HUD."),
                    "sync_mode": prop("string", "Sync mode: automatic, msync, off."),
                    "arguments": arrayProp("string", "Replace arguments with this list."),
                    "clear_args": prop("boolean", "Clear all arguments."),
                    "set_env": dictProp("KEY:VALUE env vars to set/merge."),
                    "unset_env": arrayProp("string", "Env var names to remove."),
                    "notes": prop("string", "Updated notes."),
                ],
                required: ["app"]
            ),
            buildArgs: { args, _ in
                var cmd = ["apps", "update", try requireString(args, "app")]
                if let v = optionalString(args, "name") { cmd += ["--name", v] }
                if let v = optionalString(args, "executable_path") { cmd += ["--exe", v] }
                if let v = optionalString(args, "cwd") { cmd += ["--cwd", v] }
                if let v = optionalString(args, "profile") { cmd += ["--profile", v] }
                if let v = optionalBool(args, "prefer_metal4") { cmd += ["--metal4", v ? "true" : "false"] }
                if let v = optionalBool(args, "metalfx") { cmd += ["--metalfx", v ? "true" : "false"] }
                if let v = optionalBool(args, "framegen") { cmd += ["--framegen", v ? "true" : "false"] }
                if let v = optionalBool(args, "metal_hud") { cmd += ["--metal-hud", v ? "true" : "false"] }
                if let v = optionalString(args, "sync_mode") { cmd += ["--sync", v] }
                if optionalBool(args, "clear_args") == true { cmd.append("--clear-args") }
                for a in optionalStringArray(args, "arguments") { cmd += ["--arg", a] }
                for (k, v) in optionalStringMap(args, "set_env") { cmd += ["--set-env", "\(k)=\(v)"] }
                for k in optionalStringArray(args, "unset_env") { cmd += ["--unset-env", k] }
                if let v = optionalString(args, "notes") { cmd += ["--notes", v] }
                return cmd
            }
        ),
        MCPToolSpec(
            name: "bw_apps_remove",
            description: "Remove a locally managed app entry from BlackWine's library (does not delete game files on disk).",
            isWrite: true, isDestructive: true, isIdempotent: true,
            inputSchema: schema(
                properties: ["app": prop("string", "App UUID or name.")],
                required: ["app"]
            ),
            buildArgs: { args, _ in ["apps", "remove", try requireString(args, "app")] }
        ),
        MCPToolSpec(
            name: "bw_stores_scan",
            description: "Scan BlackWine prefixes for installed games from Steam, Epic, GOG, EA App, and Ubisoft Connect.",
            isWrite: false, isDestructive: false, isIdempotent: true,
            inputSchema: schema(properties: [:]),
            buildArgs: { _, _ in ["stores", "scan"] }
        ),
        MCPToolSpec(
            name: "bw_prefixes_list",
            description: "List all BlackWine prefixes (shared Windows prefix and any isolated prefixes).",
            isWrite: false, isDestructive: false, isIdempotent: true,
            inputSchema: schema(properties: [:]),
            buildArgs: { _, _ in ["prefixes", "list"] }
        ),
        MCPToolSpec(
            name: "bw_prefixes_inspect",
            description: "Inspect one prefix in detail: dosdevices drive mappings & free space, key DLLs in system32, registered URL schemes, Wine Mono status, and Start Menu/Desktop shortcuts.",
            isWrite: false, isDestructive: false, isIdempotent: true,
            inputSchema: schema(
                properties: [
                    "prefix": prop("string", "Prefix UUID, name, or 'shared' (default: shared)."),
                    "include_shortcuts": prop("boolean", "Include parsed .lnk shortcuts (default: true)."),
                ]
            ),
            buildArgs: { args, _ in
                var cmd = ["prefixes", "inspect"]
                if let p = optionalString(args, "prefix") { cmd.append(p) }
                if optionalBool(args, "include_shortcuts") == false { cmd.append("--no-shortcuts") }
                return cmd
            }
        ),
        MCPToolSpec(
            name: "bw_caches_status",
            description: "Inspect FEX AOT code cache (compiled/ready/pending codemaps & size) and Mullion/DXMT shader caches.",
            isWrite: false, isDestructive: false, isIdempotent: true,
            inputSchema: schema(properties: [:]),
            buildArgs: { _, _ in ["caches", "status"] }
        ),
        MCPToolSpec(
            name: "bw_inspect_file",
            description: "Classify a Windows file (.exe/.msi) and read its PE header (x64/x86/ARM64/ARM64EC, GUI vs CUI, DLL flag, icon presence).",
            isWrite: false, isDestructive: false, isIdempotent: true,
            inputSchema: schema(
                properties: ["path": prop("string", "Absolute path to Windows binary or installer.")],
                required: ["path"]
            ),
            buildArgs: { args, _ in ["inspect", try requireString(args, "path")] }
        ),
        MCPToolSpec(
            name: "bw_ps",
            description: "List live Wine processes running inside BlackWine prefixes (PID, program name, command line, background vs interactive, resident RAM, start time).",
            isWrite: false, isDestructive: false, isIdempotent: true,
            inputSchema: schema(
                properties: ["prefix": prop("string", "Prefix UUID, name, 'shared', or 'all' (default: all).")]
            ),
            buildArgs: { args, _ in
                var cmd = ["ps"]
                if let p = optionalString(args, "prefix") { cmd += ["--prefix", p] }
                return cmd
            }
        ),

        // MARK: Sessions, logs & metrics
        MCPToolSpec(
            name: "bw_sessions_list",
            description: "List live and past BlackWine launch sessions (from GUI, shortcuts, or CLI) with exact runtime provenance, status, and metrics.",
            isWrite: false, isDestructive: false, isIdempotent: true,
            inputSchema: schema(
                properties: [
                    "app": prop("string", "Filter by app UUID or name."),
                    "running_only": prop("boolean", "Only list currently running sessions."),
                    "limit": prop("integer", "Maximum number of sessions to return (default: 25)."),
                    "redact": prop("boolean", "Enable additional redaction. Setting false cannot turn off BlackWine’s redaction preference."),
                ]
            ),
            buildArgs: { args, cfg in
                var cmd = ["sessions", "list"] + redactionFlags(cfg, args)
                if let a = optionalString(args, "app") { cmd += ["--app", a] }
                if optionalBool(args, "running_only") == true { cmd.append("--running") }
                if let n = optionalInt(args, "limit") { cmd += ["--limit", String(n)] }
                return cmd
            }
        ),
        MCPToolSpec(
            name: "bw_sessions_get",
            description: "Get the complete factual record for a session ('latest' or session_id): resolved command, effective env, runtime commits, exit status, Mullion metrics, and annotations.",
            isWrite: false, isDestructive: false, isIdempotent: true,
            inputSchema: schema(
                properties: [
                    "session_id": prop("string", "Session ID or 'latest' (default: latest)."),
                    "redact": prop("boolean", "Enable additional redaction. Setting false cannot turn off BlackWine’s redaction preference."),
                ]
            ),
            buildArgs: { args, cfg in
                ["sessions", "get"] + redactionFlags(cfg, args) + [optionalString(args, "session_id") ?? "latest"]
            }
        ),
        MCPToolSpec(
            name: "bw_sessions_diff",
            description: "Compute a purely factual diff between two sessions (runtime commits, graphics settings, effective env vars, args, exit status, and Mullion metric deltas).",
            isWrite: false, isDestructive: false, isIdempotent: true,
            inputSchema: schema(
                properties: [
                    "from_session_id": prop("string", "Baseline session ID."),
                    "to_session_id": prop("string", "Comparison session ID (or 'latest')."),
                ],
                required: ["from_session_id", "to_session_id"]
            ),
            buildArgs: { args, cfg in
                ["sessions", "diff"] + redactionFlags(cfg) + [
                    try requireString(args, "from_session_id"), try requireString(args, "to_session_id"),
                ]
            }
        ),
        MCPToolSpec(
            name: "bw_sessions_annotate",
            description: "Attach a verdict (works|crashed|visual|stutters|incomplete), freeform note, or tags to a session.",
            isWrite: true, isDestructive: false, isIdempotent: false,
            inputSchema: schema(
                properties: [
                    "session_id": prop("string", "Session ID or 'latest'."),
                    "verdict": prop("string", "Optional verdict: works, crashed, visual, stutters, incomplete."),
                    "note": prop("string", "Note text."),
                    "tags": arrayProp("string", "Optional tags."),
                    "author": prop("string", "Author/agent identifier."),
                ],
                required: ["session_id"]
            ),
            buildArgs: { args, cfg in
                var cmd = ["sessions", "annotate"] + redactionFlags(cfg) + [try requireString(args, "session_id")]
                if let v = optionalString(args, "verdict") { cmd += ["--verdict", v] }
                if let v = optionalString(args, "note") { cmd += ["--note", v] }
                for t in optionalStringArray(args, "tags") { cmd += ["--tag", t] }
                if let v = optionalString(args, "author") { cmd += ["--author", v] }
                return cmd
            }
        ),
        MCPToolSpec(
            name: "bw_logs_read",
            description: "Read or grep raw log lines from a live or completed session.",
            isWrite: false, isDestructive: false, isIdempotent: true,
            inputSchema: schema(
                properties: [
                    "session_id": prop("string", "Session ID or 'latest' (default: latest)."),
                    "tail": prop("integer", "Number of trailing lines to return (default: 200)."),
                    "grep": prop("string", "Case-insensitive substring filter."),
                    "redact": prop("boolean", "Enable additional redaction. Setting false cannot turn off BlackWine’s redaction preference."),
                ]
            ),
            buildArgs: { args, cfg in
                var cmd = ["logs"] + redactionFlags(cfg, args) + [optionalString(args, "session_id") ?? "latest"]
                if let n = optionalInt(args, "tail") { cmd += ["--tail", String(n)] }
                if let g = optionalString(args, "grep") { cmd += ["--grep", g] }
                return cmd
            }
        ),
        MCPToolSpec(
            name: "bw_metrics_read",
            description: "Read Mullion frame metrics and optional periodic RAM/thermal/process samples for a session.",
            isWrite: false, isDestructive: false, isIdempotent: true,
            inputSchema: schema(
                properties: [
                    "session_id": prop("string", "Session ID or 'latest' (default: latest)."),
                    "include_samples": prop("boolean", "Include periodic time-series samples (RAM, thermal, processes)."),
                ]
            ),
            buildArgs: { args, _ in
                var cmd = ["metrics", optionalString(args, "session_id") ?? "latest"]
                if optionalBool(args, "include_samples") == true { cmd.append("--samples") }
                return cmd
            }
        ),

        // MARK: Shared Memory
        MCPToolSpec(
            name: "bw_memory_list",
            description: "List persistent shared memory entries (facts, experiments, working configs, ruled-out paths, player preferences).",
            isWrite: false, isDestructive: false, isIdempotent: true,
            inputSchema: schema(
                properties: [
                    "scope": prop("string", "Optional scope filter (e.g. global, app:<uuid>, game:<slug>)."),
                    "kind": prop("string", "Optional kind filter (fact, experiment, working_config, ruled_out, preference, workaround, note)."),
                    "tag": prop("string", "Optional tag filter."),
                ]
            ),
            buildArgs: { args, cfg in
                var cmd = ["memory", "list"] + redactionFlags(cfg)
                if let v = optionalString(args, "scope") { cmd += ["--scope", v] }
                if let v = optionalString(args, "kind") { cmd += ["--kind", v] }
                if let v = optionalString(args, "tag") { cmd += ["--tag", v] }
                return cmd
            }
        ),
        MCPToolSpec(
            name: "bw_memory_search",
            description: "Full-text search across persistent shared agent memory entries.",
            isWrite: false, isDestructive: false, isIdempotent: true,
            inputSchema: schema(
                properties: [
                    "query": prop("string", "Space-separated search terms."),
                    "scope": prop("string", "Optional scope filter."),
                ],
                required: ["query"]
            ),
            buildArgs: { args, cfg in
                var cmd = ["memory", "search"] + redactionFlags(cfg) + [try requireString(args, "query")]
                if let v = optionalString(args, "scope") { cmd += ["--scope", v] }
                return cmd
            }
        ),
        MCPToolSpec(
            name: "bw_memory_context",
            description: "Fetch an app's complete factual context in one call: app config, app/game memories, global memories, and recent sessions.",
            isWrite: false, isDestructive: false, isIdempotent: true,
            inputSchema: schema(
                properties: [
                    "app": prop("string", "App UUID or name."),
                    "sessions": prop("integer", "Number of recent sessions to include (default: 10)."),
                ],
                required: ["app"]
            ),
            buildArgs: { args, cfg in
                var cmd = ["memory", "context"] + redactionFlags(cfg) + ["--app", try requireString(args, "app")]
                if let n = optionalInt(args, "sessions") { cmd += ["--sessions", String(n)] }
                return cmd
            }
        ),
        MCPToolSpec(
            name: "bw_memory_add",
            description: "Save a new persistent memory entry shared across agents and future sessions.",
            isWrite: true, isDestructive: false, isIdempotent: false,
            inputSchema: schema(
                properties: [
                    "scope": prop("string", "Scope: global, app:<uuid>, game:<slug>, prefix:<uuid>, or store:<store>."),
                    "kind": prop("string", "Kind: fact, experiment, working_config, ruled_out, preference, workaround, note."),
                    "title": prop("string", "Short descriptive title."),
                    "body": prop("string", "Detailed observation, exact flags/paths, or outcome."),
                    "tags": arrayProp("string", "Optional tags."),
                    "session_ids": arrayProp("string", "Optional related session IDs."),
                    "author": prop("string", "Agent/client name."),
                ],
                required: ["scope", "kind", "title", "body"]
            ),
            buildArgs: { args, cfg in
                var cmd = ["memory", "add"] + redactionFlags(cfg) + [
                    "--scope", try requireString(args, "scope"),
                    "--kind", try requireString(args, "kind"),
                    "--title", try requireString(args, "title"),
                    "--body", try requireString(args, "body"),
                ]
                for t in optionalStringArray(args, "tags") { cmd += ["--tag", t] }
                for s in optionalStringArray(args, "session_ids") { cmd += ["--session", s] }
                if let a = optionalString(args, "author") { cmd += ["--author", a] }
                return cmd
            }
        ),
        MCPToolSpec(
            name: "bw_memory_update",
            description: "Update an existing persistent memory entry by ID.",
            isWrite: true, isDestructive: false, isIdempotent: true,
            inputSchema: schema(
                properties: [
                    "id": prop("string", "Memory entry ID."),
                    "scope": prop("string", "Updated scope."),
                    "kind": prop("string", "Updated kind."),
                    "title": prop("string", "Updated title."),
                    "body": prop("string", "Updated body."),
                    "tags": arrayProp("string", "Replace tags."),
                    "add_session_ids": arrayProp("string", "Append related session IDs."),
                ],
                required: ["id"]
            ),
            buildArgs: { args, cfg in
                var cmd = ["memory", "update"] + redactionFlags(cfg) + [try requireString(args, "id")]
                if let v = optionalString(args, "scope") { cmd += ["--scope", v] }
                if let v = optionalString(args, "kind") { cmd += ["--kind", v] }
                if let v = optionalString(args, "title") { cmd += ["--title", v] }
                if let v = optionalString(args, "body") { cmd += ["--body", v] }
                for t in optionalStringArray(args, "tags") { cmd += ["--tag", t] }
                for s in optionalStringArray(args, "add_session_ids") { cmd += ["--add-session", s] }
                return cmd
            }
        ),
        MCPToolSpec(
            name: "bw_memory_delete",
            description: "Delete a persistent memory entry by ID.",
            isWrite: true, isDestructive: true, isIdempotent: true,
            inputSchema: schema(
                properties: ["id": prop("string", "Memory entry ID.")],
                required: ["id"]
            ),
            buildArgs: { args, _ in ["memory", "delete", try requireString(args, "id")] }
        ),

        // MARK: Execution & dry-run
        MCPToolSpec(
            name: "bw_launch_dry_run",
            description: "Resolve the exact effective command, arguments, Wine/FEX/Mullion environment variables, and prefix for an app without mutating disk or launching anything.",
            isWrite: false, isDestructive: false, isIdempotent: true,
            inputSchema: schema(
                properties: [
                    "app": prop("string", "App UUID or name."),
                    "env": dictProp("Optional one-shot KEY:VALUE overrides to preview."),
                    "arguments": arrayProp("string", "Optional extra arguments to preview."),
                    "log_level": prop("string", "errors, standard, or verbose."),
                ],
                required: ["app"]
            ),
            buildArgs: { args, _ in
                var cmd = ["launch", try requireString(args, "app"), "--dry-run"]
                for (k, v) in optionalStringMap(args, "env") { cmd += ["--env", "\(k)=\(v)"] }
                for a in optionalStringArray(args, "arguments") { cmd += ["--arg", a] }
                if let l = optionalString(args, "log_level") { cmd += ["--log-level", l] }
                return cmd
            }
        ),
        MCPToolSpec(
            name: "bw_launch",
            description: "Launch a BlackWine library app detached and return data.sessionID, PID, and log/metrics paths. Steam shortcuts delegate to Steam and do not provide a detached session.",
            isWrite: true, isDestructive: false, isIdempotent: false,
            inputSchema: schema(
                properties: [
                    "app": prop("string", "App UUID or name."),
                    "env": dictProp("Optional one-shot KEY:VALUE env overrides."),
                    "arguments": arrayProp("string", "Optional extra arguments."),
                    "log_level": prop("string", "errors, standard, or verbose."),
                ],
                required: ["app"]
            ),
            buildArgs: { args, _ in
                var cmd = ["launch", try requireString(args, "app"), "--detach"]
                for (k, v) in optionalStringMap(args, "env") { cmd += ["--env", "\(k)=\(v)"] }
                for a in optionalStringArray(args, "arguments") { cmd += ["--arg", a] }
                if let l = optionalString(args, "log_level") { cmd += ["--log-level", l] }
                return cmd
            }
        ),
        MCPToolSpec(
            name: "bw_run",
            description: "Run an arbitrary Windows .exe or .msi (such as an installer or dependency) inside a BlackWine prefix.",
            isWrite: true, isDestructive: false, isIdempotent: false,
            inputSchema: schema(
                properties: [
                    "executable_path": prop("string", "Absolute macOS path to the .exe or .msi."),
                    "prefix": prop("string", "Prefix UUID, name, or 'shared'."),
                    "cwd": prop("string", "Optional working directory."),
                    "env": dictProp("Optional KEY:VALUE env overrides."),
                    "arguments": arrayProp("string", "Arguments passed to the Windows executable/installer."),
                    "detach": prop("boolean", "Run detached and return data.sessionID (default: true)."),
                ],
                required: ["executable_path"]
            ),
            buildArgs: { args, _ in
                var cmd = ["run", try requireString(args, "executable_path")]
                if let p = optionalString(args, "prefix") { cmd += ["--prefix", p] }
                if let c = optionalString(args, "cwd") { cmd += ["--cwd", c] }
                for (k, v) in optionalStringMap(args, "env") { cmd += ["--env", "\(k)=\(v)"] }
                if optionalBool(args, "detach") ?? true { cmd.append("--detach") }
                let extra = optionalStringArray(args, "arguments")
                if !extra.isEmpty {
                    cmd.append("--")
                    cmd.append(contentsOf: extra)
                }
                return cmd
            }
        ),
        MCPToolSpec(
            name: "bw_wine_tool",
            description: "Run a Wine utility (such as reg, msiexec, wineboot, cmd, winecfg) inside a BlackWine prefix using BlackWine's native ARM64 runtime.",
            isWrite: true, isDestructive: false, isIdempotent: false,
            inputSchema: schema(
                properties: [
                    "tool": prop("string", "Wine tool name (e.g. reg, msiexec, wineboot, cmd)."),
                    "arguments": arrayProp("string", "Arguments for the Wine tool."),
                    "prefix": prop("string", "Prefix UUID, name, or 'shared'."),
                    "env": dictProp("Optional KEY:VALUE env overrides."),
                    "detach": prop("boolean", "Run detached (default: false for quick tools like reg)."),
                ],
                required: ["tool"]
            ),
            buildArgs: { args, _ in
                var cmd = ["wine"]
                if let p = optionalString(args, "prefix") { cmd += ["--prefix", p] }
                for (k, v) in optionalStringMap(args, "env") { cmd += ["--env", "\(k)=\(v)"] }
                if optionalBool(args, "detach") == true { cmd.append("--detach") }
                cmd.append("--")
                cmd.append(try requireString(args, "tool"))
                cmd.append(contentsOf: optionalStringArray(args, "arguments"))
                return cmd
            }
        ),
        MCPToolSpec(
            name: "bw_stop",
            description: "Stop a running session, app, or prefix.",
            isWrite: true, isDestructive: true, isIdempotent: true,
            inputSchema: schema(
                properties: [
                    "session_id": prop("string", "Session ID to stop."),
                    "app": prop("string", "Or stop running sessions for this app UUID/name."),
                    "prefix": prop("string", "Or stop all processes in this prefix UUID/name/shared."),
                    "force": prop("boolean", "Send SIGKILL / wineserver -k9."),
                ]
            ),
            buildArgs: { args, _ in
                guard ["session_id", "app", "prefix"].filter({ args[$0] != nil }).count == 1 else {
                    throw MCPValidationError.invalidParameter("target", "Specify exactly one of session_id, app or prefix.")
                }
                var cmd = ["stop"]
                if let s = optionalString(args, "session_id") {
                    cmd.append(s)
                } else if let a = optionalString(args, "app") {
                    cmd += ["--app", a]
                } else if let p = optionalString(args, "prefix") {
                    cmd += ["--prefix", p]
                } else {
                    throw MCPValidationError.missingParameter("session_id | app | prefix")
                }
                if optionalBool(args, "force") == true { cmd.append("--force") }
                return cmd
            }
        ),
        MCPToolSpec(
            name: "bw_aot_compile",
            description: "Trigger FEX offline AOT compilation for pending codemaps.",
            isWrite: true, isDestructive: false, isIdempotent: true,
            inputSchema: schema(properties: [:]),
            buildArgs: { _, _ in ["aot", "compile"] }
        ),
    ]

    // MARK: - Strict Schema Validation

    static func validateArguments(_ args: [String: Any], against schema: [String: Any], toolName: String) throws {
        let props = (schema["properties"] as? [String: [String: Any]]) ?? [:]
        let allowed = Set(props.keys)
        let extra = Set(args.keys).subtracting(allowed)
        if !extra.isEmpty {
            throw MCPValidationError.invalidParameter(
                extra.sorted().joined(separator: ", "),
                "Unknown parameter(s) for \(toolName)."
            )
        }
        if let required = schema["required"] as? [String] {
            for key in required where args[key] == nil || args[key] is NSNull {
                throw MCPValidationError.missingParameter(key)
            }
        }
        for (key, value) in args {
            guard let spec = props[key], let expectedType = spec["type"] as? String else { continue }
            switch expectedType {
            case "string":
                guard value is String else {
                    throw MCPValidationError.invalidParameter(key, "Expected string.")
                }
            case "boolean":
                guard isJSONBoolean(value) else {
                    throw MCPValidationError.invalidParameter(key, "Expected boolean.")
                }
            case "integer":
                guard isJSONInteger(value) else {
                    throw MCPValidationError.invalidParameter(key, "Expected integer.")
                }
            case "array":
                guard let arr = value as? [Any], arr.allSatisfy({ $0 is String }) else {
                    throw MCPValidationError.invalidParameter(key, "Expected array of strings.")
                }
            case "object":
                guard let dict = value as? [String: Any], dict.values.allSatisfy({ $0 is String }) else {
                    throw MCPValidationError.invalidParameter(key, "Expected object mapping strings to strings.")
                }
            default:
                break
            }
        }
    }

    private static func isJSONBoolean(_ value: Any) -> Bool {
        guard let num = value as? NSNumber else { return false }
        return CFGetTypeID(num) == CFBooleanGetTypeID()
    }

    private static func isJSONInteger(_ value: Any) -> Bool {
        guard let num = value as? NSNumber, !isJSONBoolean(value) else { return false }
        let dbl = num.doubleValue
        return dbl.isFinite && dbl.rounded() == dbl
    }

    // MARK: - Schema & parameter helpers

    // Place the policy before user-supplied arguments. A tool can request more privacy, never less.
    private static func redactionFlags(_ config: ProxyConfig, _ args: [String: Any] = [:]) -> [String] {
        config.redactLogs || optionalBool(args, "redact") == true ? ["--redact"] : []
    }

    private static func schema(properties: [String: Any], required: [String] = []) -> [String: Any] {
        var obj: [String: Any] = [
            "type": "object",
            "properties": properties,
            "additionalProperties": false,
        ]
        if !required.isEmpty {
            obj["required"] = required
        }
        return obj
    }

    private static func prop(_ type: String, _ description: String) -> [String: Any] {
        ["type": type, "description": description]
    }

    private static func arrayProp(_ itemType: String, _ description: String) -> [String: Any] {
        ["type": "array", "items": ["type": itemType], "description": description]
    }

    private static func dictProp(_ description: String) -> [String: Any] {
        ["type": "object", "additionalProperties": ["type": "string"], "description": description]
    }

    private static func requireString(_ args: [String: Any], _ key: String) throws -> String {
        guard let v = args[key] as? String, !v.isEmpty else {
            throw MCPValidationError.missingParameter(key)
        }
        return v
    }

    private static func optionalString(_ args: [String: Any], _ key: String) -> String? {
        guard let v = args[key] as? String, !v.isEmpty else { return nil }
        return v
    }

    private static func optionalBool(_ args: [String: Any], _ key: String) -> Bool? {
        args[key] as? Bool
    }

    private static func optionalInt(_ args: [String: Any], _ key: String) -> Int? {
        if let n = args[key] as? Int { return n }
        if let n = args[key] as? NSNumber { return n.intValue }
        return nil
    }

    private static func optionalStringArray(_ args: [String: Any], _ key: String) -> [String] {
        (args[key] as? [Any])?.compactMap { $0 as? String } ?? []
    }

    private static func optionalStringMap(_ args: [String: Any], _ key: String) -> [String: String] {
        guard let raw = args[key] as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in raw {
            if let s = v as? String { out[k] = s }
        }
        return out
    }
}
