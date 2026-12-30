// SPDX-License-Identifier: GPL-3.0-or-later

import BlackwineCore
import Foundation
import MachO
import Testing

@Suite("Agent Platform (Grounding, Coordination, Sessions, Memory, CLI & MCP Proxy)")
struct AgentPlatformTests {
    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("bw-agent-test-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Writes a minimal valid PE64 (`x86_64`, Windows GUI) executable for testing `PEInspector` & `resolveLaunchPlan`.
    private func writeMinimalPE64(to url: URL) throws {
        var data = Data(repeating: 0, count: 512)
        data[0] = 0x4D // 'M'
        data[1] = 0x5A // 'Z'
        // e_lfanew = 0x80
        data[0x3C] = 0x80
        // PE\0\0
        data[0x80] = 0x50
        data[0x81] = 0x45
        data[0x82] = 0x00
        data[0x83] = 0x00
        // Machine = IMAGE_FILE_MACHINE_AMD64 (0x8664)
        data[0x84] = 0x64
        data[0x85] = 0x86
        // SizeOfOptionalHeader = 0xF0
        data[0x94] = 0xF0
        // Characteristics = EXECUTABLE_IMAGE (0x0002), not DLL
        data[0x96] = 0x02
        // Optional header magic = PE32+ (0x020B)
        data[0x98] = 0x0B
        data[0x99] = 0x02
        // Subsystem at optional header + 68 (0x98 + 0x44 = 0xDC) = 2 (Windows GUI)
        data[0xDC] = 0x02
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private func makeFakeRuntime(in root: URL) throws -> WineRuntime {
        let fm = FileManager.default
        let binDir = root.appendingPathComponent("bin", isDirectory: true)
        let winDir = root.appendingPathComponent("lib/wine/aarch64-windows", isDirectory: true)
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: winDir, withIntermediateDirectories: true)

        let wineBin = binDir.appendingPathComponent("wine")
        // Dry runs inspect the loader without executing it. A script would be
        // rejected and discovery could silently fall back to an installed runtime.
        var header = mach_header_64()
        header.magic = MH_MAGIC_64
        header.cputype = CPU_TYPE_ARM64
        header.filetype = UInt32(MH_EXECUTE)
        try withUnsafeBytes(of: header) { try Data($0).write(to: wineBin) }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wineBin.path)

        // Put a sample core DLL in runtime to verify dry-run does NOT copy it into prefix.
        try Data("fake-d3d12".utf8).write(to: winDir.appendingPathComponent("d3d12core.dll"))

        let sourcesMD = """
        # BlackWine Runtime Source Offer & Pinned Commits
        - **Wine 12+ ARM64 / ARM64EC / WoW64** (LGPL-2.1-or-later)
          - Fork: https://github.com/JoseHuertasDev/MetalSharp-Wine.git (tag `wine-beta.15`, commit `aaaa1111`)
        - **FEX ARM64EC / WoW64 x86/x64 Translator** (MIT)
          - Fork: https://github.com/JoseHuertasDev/MetalSharp-Wine.git (tag `fex-beta.15`, commit `bbbb2222`)
        - **Mullion / DXMT DirectX 10/11/12 -> Metal Engine** (LGPL-2.1-or-later)
          - Fork: https://github.com/JoseHuertasDev/mullion.git (tag `mullion-beta.14`, commit `cccc3333`)
        - **Alloy Frame Generation Helper** (GPL-3.0)
          - Fork: https://github.com/JoseHuertasDev/alloy.git (tag `alloy-beta.14`, commit `dddd4444`)
        """
        try Data(sourcesMD.utf8).write(to: root.appendingPathComponent("SOURCES.md"))

        return WineRuntime(
            source: .custom,
            root: root,
            wineBinary: wineBin,
            version: "12.0",
            architectures: [.arm64],
            hasFEXArm64EC: true,
            hasFEXWoW64: true,
            hasFEXOfflineCompiler: true,
            hasDXMT: true,
            hasDXMTD3D12: true,
            hasMetal4: true,
            hasWineMetalGL: false,
            hasMSync: true,
            hasGnuTLS: true,
            hasFidelityFXStandIn: true,
            hasStreamlineStandIn: false,
            hasAlloyFrameGen: true,
            hasWineMono: true,
            hasWineGecko: false
        )
    }

    @Test("BlackwineArchitecture grounds agents against Rosetta/GPTK/CrossOver assumptions and parses SOURCES.md")
    func architectureGroundingAndProvenance() throws {
        let dir = try makeTempDir("arch")
        defer { try? FileManager.default.removeItem(at: dir) }

        let runtime = try makeFakeRuntime(in: dir.appendingPathComponent("runtime", isDirectory: true))
        let doc = BlackwineArchitecture.build(
            topic: .all,
            supportDirectory: dir,
            runtime: runtime,
            hostSilicon: .m1
        )

        #expect(doc.provenance.wineCommit == "aaaa1111")
        #expect(doc.provenance.fexCommit == "bbbb2222")
        #expect(doc.provenance.mullionCommit == "cccc3333")
        #expect(doc.provenance.alloyCommit == "dddd4444")
        #expect(doc.provenance.wineTag == "wine-beta.15")
        #expect(doc.graphicsModel.usesPreM4Tuning == true)
        #expect(doc.notWhatYouMightAssume.contains { $0.commonAssumption.contains("Rosetta") })
        #expect(doc.notWhatYouMightAssume.contains { $0.commonAssumption.contains("GPTK") })
        #expect(doc.notWhatYouMightAssume.contains { $0.commonAssumption.contains("CrossOver") })

        let md = BlackwineArchitecture.renderMarkdown(doc, topic: .all)
        #expect(md.contains("0% Rosetta 2"))
        #expect(md.contains("Mullion / DXMT"))
        #expect(md.contains("JoseHuertasDev/blackwine"))
    }

