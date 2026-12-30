---
name: blackwine
description: Work with BlackWine, a native ARM64 Windows compatibility layer for Apple Silicon (macOS 27+) built on Wine 12+ ARM64/ARM64EC, FEX (HW TSO + AOT cache), and Mullion/DXMT (D3D10/11/12 -> Metal 4/3.2). Use when installing, configuring, launching, inspecting, or troubleshooting Windows games and apps on macOS with BlackWine.
---

# BlackWine Agent Guide

## Break Common Assumptions First

Do **not** treat BlackWine like CrossOver, Whisky, Wineskin, or Apple Game Porting Toolkit (GPTK):

- **0% Rosetta 2.** Wine itself runs natively as ARM64/ARM64EC on Apple Silicon (`wine.app` with macOS 27 cross-architecture entitlements and `WINE_4K_PAGES=1`, launched via `start /wait /unix`).
- **CPU translation is FEX, not Rosetta.** `libarm64ecfex.dll` (x64) and `libwow64fex.dll` (x86) run with Hardware TSO (`FEX_TSOENABLED=1`) and a persistent AOT cache (`FEXOfflineCompiler64.exe`).
- **Graphics is Mullion/DXMT, not D3DMetal/GPTK and not MoltenVK.** Direct3D 10/11/12 translates directly to Apple Metal 4 (M4+) and Metal 3.2 (M1–M3 with automatic pre-M4 tuning flags). FSR 3.1 stand-in DLLs route to MetalFX Temporal; Alloy Frame Generation is opt-in (`BLACKWINE_ENABLE_FRAMEGEN=1`).
- **Shared Windows prefix by default (`sharedWindows == true`).** Dependencies (VC++ runtimes, bundled Wine Mono ARM64, Steam, store launchers) live in one shared prefix unless an app explicitly has an isolated prefix. External drives under `/Volumes/` are auto-mapped to `dosdevices/d:`–`y:`.

Always ground yourself in the live machine state before acting:

```sh
blackwine explain overview --json
blackwine runtime --json
blackwine system --json
```

(Both `blackwine` and `blackwinectl` invoke the exact same CLI; run `blackwine <command> --help` for flags and examples. When connected via Desktop MCP instead of a shell, read `blackwine://architecture`, `blackwine://runtime`, `blackwine://system`, or call `bw_explain`, `bw_runtime`, `bw_system`.)

Use `blackwine explain repos --json` for revisions, or `explain all --json` for the full reference.
In Assistants, choose Claude Desktop, Codex, Cursor, Terminal or Other. MCP clients use the bundled server directly. BlackWine shows the time of the last successful tool or resource request since the app opened. The default MCP mode allows inspection only. Terminal commands use the caller’s permissions.

## Composable Primitives (`blackwine` / `blackwinectl`)

Every command supports `--json` returning `{ "schema_version": 1, "ok": true, "data": ... }`. `BlackWine.app` reloads library and settings changes live — you do not need to close the GUI.

### 1. Inspect the installed ecosystem
- `blackwinectl apps list --json` / `apps get <id|name> --json` — managed apps + auto-discovered store games (Steam, Epic, GOG, EA, Ubisoft).
- `blackwinectl prefixes list --json` / `prefixes inspect [shared|<id>] --json` — `dosdevices` drives & free space, key `system32` DLLs, Wine Mono, URL schemes, Start Menu/Desktop `.lnk` shortcuts.
- `blackwinectl stores scan --json` — scan store manifests across prefixes.
- `blackwinectl caches status --json` — FEX AOT codemaps/caches and Mullion caches.
- `blackwinectl inspect <file.exe|msi> --json` — PE architecture (x64/x86/ARM64/ARM64EC), GUI vs CUI, installer heuristics.
- `blackwinectl ps [--prefix shared|all] --json` — live Wine processes (PID, program name, cmdline, background vs interactive, resident RAM, start time).

### 2. Read persistent session history & shared memory before experimenting
- `blackwinectl memory context --app <id|name> --json` — returns app config + app/game memories + global memories + recent sessions in one call.
- `blackwinectl memory list|search|add|update|delete` — persistent knowledge shared across Claude Code, Claude Desktop, Codex, Gemini CLI, etc.
- `blackwinectl sessions list|get|diff|annotate` — tracked GUI, shortcut, and CLI launches are stored under `Sessions/<id>/` with exact runtime commits, resolved env, logs, Mullion metrics (`metrics.json`), and periodic RAM/thermal/process samples (`samples.jsonl`).
- `blackwinectl logs <session-id|latest> --tail 200 [--grep PAT] --json`
- `blackwinectl metrics <session-id|latest> --samples --json`
- `blackwinectl sessions diff <id-a> <id-b> --json` — pure factual diff of commits, env, args, graphics, outcome, and metric deltas.

### 3. Preview, configure, install, and run cleanly
- **Preview without side effects:** `blackwinectl launch <app> --dry-run [--env K=V] [--arg ...] --json` shows the exact Wine command and every injected FEX/Mullion/pre-M4 env var without modifying disk.
- **Launch & observe:** `blackwinectl launch <app> --detach --json` returns `data.sessionID`, `pid`, `logPath`, and `metricsPath` immediately so you can watch `ps`, `logs`, and `metrics`.
  - Pass `data.sessionID` as `session_id` to MCP tools. Prefer this ID over `latest` when multiple sessions might be active.
  - Steam shortcuts delegate to Steam. Their preview identifies the route only. They can block until exit and do not provide detached session tracking or per-launch overrides.
- **Installers & Wine utilities:**
  - `blackwinectl run <installer.exe|msi> [--prefix shared] [--cwd ...] [--env K=V] [--detach] -- [args...]`
  - `blackwinectl wine [--prefix shared] -- reg query ...` (or `msiexec`, `wineboot`, `cmd`) — always uses BlackWine's native ARM64 runtime and managed prefix.
- **Register/update library entries:** `blackwinectl apps add <exe> ...`, `blackwinectl apps update <id|name> ...`, `blackwinectl apps remove <id|name>`.
- **Stop cleanly:** `blackwinectl stop <session-id> | --app <id|name> | --prefix shared [--force]`.

## Working Conventions

1. **Check prior knowledge first:** read `memory` and `sessions` for the game before changing settings or re-testing ruled-out ideas.
2. **Verify what actually ran:** check `sessions get <id>` (runtime commits, effective env, `peArch`) and `ps` before drawing conclusions.
3. **Leave breadcrumbs for the next agent:** after an experiment, annotate the session (`sessions annotate`) and record facts, working configs, or ruled-out paths in `memory add` (linking the returned session ID).
4. **Respect user intent:** if the user only asks to open a game or inspect what happened, do not silently mutate app configs or run unrequested trials.
