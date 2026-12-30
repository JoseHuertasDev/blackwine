// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Self-describing architecture, provenance, path, and environment reference for BlackWine.
/// Designed to ground AI agents and human operators in factual system reality so they never
/// assume Rosetta 2, CrossOver bottles, Apple GPTK/D3DMetal, or MoltenVK.
public enum BlackwineArchitecture {
    public enum Topic: String, Codable, CaseIterable, Sendable {
        case all
        case overview
        case architecture
        case repos
        case paths
        case env
        case prefix
        case graphics
        case fex
        case limitations
    }

    public struct ContrastItem: Codable, Equatable, Sendable {
        public var topic: String
        public var commonAssumption: String
        public var blackwineReality: String
    }

    public struct StackLayer: Codable, Equatable, Sendable {
        public var name: String
        public var role: String
        public var component: String
        public var license: String
        public var details: String
    }

    public struct RepoInfo: Codable, Equatable, Sendable {
        public var name: String
        public var role: String
        public var forkURL: String
        public var upstreamURL: String?
        public var license: String
        public var pinnedTag: String?
        public var pinnedCommit: String?
    }

    public struct PathMap: Codable, Equatable, Sendable {
        public var supportDirectory: String
        public var libraryFile: String
        public var prefixesFile: String
        public var settingsFile: String
        public var prefixesDirectory: String
        public var logsDirectory: String
        public var sessionsDirectory: String
        public var memoryDirectory: String
        public var cachesDirectory: String
        public var fexCacheDirectory: String
        public var shortcutsDirectory: String
        public var activeRuntimeRoot: String?
        public var activeRuntimeSource: String?
    }

    public struct EnvVarSpec: Codable, Equatable, Sendable {
        public var name: String
        public var layer: String
        public var defaultBehavior: String
        public var notes: String
        public var userSettable: Bool
    }

    public struct RuntimeProvenance: Codable, Equatable, Sendable {
        public var appVersion: String
        public var buildNumber: String
        public var wineCommit: String
        public var fexCommit: String
        public var mullionCommit: String
        public var alloyCommit: String
        public var wineTag: String?
        public var fexTag: String?
        public var mullionTag: String?
        public var alloyTag: String?
        public var sourcesOfferPath: String?
    }

    public struct Document: Codable, Equatable, Sendable {
        public var topic: String
        public var summary: String
        public var notWhatYouMightAssume: [ContrastItem]
        public var stack: [StackLayer]
        public var repositories: [RepoInfo]
        public var provenance: RuntimeProvenance
        public var paths: PathMap
        public var environmentVariables: [EnvVarSpec]
        public var prefixModel: PrefixModelInfo
        public var graphicsModel: GraphicsModelInfo
        public var fexModel: FEXModelInfo
        public var limitations: [String]
    }

    public struct PrefixModelInfo: Codable, Equatable, Sendable {
        public var defaultMode: String
        public var explanation: String
        public var syncedCoreDLLs: [String]
        public var externalVolumesBehavior: String
        public var dotNetSupport: String
        public var geckoPolicy: String
    }

    public struct GraphicsModelInfo: Codable, Equatable, Sendable {
        public var hostSiliconGeneration: String
        public var usesPreM4Tuning: Bool
        public var d3d10And11And12Engine: String
        public var metalSelectionRule: String
        public var preM4AutomaticFlags: [String]
        public var upscalingAndFrameGen: String
        public var metricsOutput: String
    }

    public struct FEXModelInfo: Codable, Equatable, Sendable {
        public var x64Translator: String
        public var x86Translator: String
        public var memoryModel: String
        public var pageSizeHandling: String
        public var aotCacheBehavior: String
        public var smcAndDebuggingEnv: [String]
    }

    public static let coreSyncedDLLs: [String] = [
        "libarm64ecfex.dll",
        "libwow64fex.dll",
        "d3d12core.dll",
        "d3d12.dll",
        "d3d11.dll",
        "d3d10core.dll",
        "dxgi.dll",
        "amd_fidelityfx_dx12.dll",
        "amd_fidelityfx_upscaler_dx12.dll",
        "nvapi64.dll",
    ]