    @Test("WineBackend.resolveLaunchPlan is pure and does not mutate prefix DLLs or dosdevices")
    func resolveLaunchPlanIsPure() throws {
        let dir = try makeTempDir("dryrun")
        defer { try? FileManager.default.removeItem(at: dir) }

        let runtime = try makeFakeRuntime(in: dir.appendingPathComponent("runtime", isDirectory: true))
        let prefixPath = dir.appendingPathComponent("prefix", isDirectory: true)
        let system32 = prefixPath.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        try FileManager.default.createDirectory(at: system32, withIntermediateDirectories: true)
        try Data("WINE REGISTRY Version 2\n".utf8).write(to: prefixPath.appendingPathComponent("system.reg"))

        let gameExe = dir.appendingPathComponent("Game/demo.exe")
        try writeMinimalPE64(to: gameExe)

        let prefix = WinePrefix(name: "Windows", path: prefixPath, runtimeID: runtime.id)
        let app = WindowsApp(
            name: "Demo Game",
            kind: .game,
            folder: gameExe.deletingLastPathComponent(),
            executableRelativePath: "demo.exe",
            prefixID: prefix.id,
            arguments: ["-windowed"],
            environment: ["MULLION_LOG_LEVEL": "debug"]
        )

        let m1Backend = WineBackend(customRuntimeRoot: runtime.root, enableFEXAOT: true, hostSilicon: .m1)
        let plan = try m1Backend.resolveLaunchPlan(for: app, prefix: prefix, runtime: runtime)

        #expect(plan.peArchitecture == "x86-64")
        #expect(plan.command.environment["DXMT_ENABLE_METAL4"] == "0")
        #expect(plan.command.environment["MULLION_D3D12_RAYTRACING"] == "0")
        #expect(plan.command.environment["MULLION_LOG_LEVEL"] == "debug")
        #expect(plan.command.environment["FEX_TSOENABLED"] == "1")
        #expect(plan.command.arguments == ["start", "/wait", "/unix", gameExe.path, "-windowed"])

        // Purity assertion: system32/d3d12core.dll and dosdevices MUST NOT have been created by resolveLaunchPlan.
        #expect(!FileManager.default.fileExists(atPath: system32.appendingPathComponent("d3d12core.dll").path))
        #expect(!FileManager.default.fileExists(atPath: prefixPath.appendingPathComponent("dosdevices").path))
    }

    @Test("AppLibrary cross-process locking & reload preserves concurrent edits and AppSettings defaults MCP safely")
    func coordinatedLibraryAndSettingsDefaults() throws {
        let dir = try makeTempDir("coord")
        defer { try? FileManager.default.removeItem(at: dir) }

        let libFile = dir.appendingPathComponent("library.json")
        let libA = AppLibrary(fileURL: libFile)
        let libB = AppLibrary(fileURL: libFile)

        let app1 = WindowsApp(name: "Game One", folder: dir, executableRelativePath: "one.exe")
        let app2 = WindowsApp(name: "Game Two", folder: dir, executableRelativePath: "two.exe")

        try libA.add(app1)
        // libB still had empty in-memory array; adding app2 must merge on disk under flock rather than clobber app1.
        try libB.add(app2)

        let reloaded = libA.reload()
        #expect(reloaded.count == 2)
        #expect(Set(reloaded.map(\.name)) == ["Game One", "Game Two"])

        // Older settings.json without mcpAllowWrites/mcpRedactLogs must decode safely as read-only + redacted.
        let legacySettingsData = Data(#"{"enableFEXAOT":true,"logLevel":"standard"}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: legacySettingsData)
        #expect(decoded.mcpAllowWrites == false)
        #expect(decoded.mcpRedactLogs == true)
    }

    @Test("SessionStore records lifecycle, samples, logs, annotations, factual diff, and reconciles dead running PIDs")
    func sessionStoreFullLifecycle() throws {
        let dir = try makeTempDir("sessions")
        defer { try? FileManager.default.removeItem(at: dir) }

        let runtime = try makeFakeRuntime(in: dir.appendingPathComponent("runtime", isDirectory: true))
        let prefix = WinePrefix(name: "Windows", path: dir.appendingPathComponent("prefix"), runtimeID: runtime.id)
        let app = WindowsApp(name: "Spider-Man", kind: .game, folder: dir, executableRelativePath: "Spider-Man.exe")
        let store = SessionStore(supportDirectory: dir)

        let cmdA = LaunchCommand(
            executable: runtime.wineBinary,
            arguments: ["start", "/wait", "/unix", app.executableURL.path],
            environment: ["DXMT_ENABLE_METAL4": "0", "MULLION_FRAME_PACING": "1"]
        )
        let recA = try store.beginSession(
            sessionID: "20261229-100000-spider-a",
            origin: .gui,
            app: app,
            peArch: "x64",
            prefix: prefix,
            runtime: runtime,
            command: cmdA,
            logLevel: .standard,
            pid: 999_999 // nonexistent PID to test reconciliation later
        )

        // Write raw log lines including home path to verify redaction.
        let logContent = """
        [  0.10s] Starting /Users/testuser/Games/Spider-Man.exe
        [  1.20s] err:module:import_dll Library XINPUT1_3.dll not found
        [  2.50s] exit
        """
        try Data(logContent.utf8).write(to: URL(fileURLWithPath: recA.paths.logPath))

        store.appendSample(
            SessionSample(
                elapsedSec: 5,
                residentBytes: 2_147_483_648,
                thermalState: "nominal",
                lowPowerMode: false,
                onBattery: false,
                processCount: 4,
                interactiveProcesses: ["spider-man.exe"]
            ),
            to: recA.sessionID
        )

        // Reconcile dead PID on read before finish.
        let reconciled = try store.get(sessionID: recA.sessionID)
        #expect(reconciled.status == .unknownExit)

        let metricsA = MullionMetricsSnapshot(
            framesTotal: 1000, fpsAvg: 28.5, fpsP1: 18.0, frameTimeP95Ms: 42.0,
            stuttersOver50Ms: 5, psoCompiles: 120, metalAPI: "metal3", metalFX: false, frameGen: false, width: 1440, height: 900
        )
        _ = try store.finishSession(
            sessionID: recA.sessionID,
            launchState: .exited(code: 0),
            peakRamBytes: 2_147_483_648,
            thermalPeak: .nominal,
            metrics: metricsA
        )
        _ = try store.annotate(sessionID: recA.sessionID, verdict: .stutters, note: "Stutters while swinging", tags: ["manhattan"])

        // Create second session with changed env & improved FPS.
        let cmdB = LaunchCommand(
            executable: runtime.wineBinary,
            arguments: ["start", "/wait", "/unix", app.executableURL.path, "-windowed"],
            environment: ["DXMT_ENABLE_METAL4": "1", "NEW_FLAG": "yes"]
        )
        let recB = try store.beginSession(
            sessionID: "20261229-110000-spider-b",
            origin: .cli,
            app: app,
            peArch: "x64",
            prefix: prefix,
            runtime: runtime,
            command: cmdB,
            logLevel: .verbose
        )
        let metricsB = MullionMetricsSnapshot(
            framesTotal: 1200, fpsAvg: 34.0, fpsP1: 24.0, frameTimeP95Ms: 33.0,
            stuttersOver50Ms: 1, psoCompiles: 12, metalAPI: "metal4", metalFX: true, frameGen: false, width: 1440, height: 900
        )
        store.appendSample(
            SessionSample(elapsedSec: 5, residentBytes: 4096, thermalState: "serious",
                          lowPowerMode: true, onBattery: true, processCount: 1, interactiveProcesses: []),
            to: recB.sessionID
        )
        let finishedB = try store.finishSession(
            sessionID: recB.sessionID, launchState: .exited(code: 0), peakRamBytes: 1024,
            thermalPeak: .nominal, lowPowerMode: false, onBattery: false, metrics: metricsB
        )
        #expect(finishedB.peakRamBytes == 4096)
        #expect(finishedB.thermalPeak == "serious")
        #expect(finishedB.lowPowerMode == true && finishedB.onBattery == true)

        // Logs grep + tail + redact
        let grepSlice = try store.readLogs(sessionID: recA.sessionID, tail: 10, grep: "XINPUT", redact: true)
        #expect(grepSlice.returnedLines == 1)
        #expect(grepSlice.lines[0].contains("XINPUT1_3.dll"))

        let samples = try store.readSamples(sessionID: recA.sessionID)
        #expect(samples.count == 1)
        #expect(samples[0].interactiveProcesses == ["spider-man.exe"])

        // Factual diff
        let diff = try store.diff(from: recA.sessionID, to: recB.sessionID)
        #expect(diff.environmentAdded["NEW_FLAG"] == "yes")
        #expect(diff.environmentRemoved["MULLION_FRAME_PACING"] == "1")
        #expect(diff.environmentChanged.contains { $0.field == "DXMT_ENABLE_METAL4" && $0.from == "0" && $0.to == "1" })
        #expect(diff.argumentsChanged == true)
        let fpsDelta = diff.metricDeltas.first { $0.metric == "fps_avg" }
        #expect(fpsDelta?.delta == 5.5)

        // Latest resolves to session B
        let latest = try store.get(sessionID: "latest")
        #expect(latest.sessionID == recB.sessionID)
    }

    @Test("MemoryStore supports CRUD, search, and app context bundling")
    func memoryStoreOperations() throws {
        let dir = try makeTempDir("memory")
        defer { try? FileManager.default.removeItem(at: dir) }

        let mem = MemoryStore(supportDirectory: dir)
        let sessions = SessionStore(supportDirectory: dir)
        let app = WindowsApp(name: "Red Dead Redemption 2", kind: .game, folder: dir, executableRelativePath: "RDR2.exe")

        let globalPref = try mem.add(
            scope: "global",
            kind: "preference",
            title: "Keep native resolution",
            body: "Player prefers keeping 1440x900 native before enabling spatial upscaling.",
            tags: ["quality"]
        )
        let gameExp = try mem.add(
            scope: MemoryStore.gameScope(for: app.name),
            kind: "experiment",
            title: "Needs launcher",
            body: "Direct RDR2.exe exits asking for Rockstar Launcher.",
            tags: ["launcher", "rdr2"],
            sessionIDs: ["20261229-090000-rdr2-abc"]
        )

        #expect(mem.list(scope: "global").count == 1)
        #expect(mem.search(query: "rockstar launcher").map(\.id) == [gameExp.id])

        let updated = try mem.update(id: gameExp.id, kind: "fact", addSessionIDs: ["20261229-091500-rdr2-def"])
        #expect(updated.kind == "fact")
        #expect(updated.sessionIDs.count == 2)

        let ctx = mem.context(for: app, sessionStore: sessions)
        #expect(ctx.globalMemories.map(\.id) == [globalPref.id])
        #expect(ctx.appMemories.map(\.id) == [gameExp.id])

        try mem.delete(id: globalPref.id)
        #expect(mem.list(scope: "global").isEmpty)
    }

    @Test("EcosystemInspector inspects prefix dosdevices, registered URL schemes, and key DLLs")
    func ecosystemPrefixInspection() throws {
        let dir = try makeTempDir("eco")
        defer { try? FileManager.default.removeItem(at: dir) }

        let prefixPath = dir.appendingPathComponent("prefix", isDirectory: true)
        let system32 = prefixPath.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        let dosdevices = prefixPath.appendingPathComponent("dosdevices", isDirectory: true)
        try FileManager.default.createDirectory(at: system32, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dosdevices, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: dosdevices.appendingPathComponent("c:"), withDestinationURL: prefixPath.appendingPathComponent("drive_c"))
        try Data("dll".utf8).write(to: system32.appendingPathComponent("d3d12core.dll"))
        try Data("dll".utf8).write(to: system32.appendingPathComponent("vcruntime140.dll"))
        let reg = """
        WINE REGISTRY Version 2
        [Software\\\\Classes\\\\link2ea\\\\shell\\\\open\\\\command] 1700000000
        @="C:\\\\Program Files\\\\EA\\\\EALauncher.exe"
        """
        try Data(reg.utf8).write(to: prefixPath.appendingPathComponent("system.reg"))

        var prefix = WinePrefix(name: "Windows", path: prefixPath)
        prefix.sharedWindows = true
        let details = EcosystemInspector.inspectPrefix(prefix)

        #expect(details.initialized == true)
        #expect(details.sharedWindows == true)
        #expect(details.drives.contains { $0.letter == "C:" && $0.exists })
        #expect(details.registeredSchemes.contains("link2ea"))
        #expect(details.keyDLLs.first { $0.name == "d3d12core.dll" }?.exists == true)
        #expect(details.keyDLLs.first { $0.name == "vcruntime140.dll" }?.exists == true)
        #expect(details.keyDLLs.first { $0.name == "xinput1_3.dll" }?.exists == false)
    }

    @Test("End-to-end blackwinectl --json and blackwine-mcp stdio proxy enforce read-only default and proxy primitives")
    func endToEndCLIAndMCPProxy() throws {
        // Locate freshly built binaries in the same build directory as the test bundle.
        let testBundleURL = Bundle(for: BundleFinder.self).bundleURL
        let binDir = testBundleURL.deletingLastPathComponent()
        let cliURL = binDir.appendingPathComponent("blackwinectl")
        let mcpURL = binDir.appendingPathComponent("blackwine-mcp")
        guard FileManager.default.isExecutableFile(atPath: cliURL.path),
              FileManager.default.isExecutableFile(atPath: mcpURL.path) else {
            // If only `swift test` built the test target without building executables first, skip cleanly.
            return
        }

        let dataDir = try makeTempDir("e2e-data")
        defer { try? FileManager.default.removeItem(at: dataDir) }

        func runCLI(_ args: [String]) throws -> (status: Int32, json: [String: Any]) {
            let p = Process()
            p.executableURL = cliURL
            p.arguments = args
            var env = ProcessInfo.processInfo.environment
            env["BLACKWINE_DATA_DIR"] = dataDir.path
            p.environment = env
            let out = Pipe()
            p.standardOutput = out
            p.standardError = Pipe()
            try p.run()
            p.waitUntilExit()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            let parsed = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            return (p.terminationStatus, parsed)
        }

        // 1. CLI explain + memory roundtrip
        let explainRes = try runCLI(["explain", "overview", "--json"])
        #expect(explainRes.status == 0)
        #expect((explainRes.json["ok"] as? Bool) == true)
        #expect((explainRes.json["schema_version"] as? Int) == 1)

        let overview = try #require(explainRes.json["data"] as? [String: Any])
        #expect(overview["notWhatYouMightAssume"] != nil)
        #expect(overview["paths"] == nil)
        let repos = try #require(runCLI(["explain", "repos", "--json"]).json["data"] as? [String: Any])
        #expect(repos["repositories"] != nil && repos["provenance"] != nil)
        #expect(repos["environmentVariables"] == nil)

        // 2. MCP stdio session in default read-only mode
        func runMCPSession(extraArgs: [String], requests: [[String: Any]]) throws -> [[String: Any]] {
            let p = Process()
            p.executableURL = mcpURL
            p.arguments = ["--cli", cliURL.path] + extraArgs
            var env = ProcessInfo.processInfo.environment
            env["BLACKWINE_DATA_DIR"] = dataDir.path
            p.environment = env
            let inPipe = Pipe()
            let outPipe = Pipe()
            p.standardInput = inPipe
            p.standardOutput = outPipe
            p.standardError = Pipe()
            try p.run()

            for req in requests {
                var line = try JSONSerialization.data(withJSONObject: req)
                line.append(0x0A)
                inPipe.fileHandleForWriting.write(line)
            }
            try? inPipe.fileHandleForWriting.close()
            let output = String(decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            return output.split(whereSeparator: \.isNewline).compactMap { line in
                try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            }
        }

        let roResponses = try runMCPSession(extraArgs: [], requests: [
            ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-03-26"]],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": [:]],
            ["jsonrpc": "2.0", "id": 3, "method": "resources/read", "params": ["uri": "blackwine://architecture"]],
            ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "bw_memory_add", "arguments": [
                "scope": "global", "kind": "fact", "title": "Blocked write", "body": "Should fail in read-only"
            ]]],
            ["jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": ["name": "bw_explain", "arguments": [
                "unknown_param": "nope"
            ]]],
        ])