    public static let preM4AutomaticEnvKeys: [String] = [
        "DXMT_ENABLE_METAL4=0",
        "MULLION_D3D12_METAL4=0",
        "MULLION_D3D12_RAYTRACING=0",
        "MULLION_D3D12_SINGLE_INSTANCE=prepass",
        "MULLION_M3_MARKER_JOIN=1",
        "MULLION_D3D12_PREDECODE_BUFFER_SRVS=1",
        "MULLION_D3D12_PARALLEL_COMMANDS=512",
        "MULLION_D3D12_ENCODE_THREADS=4",
        "MULLION_D3D12_SPARSE_MASK=1",
        "MULLION_D3D12_MASK_WEIGHTS=1",
        "MULLION_D3D12_SIMD_SPHERE_BOUNDS=1",
        "MULLION_M3_TAIL_STAMPS=1",
        "MULLION_PIPELINE_REPLAY_THREADS=1",
        "MULLION_M3_DEPTH_BATCH=1",
        "MULLION_M3_ARCHIVE_IDLE=1",
        "MULLION_D3D12_UNIFORM_CASES=1",
        "MULLION_D3D12_REUSE_TEXEL_ROWS=1",
        "MULLION_D3D12_INTERVAL_BOUNDS=1",
        "MULLION_FRAME_PACING=1 (when framegen disabled)",
    ]