        #expect(roResponses.count == 5)
        let initResult = roResponses[0]["result"] as? [String: Any]
        let instructions = initResult?["instructions"] as? String ?? ""
        #expect(instructions.contains("0% Rosetta 2"))
        #expect(instructions.contains("Mullion/DXMT"))

        let toolsResult = roResponses[1]["result"] as? [String: Any]
        let tools = (toolsResult?["tools"] as? [[String: Any]]) ?? []
        let toolNames = tools.compactMap { $0["name"] as? String }
        #expect(toolNames.contains("bw_explain"))
        #expect(toolNames.contains("bw_sessions_diff"))
        #expect(toolNames.contains("bw_memory_context"))
        #expect(toolNames.contains("bw_launch_dry_run"))
        // Principle: NO opinionated diagnose_* oracle tools!
        #expect(!toolNames.contains { $0.contains("diagnose") })

        // Resource read returns proxied architecture JSON
        let resRead = roResponses[2]["result"] as? [String: Any]
        let contents = (resRead?["contents"] as? [[String: Any]]) ?? []
        let archText = contents.first?["text"] as? String ?? ""
        #expect(archText.contains("Mullion / DXMT"))

        // Read-only mode blocks bw_memory_add
        let blockedWrite = roResponses[3]["result"] as? [String: Any]
        #expect((blockedWrite?["isError"] as? Bool) == true)

        // Unknown parameter rejected
        let badParam = roResponses[4]["result"] as? [String: Any]
        #expect((badParam?["isError"] as? Bool) == true)

        // 3. MCP with --allow-writes succeeds and persists to CLI-visible memory store
        let rwResponses = try runMCPSession(extraArgs: ["--allow-writes"], requests: [
            ["jsonrpc": "2.0", "id": 10, "method": "tools/call", "params": ["name": "bw_memory_add", "arguments": [
                "scope": "global",
                "kind": "fact",
                "title": "MCP Proxy Verified",
                "body": "Written through blackwine-mcp -> blackwinectl --json",
            ]]],
        ])
        let rwResult = rwResponses.first?["result"] as? [String: Any]
        #expect((rwResult?["isError"] as? Bool) == false)

        let cliMemList = try runCLI(["memory", "list", "--json"])
        #expect(cliMemList.status == 0)
        let memEntries = (cliMemList.json["data"] as? [[String: Any]]) ?? []
        #expect(memEntries.count == 1)
        #expect((memEntries.first?["title"] as? String) == "MCP Proxy Verified")

        // Read more than a pipe buffer through the actual proxy, then reuse the same server.
        let longNote = String(repeating: "Frame pacing observation. ", count: 5_000)
        try MemoryStore(supportDirectory: dataDir).add(scope: "global", kind: "note", title: "Long note", body: longNote)
        let responses = try runMCPSession(extraArgs: [], requests: [
            ["jsonrpc": "2.0", "id": 11, "method": "tools/call", "params": ["name": "bw_memory_list", "arguments": ["kind": "note"]]],
            ["jsonrpc": "2.0", "id": 12, "method": "ping"],
        ])
        let result = try #require(responses.first?["result"] as? [String: Any])
        let envelope = try #require(result["structuredContent"] as? [String: Any])
        let notes = try #require(envelope["data"] as? [[String: Any]])
        #expect(notes.first?["body"] as? String == longNote)
        #expect(responses.last?["id"] as? Int == 12)