    /// Extracts pinned tags and commits from a runtime's `SOURCES.md`, `Info.plist`, or environment.
    public static func resolveProvenance(
        runtime: WineRuntime?,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> RuntimeProvenance {
        let buildInfo = SessionTelemetryPayload.BuildInfo.current(
            infoDictionary: infoDictionary,
            environment: environment
        )
        var wineCommit = buildInfo.wineCommit
        var fexCommit = buildInfo.fexCommit
        var mullionCommit = buildInfo.mullionCommit
        var alloyCommit = environment["BLACKWINE_ALLOY_COMMIT"] ?? "unknown"
        var wineTag: String?
        var fexTag: String?
        var mullionTag: String?
        var alloyTag: String?
        var sourcesPath: String?

        if let root = runtime?.root {
            let sourcesURL = root.appendingPathComponent("SOURCES.md")
            if let text = try? String(contentsOf: sourcesURL, encoding: .utf8) {
                sourcesPath = sourcesURL.path
                let parsed = parseSourcesMarkdown(text)
                if let v = parsed["wine"] {
                    if let t = v.tag { wineTag = t }
                    if let c = v.commit, !c.isEmpty { wineCommit = c }
                }
                if let v = parsed["fex"] {
                    if let t = v.tag { fexTag = t }
                    if let c = v.commit, !c.isEmpty { fexCommit = c }
                }
                if let v = parsed["mullion"] {
                    if let t = v.tag { mullionTag = t }
                    if let c = v.commit, !c.isEmpty { mullionCommit = c }
                }
                if let v = parsed["alloy"] {
                    if let t = v.tag { alloyTag = t }
                    if let c = v.commit, !c.isEmpty { alloyCommit = c }
                }
            }
        }

        return RuntimeProvenance(
            appVersion: buildInfo.appVersion,
            buildNumber: buildInfo.buildNumber,
            wineCommit: wineCommit,
            fexCommit: fexCommit,
            mullionCommit: mullionCommit,
            alloyCommit: alloyCommit,
            wineTag: wineTag,
            fexTag: fexTag,
            mullionTag: mullionTag,
            alloyTag: alloyTag,
            sourcesOfferPath: sourcesPath
        )
    }

    static func parseSourcesMarkdown(_ text: String) -> [String: (tag: String?, commit: String?)] {
        var result: [String: (tag: String?, commit: String?)] = [:]
        var currentKey: String?
        let pattern = #"tag `([^`]+)`, commit `([^`]+)`"#
        let regex = try? NSRegularExpression(pattern: pattern)

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            let lower = line.lowercased()
            if lower.hasPrefix("- **wine") && !lower.contains("mono") {
                currentKey = "wine"
            } else if lower.hasPrefix("- **fex") {
                currentKey = "fex"
            } else if lower.hasPrefix("- **mullion") {
                currentKey = "mullion"
            } else if lower.hasPrefix("- **alloy") {
                currentKey = "alloy"
            } else if lower.hasPrefix("- **") {
                currentKey = nil
            } else if let key = currentKey, let regex {
                let ns = line as NSString
                if let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                    let tag = ns.substring(with: match.range(at: 1))
                    let commit = ns.substring(with: match.range(at: 2))
                    result[key] = (tag: tag, commit: commit)
                }
            }
        }
        return result
    }

    public static func build(
        topic: Topic = .all,
        supportDirectory: URL = AppSettings.supportDirectory,
        cachesDirectory: URL = AppSettings.cachesDirectory,
        shortcutsDirectory: URL = AppSettings.shortcutsDirectory,
        runtime: WineRuntime? = nil,
        hostSilicon: AppleSiliconGeneration = .current
    ) -> Document {
        let provenance = resolveProvenance(runtime: runtime)

        let contrasts: [ContrastItem] = [
            ContrastItem(
                topic: "CPU translation",
                commonAssumption: "Rosetta 2 running x86_64 Wine.",
                blackwineReality: "0% Rosetta 2. Native ARM64 / ARM64EC Wine 12+ runs on macOS ARM64; FEX (libarm64ecfex.dll / libwow64fex.dll) translates x86/x64 Windows code with Hardware TSO and persistent AOT caching."
            ),
            ContrastItem(
                topic: "DirectX translation",
                commonAssumption: "Apple Game Porting Toolkit (GPTK / D3DMetal) or MoltenVK + DXVK/vkd3d-proton.",
                blackwineReality: "Open-source Mullion / DXMT translates Direct3D 10/11/12 directly to Apple Metal 4 (M4+) and Metal 3.2 (M1–M3). Zero proprietary D3DMetal binaries."
            ),
            ContrastItem(
                topic: "Containers / bottles",
                commonAssumption: "One isolated CrossOver-style bottle per app.",
                blackwineReality: "Shared Windows system prefix (sharedWindows == true) by default so VC++ runtimes, .NET/Wine Mono, Steam, and launchers are shared across apps. Legacy or explicit isolated prefixes can still exist in prefixes.json."
            ),
            ContrastItem(
                topic: "Process launch mechanics",
                commonAssumption: "Invoking `wine game.exe` directly or using Homebrew Wine.",
                blackwineReality: "BlackWine launches via its entitled ARM64 wine.app loader with `WINE_4K_PAGES=1` and `start /wait /unix <exe>` so ntdll spawns the target with 4 KiB pages (required for PE binaries with 4 KiB shared/writable sections)."
            ),
            ContrastItem(
                topic: "Upscaling & Frame Gen",
                commonAssumption: "DLSS via GPTK or no upscaling support.",
                blackwineReality: "Built-in FSR 3.1 stand-in DLLs route to Apple MetalFX Temporal (`amd_fidelityfx_dx12=b`). Optional Alloy Frame Generation (`libAlloyFrameGen.dylib`) is opt-in via `BLACKWINE_ENABLE_FRAMEGEN=1` or `ALLOY_FRAMEGEN=1`."
            ),
        ]

        let stack: [StackLayer] = [
            StackLayer(
                name: "x86/x64 CPU Translator",
                role: "Translates x86_64 (ARM64EC) and x86 (WoW64) Windows binaries on Apple Silicon",
                component: "FEX (libarm64ecfex.dll / libwow64fex.dll + FEXOfflineCompiler64.exe)",
                license: "MIT",
                details: "Hardware TSO (`FEX_TSOENABLED=1`) + persistent AOT cache (`FEX_ENABLECODECACHINGWIP=1`, pre-seeded from PE64 `.pdata`)."
            ),
            StackLayer(
                name: "Win32 / NT Compatibility Layer",
                role: "Native ARM64/ARM64EC Wine 12+ with macOS 27 cross-architecture loader & MSync",
                component: "MetalSharp-Wine (BlackWine fork)",
                license: "LGPL-2.1-or-later",
                details: "Entitled `wine.app` (`com.apple.developer.cross-architecture-support`), 4 KiB page spawning, Retina DPI & ClearType, Apple Game Mode, GnuTLS, bundled Wine Mono ARM64 (no Wine Gecko)."
            ),
            StackLayer(
                name: "Direct3D 10/11/12 Graphics",
                role: "Translates D3D10/11/12 directly to Apple Metal 4 / Metal 3.2",
                component: "Mullion / DXMT (BlackWine fork)",
                license: "LGPL-2.1-or-later / MIT / zlib",
                details: "Direct Metal backend, FSR 3.1 → MetalFX Temporal stand-in, D3D12 pipeline recipe cache, HUD-free metrics via `BLACKWINE_METRICS_OUT`."
            ),
            StackLayer(
                name: "Frame Generation (opt-in)",
                role: "Metal frame interpolation helper",
                component: "Alloy (`libAlloyFrameGen.dylib`)",
                license: "GPL-3.0",
                details: "Injected via `DYLD_INSERT_LIBRARIES` only when explicitly enabled (`BLACKWINE_ENABLE_FRAMEGEN=1` or `ALLOY_FRAMEGEN=1`)."
            ),
            StackLayer(
                name: "macOS App, CLI & MCP Proxy",
                role: "Library, prefix management, session history, shared agent memory, shortcuts, and agent tooling",
                component: "BlackWine.app + blackwinectl + blackwine-host + blackwine-mcp (Swift 6)",
                license: "GPL-3.0-or-later",
                details: "`blackwinectl` is the single CLI source of truth; `blackwine-mcp` is a thin stdio proxy over `blackwinectl --json`."
            ),
        ]

        let repositories: [RepoInfo] = [
            RepoInfo(
                name: "blackwine",
                role: "macOS Swift 6 app, CLI, MCP proxy, build & packaging scripts",
                forkURL: "https://github.com/JoseHuertasDev/blackwine",
                upstreamURL: nil,
                license: "GPL-3.0-or-later",
                pinnedTag: provenance.appVersion,
                pinnedCommit: provenance.buildNumber
            ),
            RepoInfo(
                name: "wine",
                role: "Wine 12+ ARM64 / ARM64EC / WoW64 (branch blackwine/wine)",
                forkURL: "https://github.com/JoseHuertasDev/MetalSharp-Wine",
                upstreamURL: "https://github.com/metalsharp/MetalSharp-Wine",
                license: "LGPL-2.1-or-later",
                pinnedTag: provenance.wineTag,
                pinnedCommit: provenance.wineCommit
            ),
            RepoInfo(
                name: "fex",
                role: "FEX ARM64EC / WoW64 x86/x64 translator (branch blackwine/fex)",
                forkURL: "https://github.com/JoseHuertasDev/MetalSharp-Wine",
                upstreamURL: "https://github.com/FEX-Emu/FEX",
                license: "MIT",
                pinnedTag: provenance.fexTag,
                pinnedCommit: provenance.fexCommit
            ),
            RepoInfo(
                name: "mullion",
                role: "Mullion / DXMT Direct3D 10/11/12 → Metal 4/3.2 engine",
                forkURL: "https://github.com/JoseHuertasDev/mullion",
                upstreamURL: "https://github.com/dttdrv/mullion",
                license: "LGPL-2.1-or-later",
                pinnedTag: provenance.mullionTag,
                pinnedCommit: provenance.mullionCommit
            ),
            RepoInfo(
                name: "alloy",
                role: "Alloy Metal Frame Generation helper",
                forkURL: "https://github.com/JoseHuertasDev/alloy",
                upstreamURL: "https://github.com/FlakeIdea/alloy",
                license: "GPL-3.0",
                pinnedTag: provenance.alloyTag,
                pinnedCommit: provenance.alloyCommit
            ),
        ]

        let paths = PathMap(
            supportDirectory: supportDirectory.path,
            libraryFile: supportDirectory.appendingPathComponent("library.json").path,
            prefixesFile: supportDirectory.appendingPathComponent("prefixes.json").path,
            settingsFile: supportDirectory.appendingPathComponent("settings.json").path,
            prefixesDirectory: supportDirectory.appendingPathComponent("Prefixes").path,
            logsDirectory: supportDirectory.appendingPathComponent("Logs").path,
            sessionsDirectory: supportDirectory.appendingPathComponent("Sessions").path,
            memoryDirectory: supportDirectory.appendingPathComponent("Memory").path,
            cachesDirectory: cachesDirectory.path,
            fexCacheDirectory: cachesDirectory.appendingPathComponent("fex").path,
            shortcutsDirectory: shortcutsDirectory.path,
            activeRuntimeRoot: runtime?.root.path,
            activeRuntimeSource: runtime?.source.rawValue
        )

        let envVars: [EnvVarSpec] = [
            EnvVarSpec(
                name: "BLACKWINE_RUNTIME",
                layer: "BlackWine",
                defaultBehavior: "Overrides runtime discovery order before bundled/downloaded/~/.blackwine/runtime.",
                notes: "Host process env var; useful when testing custom-built runtimes.",
                userSettable: false
            ),
            EnvVarSpec(
                name: "BLACKWINE_DATA_DIR",
                layer: "BlackWine",
                defaultBehavior: "Overrides Application Support directory (library, prefixes, sessions, memory, logs).",
                notes: "Must be an absolute path. Does not relocate caches; set BLACKWINE_CACHE_DIR too for full isolation.",
                userSettable: false
            ),
            EnvVarSpec(
                name: "BLACKWINE_CACHE_DIR",
                layer: "BlackWine",
                defaultBehavior: "Overrides BlackWine caches directory (FEX AOT cache, icons, metrics).",
                notes: "Must be an absolute path; pair with BLACKWINE_DATA_DIR for fully isolated test environments.",
                userSettable: false
            ),
            EnvVarSpec(
                name: "WINEPREFIX",
                layer: "Wine",
                defaultBehavior: "Managed automatically by BlackWine per prefix.",
                notes: "Blocked in per-app user environment map; pass `--prefix` to `blackwinectl` instead.",
                userSettable: false
            ),
            EnvVarSpec(
                name: "WINEDEBUG",
                layer: "Wine",
                defaultBehavior: "Derived from logLevel: errors (-all,err+seh,err+module), standard (+err+virtual), verbose (fixme-all,+loaddll,+seh).",
                notes: "Managed key; select via `--log-level` or pass explicit override with `blackwinectl wine`.",
                userSettable: false
            ),
            EnvVarSpec(
                name: "WINEMSYNC",
                layer: "Wine",
                defaultBehavior: "1 when runtime supports MSync and syncMode != off.",
                notes: "Controls Mach-semaphore synchronization.",
                userSettable: true
            ),
            EnvVarSpec(
                name: "WINEDLLOVERRIDES",
                layer: "Wine",
                defaultBehavior: "Merges `mshtml=` (when Gecko absent) and `amd_fidelityfx_dx12=b;amd_fidelityfx_upscaler_dx12=b` (when FSR stand-in present).",
                notes: "Per-app values are merged with mandatory stand-ins rather than overwriting them.",
                userSettable: true
            ),
            EnvVarSpec(
                name: "FEX_TSOENABLED",
                layer: "FEX",
                defaultBehavior: "1 (Apple Silicon hardware TSO).",
                notes: "Ensures x86 memory ordering correctness.",
                userSettable: true
            ),
            EnvVarSpec(
                name: "FEX_ENABLECODECACHINGWIP",
                layer: "FEX",
                defaultBehavior: "1 when enableFEXAOT is true (cache in `Caches/blackwine/fex`).",
                notes: "Set to 0 to bypass persistent FEX AOT cache for a run.",
                userSettable: true
            ),
            EnvVarSpec(
                name: "FEX_SMCCHECKS",
                layer: "FEX",
                defaultBehavior: "Runtime default (unset); supports `mtrack`, `full`, `none`.",
                notes: "Relevant for games with self-modifying or JITted x86/x64 code.",
                userSettable: true
            ),
            EnvVarSpec(
                name: "DXMT_ENABLE_METAL4 / MULLION_D3D12_METAL4",
                layer: "Mullion / DXMT",
                defaultBehavior: "1 on M4+ when preferMetal4 && profile != powerSaver; 0 on M1/M2/M3.",
                notes: "Can be overridden per app to force Metal 3 or Metal 4.",
                userSettable: true
            ),
            EnvVarSpec(
                name: "MULLION_LOG_LEVEL",
                layer: "Mullion / DXMT",
                defaultBehavior: "error / warn / info based on logLevel.",
                notes: "Set `debug` or `trace` per app when investigating D3D10/11/12 shader or pipeline issues.",
                userSettable: true
            ),
            EnvVarSpec(
                name: "MULLION_METALFX_SPATIAL_SWAPCHAIN",
                layer: "Mullion / DXMT",
                defaultBehavior: "1 when graphics.metalFXUpscaling is enabled.",
                notes: "Swapchain-level MetalFX spatial upscaling.",
                userSettable: true
            ),
            EnvVarSpec(
                name: "BLACKWINE_ENABLE_FRAMEGEN / ALLOY_FRAMEGEN",
                layer: "Alloy / Mullion",
                defaultBehavior: "OFF by default (opt-in).",
                notes: "Set `BLACKWINE_ENABLE_FRAMEGEN=1` or `ALLOY_FRAMEGEN=1` to inject `libAlloyFrameGen.dylib`.",
                userSettable: true
            ),
            EnvVarSpec(
                name: "BLACKWINE_KEEP_MEMORY_MB",
                layer: "Mullion / DXMT",
                defaultBehavior: "Unset by default (avoid wiring RAM on <=16 GB Macs).",
                notes: "Optional mlock budget in MiB for high-RAM Macs.",
                userSettable: true
            ),
            EnvVarSpec(
                name: "MTL_HUD_ENABLED",
                layer: "Apple Metal",
                defaultBehavior: "1 when graphics.metalHUD is true.",
                notes: "Enables Metal Performance HUD overlay.",
                userSettable: true
            ),
            EnvVarSpec(
                name: "BLACKWINE_METRICS_OUT",
                layer: "Mullion / BlackWine",
                defaultBehavior: "Managed per session to capture HUD-free Mullion metrics JSON.",
                notes: "Persisted automatically into `<supportDirectory>/Sessions/<session-id>/metrics.json`.",
                userSettable: false
            ),
        ]

        let prefixModel = PrefixModelInfo(
            defaultMode: "Shared Windows prefix (`sharedWindows == true`)",
            explanation: "Apps and dependencies install into one shared Windows environment by default so VC++ redistributables, Wine Mono, Steam, and launchers see each other. Older or explicitly isolated prefixes stay separate if the executable resides inside their `drive_c`.",
            syncedCoreDLLs: coreSyncedDLLs,
            externalVolumesBehavior: "Before launch, `PrefixManager.syncExternalVolumes` maps every writable `/Volumes/*` drive to a persistent letter (`D:`–`Y:`) in `dosdevices/` without shifting existing letters.",
            dotNetSupport: "Wine Mono ARM64 is bundled in the runtime and installed silently into prefixes when `mscorlib.dll` is absent.",
            geckoPolicy: "Wine Gecko is omitted (`WINEDLLOVERRIDES` adds `mshtml=`) to avoid blocking modal downloads."
        )

        let graphicsModel = GraphicsModelInfo(
            hostSiliconGeneration: hostSilicon.displayName,
            usesPreM4Tuning: hostSilicon.usesPreM4Tuning,
            d3d10And11And12Engine: "Mullion / DXMT (Direct3D 10/11/12 → Metal 4 / Metal 3.2)",
            metalSelectionRule: "M4+ uses Metal 4 unless `preferMetal4 == false` or `profile == powerSaver`. M1/M2/M3 default to Metal 3 with pre-M4 tuning flags and raytracing disabled.",
            preM4AutomaticFlags: preM4AutomaticEnvKeys,
            upscalingAndFrameGen: "FSR 3.1 → MetalFX Temporal stand-in is active automatically when present in runtime; MetalFX spatial swapchain is controlled by `graphics.metalFXUpscaling`; Alloy FrameGen is opt-in via `BLACKWINE_ENABLE_FRAMEGEN=1`.",
            metricsOutput: "HUD-free JSON metrics written by Mullion to `BLACKWINE_METRICS_OUT` (frames_total, fps_avg, fps_p1, frame_time_p95_ms, stutters_over_50ms, pso_compiles, metal_api, metalfx, framegen, width, height)."
        )

        let fexModel = FEXModelInfo(
            x64Translator: "libarm64ecfex.dll + libarm64ecfex.so (ARM64EC)",
            x86Translator: "libwow64fex.dll + libwow64fex.so (WoW64)",
            memoryModel: "Hardware TSO (`FEX_TSOENABLED=1`)",
            pageSizeHandling: "4 KiB pages via `WINE_4K_PAGES=1` and `start /wait /unix <exe>` so ntdll spawns targets with `posix_spawnattr_set_4k_page_size_np`.",
            aotCacheBehavior: "Enabled when `enableFEXAOT == true`. Stores codemaps and compiled caches in `Caches/blackwine/fex`; compiles offline via `FEXOfflineCompiler64.exe process-all` (with optional `.pdata` pre-seeding).",
            smcAndDebuggingEnv: ["FEX_SMCCHECKS=mtrack|full|none", "FEX_ENABLECODECACHINGWIP=0|1", "FEX_PROFILESTATS=1"]
        )

        let limitations: [String] = [
            "Requires Apple Silicon (M1 or newer) and macOS 27.0+; Intel Macs and Rosetta 2 are not supported.",
            "Windows kernel-level anti-cheat drivers (EasyAntiCheat, BattlEye, Vanguard, Ricochet kernel) cannot run on macOS.",
            "OpenGL / D3D9 via WineMetalGL is optional/planned; check `blackwinectl runtime --json` (`hasWineMetalGL`).",
            "Wine Gecko is intentionally omitted (`mshtml=`); apps relying on MSHTML/IE embedded controls may need WebView2 or a workaround.",
            "User app environment variables cannot set `DYLD_*`, `LD_*`, `WINEPREFIX`, `WINEDEBUG`, or `BLACKWINE_METRICS_OUT`.",
            "Steam shortcuts and store-detected titles delegate launch through their store client (e.g. `steam.exe -silent -applaunch <id>`).",
        ]

        return Document(
            topic: topic.rawValue,
            summary: "BlackWine is a native ARM64 Windows compatibility layer for Apple Silicon (macOS 27+) built on Wine 12+ ARM64/ARM64EC + FEX (HW TSO + AOT cache) + Mullion/DXMT (D3D10/11/12 → Metal 4/3.2). Zero Rosetta 2, zero GPTK/D3DMetal, shared Windows prefix by default.",
            notWhatYouMightAssume: contrasts,
            stack: stack,
            repositories: repositories,
            provenance: provenance,
            paths: paths,
            environmentVariables: envVars,
            prefixModel: prefixModel,
            graphicsModel: graphicsModel,
            fexModel: fexModel,
            limitations: limitations
        )
    }

    public static func renderMarkdown(_ doc: Document, topic: Topic = .all) -> String {
        var out: [String] = []
        out.append("# BlackWine Architecture Reference (\(topic.rawValue))")
        out.append("")
        out.append(doc.summary)

        if topic == .all || topic == .overview {
            out.append("")
            out.append("## Not CrossOver / Not Rosetta / Not GPTK")
            for item in doc.notWhatYouMightAssume {
                out.append("- **\(item.topic):** Assumed: *\(item.commonAssumption)* -> Reality: \(item.blackwineReality)")
            }
        }

        if topic == .all || topic == .architecture {
            out.append("")
            out.append("## Stack Layers")
            for layer in doc.stack {
                out.append("- **\(layer.name)** (`\(layer.component)`, \(layer.license)): \(layer.role). \(layer.details)")
            }
        }

        if topic == .all || topic == .repos {
            out.append("")
            out.append("## Repositories & Pinned Revisions")
            out.append("- App version: `\(doc.provenance.appVersion)` (build `\(doc.provenance.buildNumber)`)")
            for repo in doc.repositories {
                let tagPart = repo.pinnedTag.map { " tag=`\($0)`" } ?? ""
                let commitPart = repo.pinnedCommit.map { " commit=`\($0)`" } ?? ""
                let up = repo.upstreamURL.map { " (upstream: \($0))" } ?? ""
                out.append("- **\(repo.name)** (\(repo.license)): \(repo.forkURL)\(up)\(tagPart)\(commitPart) — \(repo.role)")
            }
        }

        if topic == .all || topic == .paths {
            out.append("")
            out.append("## Local Paths on This Mac")
            out.append("- Support dir: `\(doc.paths.supportDirectory)`")
            out.append("- Library: `\(doc.paths.libraryFile)`")
            out.append("- Prefixes: `\(doc.paths.prefixesDirectory)` (`\(doc.paths.prefixesFile)`)")
            out.append("- Sessions: `\(doc.paths.sessionsDirectory)`")
            out.append("- Memory: `\(doc.paths.memoryDirectory)`")
            out.append("- Logs: `\(doc.paths.logsDirectory)`")
            out.append("- FEX AOT Cache: `\(doc.paths.fexCacheDirectory)`")
            out.append("- Shortcuts: `\(doc.paths.shortcutsDirectory)`")
            out.append("- Active runtime: `\(doc.paths.activeRuntimeRoot ?? "not found")` (\(doc.paths.activeRuntimeSource ?? "none"))")
        }

        if topic == .all || topic == .prefix {
            out.append("")
            out.append("## Windows Prefix Model")
            out.append("- Default: \(doc.prefixModel.defaultMode)")
            out.append("- \(doc.prefixModel.explanation)")
            out.append("- Core DLLs synced automatically into `system32`: \(doc.prefixModel.syncedCoreDLLs.joined(separator: ", "))")
            out.append("- External volumes: \(doc.prefixModel.externalVolumesBehavior)")
            out.append("- .NET: \(doc.prefixModel.dotNetSupport)")
            out.append("- Gecko: \(doc.prefixModel.geckoPolicy)")
        }

        if topic == .all || topic == .graphics {
            out.append("")
            out.append("## Graphics (Mullion / DXMT)")
            out.append("- Host silicon: `\(doc.graphicsModel.hostSiliconGeneration)` (pre-M4 tuning: \(doc.graphicsModel.usesPreM4Tuning ? "yes" : "no"))")
            out.append("- Engine: \(doc.graphicsModel.d3d10And11And12Engine)")
            out.append("- Metal selection: \(doc.graphicsModel.metalSelectionRule)")
            out.append("- Upscaling / FrameGen: \(doc.graphicsModel.upscalingAndFrameGen)")
            out.append("- Metrics: \(doc.graphicsModel.metricsOutput)")
            out.append("- Pre-M4 automatic flags: \(doc.graphicsModel.preM4AutomaticFlags.joined(separator: ", "))")
        }

        if topic == .all || topic == .fex {
            out.append("")
            out.append("## FEX CPU Translation")
            out.append("- x64: \(doc.fexModel.x64Translator)")
            out.append("- x86: \(doc.fexModel.x86Translator)")
            out.append("- Memory model: \(doc.fexModel.memoryModel)")
            out.append("- Page size: \(doc.fexModel.pageSizeHandling)")
            out.append("- AOT cache: \(doc.fexModel.aotCacheBehavior)")
            out.append("- Relevant env vars: \(doc.fexModel.smcAndDebuggingEnv.joined(separator: ", "))")
        }

        if topic == .all || topic == .env {
            out.append("")
            out.append("## Environment Variables")
            for env in doc.environmentVariables {
                let settable = env.userSettable ? "per-app ok" : "managed/host"
                out.append("- `\(env.name)` [\(env.layer), \(settable)]: \(env.defaultBehavior) \(env.notes)")
            }
        }

        if topic == .all || topic == .limitations {
            out.append("")
            out.append("## Known Limitations")
            for lim in doc.limitations {
                out.append("- \(lim)")
            }
        }

        return out.joined(separator: "\n")
    }
}