        let stop = try runMCPSession(extraArgs: ["--allow-writes"], requests: [
            ["jsonrpc": "2.0", "id": 13, "method": "tools/call", "params": [
                "name": "bw_stop", "arguments": ["session_id": "unknown", "prefix": "shared"],
            ]],
        ])
        let rejected = try #require(stop.first?["result"] as? [String: Any])
        let content = try #require(rejected["content"] as? [[String: Any]])
        #expect((content.first?["text"] as? String)?.contains("exactly one") == true)

        // 4. Symlink installer creates both `blackwine` and `blackwinectl` and `-h` / subcommand `--help` adapt name.
        let fakeBinDir = dataDir.appendingPathComponent("bin", isDirectory: true)
        let aliasURL = try AgentIntegrationInstaller.installCLISymlink(installDirectory: fakeBinDir, sourceBinary: cliURL)
        #expect(aliasURL.lastPathComponent == "blackwine")
        #expect(FileManager.default.isExecutableFile(atPath: fakeBinDir.appendingPathComponent("blackwinectl").path))
        let helpProc = Process()
        helpProc.executableURL = aliasURL
        helpProc.arguments = ["-h"]
        let helpOut = Pipe()
        helpProc.standardOutput = helpOut
        try helpProc.run()
        helpProc.waitUntilExit()
        let helpText = String(decoding: helpOut.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(helpProc.terminationStatus == 0)
        #expect(helpText.contains("blackwine: Native ARM64 CLI"))
        #expect(helpText.contains("blackwine <command> --help"))
    }

    @Test("QA regression: strict flags, corrupt JSON preservation, secret env redaction, --json boundary, and MCP types")
    func qaHardeningRegressions() throws {
        let testBundleURL = Bundle(for: BundleFinder.self).bundleURL
        let binDir = testBundleURL.deletingLastPathComponent()
        let cliURL = binDir.appendingPathComponent("blackwinectl")
        let mcpURL = binDir.appendingPathComponent("blackwine-mcp")
        guard FileManager.default.isExecutableFile(atPath: cliURL.path),
              FileManager.default.isExecutableFile(atPath: mcpURL.path) else {
            return
        }

        let rootDir = try makeTempDir("qa-regress")
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let dataDir = rootDir.appendingPathComponent("data", isDirectory: true)
        let cacheDir = rootDir.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        func runCLI(
            _ args: [String], data: URL = dataDir, cwd: URL = rootDir, runtimeRoot: URL? = nil
        ) throws -> (status: Int32, raw: String, json: [String: Any]) {
            let p = Process()
            p.executableURL = cliURL
            p.arguments = args
            p.currentDirectoryURL = cwd
            var env = ProcessInfo.processInfo.environment
            env["BLACKWINE_DATA_DIR"] = data.path
            env["BLACKWINE_CACHE_DIR"] = cacheDir.path
            if let runtimeRoot { env["BLACKWINE_RUNTIME"] = runtimeRoot.path }
            p.environment = env
            let out = Pipe()
            p.standardOutput = out
            p.standardError = Pipe()
            try p.run()
            let raw = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            let parsed = (try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]) ?? [:]
            return (p.terminationStatus, raw, parsed)
        }

        // 1. Corrupt JSON is never treated as empty or overwritten.
        let corruptDir = rootDir.appendingPathComponent("corrupt", isDirectory: true)
        try FileManager.default.createDirectory(at: corruptDir.appendingPathComponent("Memory"), withIntermediateDirectories: true)
        let broken = "{broken"
        let libFile = corruptDir.appendingPathComponent("library.json")
        let prefFile = corruptDir.appendingPathComponent("prefixes.json")
        let memFile = corruptDir.appendingPathComponent("Memory/entries.json")
        try Data(broken.utf8).write(to: libFile)
        try Data(broken.utf8).write(to: prefFile)
        try Data(broken.utf8).write(to: memFile)

        #expect(try runCLI(["apps", "list", "--json"], data: corruptDir).status != 0)
        #expect(try runCLI(["prefixes", "list", "--json"], data: corruptDir).status != 0)
        #expect(try runCLI(["memory", "list", "--json"], data: corruptDir).status != 0)
        #expect(try runCLI(["memory", "add", "--scope", "global", "--kind", "fact", "--title", "x", "--body", "y", "--json"], data: corruptDir).status != 0)
        #expect((try String(contentsOf: memFile, encoding: .utf8)) == broken)
        #expect((try String(contentsOf: libFile, encoding: .utf8)) == broken)

        // 2. Reject nonexistent file on `inspect` and plain text renamed `.exe` on `apps add`.
        let fakeExe = rootDir.appendingPathComponent("not-a-pe.exe")
        try Data("just plain text".utf8).write(to: fakeExe)
        let inspectMissing = try runCLI(["inspect", rootDir.appendingPathComponent("missing.exe").path, "--json"])
        #expect(inspectMissing.status != 0)
        let addFake = try runCLI(["apps", "add", fakeExe.path, "--json"])
        #expect(addFake.status != 0)

        // 3. Valid PE + strict flag & value rejection (including --dry-rnu typo!).
        let realPE = rootDir.appendingPathComponent("valid.exe")
        try writeMinimalPE64(to: realPE)
        let badKind = try runCLI(["apps", "add", realPE.path, "--kind", "other", "--json"])
        #expect(badKind.status != 0)

        let added = try runCLI(["apps", "add", realPE.path, "--name", "ValidPE", "--json"])
        #expect(added.status == 0)
        let appID = ((added.json["data"] as? [String: Any])?["id"] as? String) ?? ""
        #expect(!appID.isEmpty)

        #expect(try runCLI(["apps", "update", appID, "--framegen", "maybe", "--json"]).status != 0)
        #expect(try runCLI(["apps", "update", appID, "--profile", "bogus", "--json"]).status != 0)
        #expect(try runCLI(["launch", appID, "--dry-rnu", "--json"]).status != 0)
        #expect(try runCLI(["sessions", "list", "--limit", "-1", "--json"]).status != 0)
        #expect(try runCLI(["sessions", "list", "--limit", "0", "--json"]).status != 0)
        #expect(try runCLI(["sessions", "list", "--limit", "typo", "--json"]).status != 0)

        // 4. `write-notices --help` does not create a `--help` file; leading `--json --version` works.
        let wnHelp = try runCLI(["write-notices", "--help"], cwd: rootDir)
        #expect(wnHelp.status == 0)
        #expect(!FileManager.default.fileExists(atPath: rootDir.appendingPathComponent("--help").path))
        let ver = try runCLI(["--json", "--version"])
        #expect(ver.status == 0)
        #expect((ver.json["ok"] as? Bool) == true)

        // 5. `BLACKWINE_CACHE_DIR` isolates caches status.
        let caches = try runCLI(["caches", "status", "--json"])
        #expect(caches.status == 0)
        let fexDir = ((caches.json["data"] as? [String: Any])?["fexCacheDirectory"] as? String) ?? ""
        #expect(fexDir.hasPrefix(cacheDir.path))

        // 6. Secret env var redaction in `SessionRecord.redacted()` and `LogRedactor`.
        let fakeRuntime = try makeFakeRuntime(in: rootDir.appendingPathComponent("rt", isDirectory: true))
        let prefix = WinePrefix(name: "Windows", path: dataDir.appendingPathComponent("Prefixes/win"))
        let app = WindowsApp(name: "SecretTest", kind: .game, folder: rootDir, executableRelativePath: "valid.exe")
        let cmd = LaunchCommand(
            executable: fakeRuntime.wineBinary,
            arguments: ["start", "/wait", "/unix", realPE.path],
            environment: ["QA_API_TOKEN": "super_secret_98765", "MULLION_LOG_LEVEL": "info"]
        )
        let sStore = SessionStore(supportDirectory: dataDir)
        let rec = try sStore.beginSession(
            sessionID: "20261229-220000-secret-1",
            origin: .cli,
            app: app,
            peArch: "x86-64",
            prefix: prefix,
            runtime: fakeRuntime,
            command: cmd,
            logLevel: .standard
        )
        let gotRedacted = try runCLI(["sessions", "get", rec.sessionID, "--redact", "--json"])
        #expect(gotRedacted.status == 0)
        #expect(!gotRedacted.raw.contains("super_secret_98765"))
        let redactedLine = LogRedactor.redact("QA_API_TOKEN=super_secret_98765")
        #expect(!redactedLine.contains("super_secret_98765"))

        // 7. MCP strict boolean validation & structuredContent.
        let p = Process()
        p.executableURL = mcpURL
        p.arguments = ["--cli", cliURL.path, "--allow-writes"]
        var env = ProcessInfo.processInfo.environment
        env["BLACKWINE_DATA_DIR"] = dataDir.path
        env["BLACKWINE_CACHE_DIR"] = cacheDir.path
        p.environment = env
        let inPipe = Pipe()
        let outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = Pipe()
        try p.run()

        let reqs: [[String: Any]] = [
            ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "bw_apps_update", "arguments": ["app": appID, "framegen": "maybe"]]],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "bw_apps_update", "arguments": ["app": appID, "framegen": true]]],
            ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "bw_sessions_get", "arguments": ["session_id": rec.sessionID, "redact": true]]],
        ]
        for r in reqs {
            var line = try JSONSerialization.data(withJSONObject: r)
            line.append(0x0A)
            inPipe.fileHandleForWriting.write(line)
        }
        try? inPipe.fileHandleForWriting.close()
        p.waitUntilExit()
        let mcpOut = String(decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let resps = mcpOut.split(whereSeparator: \.isNewline).compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
        #expect(resps.count == 3)
        // "maybe" rejected for boolean schema
        #expect(((resps[0]["result"] as? [String: Any])?["isError"] as? Bool) == true)
        // true accepted & structuredContent populated
        let okUpdate = resps[1]["result"] as? [String: Any]
        #expect((okUpdate?["isError"] as? Bool) == false)
        #expect((okUpdate?["structuredContent"] as? [String: Any])?["ok"] as? Bool == true)
        // redacted session does not leak QA_API_TOKEN
        let secRespText = ((((resps[2]["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first)?["text"] as? String) ?? ""
        #expect(!secRespText.contains("super_secret_98765"))

        // 8. Round 2 QA regressions:
        // (a) `apps list --managed-only --stores-only` rejected as conflicting.
        #expect(try runCLI(["apps", "list", "--managed-only", "--stores-only", "--json"]).status != 0)
        // (b) `inspect` rejects a plain-text file renamed `.exe`.
        #expect(try runCLI(["inspect", fakeExe.path, "--json"]).status != 0)
        // (c) `launch --dry-run` creates ZERO files in a fresh BLACKWINE_DATA_DIR (no bin/xdg-open).
        let dryDataDir = rootDir.appendingPathComponent("dry-data", isDirectory: true)
        try FileManager.default.createDirectory(at: dryDataDir, withIntermediateDirectories: true)
        let fakeRuntimeRoot = rootDir.appendingPathComponent("dry-rt", isDirectory: true)
        _ = try makeFakeRuntime(in: fakeRuntimeRoot)
        // Write only library.json (no prefixes.json, no bin/xdg-open).
        let dryApp = WindowsApp(name: "DryApp", kind: .game, folder: rootDir, executableRelativePath: "valid.exe")
        let dryLib = AppLibrary(fileURL: dryDataDir.appendingPathComponent("library.json"))
        try dryLib.add(dryApp)
        let beforeEntries = Set(try FileManager.default.subpathsOfDirectory(atPath: dryDataDir.path))
        let dryRun = try runCLI(
            ["launch", dryApp.id.uuidString, "--dry-run", "--json"],
            data: dryDataDir, runtimeRoot: fakeRuntimeRoot
        )
        #expect(dryRun.status == 0)
        let plan = try #require(dryRun.json["data"] as? [String: Any])
        #expect(plan["dryRun"] as? Bool == true)
        #expect(plan["runtimeRoot"] as? String == fakeRuntimeRoot.path)
        let afterEntries = Set(try FileManager.default.subpathsOfDirectory(atPath: dryDataDir.path))
        #expect(afterEntries == beforeEntries)
        #expect(!FileManager.default.fileExists(atPath: dryDataDir.appendingPathComponent("bin/xdg-open").path))

        // (d) Supervised session never flips to `unknown_exit` while supervisorPID is alive,
        //     and `markStopRequested` is preserved by `finishSession(stopRequested: false)`.
        let supRec = try sStore.beginSession(
            sessionID: "20261229-220500-supervised-1",
            origin: .cli,
            app: app,
            peArch: "x86-64",
            prefix: prefix,
            runtime: fakeRuntime,
            command: cmd,
            logLevel: .standard,
            pid: 999_999,
            supervisorPID: ProcessInfo.processInfo.processIdentifier
        )
        let reconciledWhileSupervised = try sStore.get(sessionID: supRec.sessionID, reconcileRunning: true)
        #expect(reconciledWhileSupervised.status == .running)
        sStore.markStopRequested(for: supRec.sessionID)
        let finishedSup = try sStore.finishSession(
            sessionID: supRec.sessionID,
            launchState: .terminatedBySignal(15),
            stopRequested: false
        )
        #expect(finishedSup.status == .signal)
        #expect(finishedSup.signal == 15)
        #expect(finishedSup.stopRequested == true)
        #expect(finishedSup.supervisorPID == nil)

        // (e) `stop --prefix` actually terminates live prefix processes and reports honest stoppedPIDs/remainingPIDs.
        let stopPrefixMgr = PrefixManager(storageRoot: dataDir)
        let sharedPref = try stopPrefixMgr.sharedWindowsPrefix(runtimeID: fakeRuntime.id)
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["30"]
        var sleepEnv = ProcessInfo.processInfo.environment
        sleepEnv["WINEPREFIX"] = sharedPref.path.path
        sleeper.environment = sleepEnv
        try sleeper.run()
        defer {
            if sleeper.isRunning { sleeper.terminate() }
        }
        let sleeperPID = sleeper.processIdentifier
        let prefSess = try sStore.beginSession(
            sessionID: "20261229-221000-prefstop-1",
            origin: .cli,
            app: app,
            peArch: "x86-64",
            prefix: sharedPref,
            runtime: fakeRuntime,
            command: cmd,
            logLevel: .standard,
            pid: sleeperPID
        )
        let stopResp = try runCLI(["stop", "--prefix", "shared", "--json"])
        #expect(stopResp.status == 0)
        let stopData = stopResp.json["data"] as? [String: Any]
        let stoppedList = (stopData?["stoppedPIDs"] as? [Int]) ?? []
        let remainingList = (stopData?["remainingPIDs"] as? [Int]) ?? [-1]
        #expect(stoppedList.contains(Int(sleeperPID)))
        #expect(remainingList.isEmpty)
        #expect(!sleeper.isRunning)
        let updatedPrefSess = try sStore.get(sessionID: prefSess.sessionID, reconcileRunning: false)
        #expect(updatedPrefSess.stopRequested == true)
    }
}

private final class BundleFinder {}
