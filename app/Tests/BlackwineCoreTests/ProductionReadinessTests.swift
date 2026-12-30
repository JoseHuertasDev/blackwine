// SPDX-License-Identifier: GPL-3.0-or-later

import BlackwineCore
import CryptoKit
import Darwin
import Foundation
import Testing

@Suite("Production Readiness", .serialized)
struct ProductionReadinessTests {
    // MARK: - Localization (EN + ES)

    @Test("L10n resolves English and Spanish automatically and respects manual override")
    func localizationResolutionAndCopy() {
        #expect(L10n.resolve(.system, preferredLanguages: ["es-419", "en-US"]) == .es)
        #expect(L10n.resolve(.system, preferredLanguages: ["es", "en"]) == .es)
        #expect(L10n.resolve(.system, preferredLanguages: ["en-US", "es-ES"]) == .en)
        #expect(L10n.resolve(.system, preferredLanguages: ["fr-FR"]) == .en)
        #expect(L10n.resolve(.system, preferredLanguages: []) == .en)
        #expect(L10n.resolve(.en, preferredLanguages: ["es-ES"]) == .en)
        #expect(L10n.resolve(.es, preferredLanguages: ["en-US"]) == .es)

        let previous = L10n.preference
        defer { L10n.setPreference(previous) }

        L10n.setPreference(.en)
        #expect(L10n.current == .en)
        #expect(L10n.t(en: "Hello", es: "Hola") == "Hello")
        #expect(TermsOfUse.title == "Terms of Use & Anonymous Diagnostics")
        #expect(UpdateError.httpError(404).localizedDescription.contains("HTTP status 404"))

        L10n.setPreference(.es)
        #expect(L10n.current == .es)
        #expect(L10n.t(en: "Hello", es: "Hola") == "Hola")
        #expect(TermsOfUse.title == "Términos de uso y diagnóstico anónimo")
        #expect(UpdateError.httpError(404).localizedDescription.contains("código HTTP 404"))

        // Explicit language overrides work cleanly across APIs.
        let guideEN = GraphicsGuide.steps(displayRefreshRate: 120, language: .en)
        let guideES = GraphicsGuide.steps(displayRefreshRate: 120, language: .es)
        #expect(guideEN.count == 6)
        #expect(guideES.count == 6)
        #expect(guideEN[4].paragraphs[0].contains("120 Hz"))
        #expect(guideES[4].paragraphs[0].contains("120 Hz"))
        #expect(guideEN[0].title != guideES[0].title)
    }

    // MARK: - SystemRequirements & MacConditions

    @Test("SystemRequirements evaluates Apple Silicon, macOS 27+, RAM, and free disk")
    func systemRequirementsEvaluation() {
        let sixteenGB: UInt64 = 16 * 1024 * 1024 * 1024
        let eightGB: UInt64 = 8 * 1024 * 1024 * 1024

        let intel = SystemRequirements.evaluate(
            isAppleSilicon: false,
            macOSMajor: 27,
            macOSMinor: 0,
            macOSPatch: 0,
            physicalMemoryBytes: sixteenGB,
            freeDiskBytes: 50_000_000_000,
            chipName: "Intel Core i9",
            language: .es
        )
        #expect(intel.isBlocked)
        #expect(intel.items.first { $0.id == "arch" }?.status == .blocked)

        let oldMacOS = SystemRequirements.evaluate(
            isAppleSilicon: true,
            macOSMajor: 26,
            macOSMinor: 4,
            macOSPatch: 0,
            physicalMemoryBytes: sixteenGB,
            freeDiskBytes: 50_000_000_000,
            chipName: "Apple M1",
            language: .en
        )
        #expect(oldMacOS.isBlocked)
        #expect(oldMacOS.macOSVersion == "26.4")
        #expect(oldMacOS.items.first { $0.id == "os" }?.status == .blocked)
        #expect(oldMacOS.items.first { $0.id == "os" }?.detail.contains("macOS 27.0") == true)

        let m1_8gb_es = SystemRequirements.evaluate(
            isAppleSilicon: true,
            macOSMajor: 27,
            macOSMinor: 2,
            macOSPatch: 1,
            physicalMemoryBytes: eightGB,
            freeDiskBytes: 20_000_000_000,
            chipName: "Apple M1",
            language: .es
        )
        #expect(!m1_8gb_es.isBlocked)
        #expect(m1_8gb_es.hasWarnings)
        #expect(m1_8gb_es.ramGB == 8)
        #expect(m1_8gb_es.macOSVersion == "27.2.1")
        let memItemES = m1_8gb_es.items.first { $0.id == "memory" }
        #expect(memItemES?.status == .warning)
        #expect(memItemES?.detail == "Tu Mac tiene 8 GB: apps de Windows y juegos livianos funcionan, pero juegos modernos requieren 16 GB o más.")

        let m1_8gb_en = SystemRequirements.evaluate(
            isAppleSilicon: true,
            macOSMajor: 27,
            macOSMinor: 2,
            macOSPatch: 1,
            physicalMemoryBytes: eightGB,
            freeDiskBytes: 20_000_000_000,
            chipName: "Apple M1",
            language: .en
        )
        #expect(m1_8gb_en.items.first { $0.id == "memory" }?.detail.contains("Your Mac has 8 GB") == true)

        let m1_16gb = SystemRequirements.evaluate(
            isAppleSilicon: true,
            macOSMajor: 27,
            macOSMinor: 0,
            macOSPatch: 0,
            physicalMemoryBytes: sixteenGB,
            freeDiskBytes: 20_000_000_000,
            chipName: "Apple M1",
            language: .es
        )
        #expect(!m1_16gb.isBlocked)
        #expect(!m1_16gb.hasWarnings)
        #expect(m1_16gb.items.allSatisfy { $0.status == .ok })

        let lowDisk = SystemRequirements.evaluate(
            isAppleSilicon: true,
            macOSMajor: 27,
            macOSMinor: 0,
            macOSPatch: 0,
            physicalMemoryBytes: sixteenGB,
            freeDiskBytes: 4_000_000_000,
            chipName: "Apple M1"
        )
        #expect(lowDisk.isBlocked)
        #expect(lowDisk.items.first { $0.id == "disk" }?.status == .blocked)

        // Smoke-check current host.
        let host = SystemRequirements.current()
        #expect(host.items.count == 4)
        #expect(host.ramGB >= 1)
    }

    @Test("MacConditions reports critical thermal, low power mode, and battery")
    func macConditionsEvaluation() {
        #expect(MacConditions.evaluate(
            thermal: .nominal,
            lowPowerMode: false,
            onBattery: false,
            refreshRate: 120
        ).isEmpty)

        let critical = MacConditions.evaluate(
            thermal: .critical,
            lowPowerMode: true,
            onBattery: true,
            refreshRate: 60,
            language: .es
        )
        #expect(critical.contains { $0.id == "thermal" && $0.isWarning })
        #expect(critical.contains { $0.id == "low_power" && $0.isWarning })
        #expect(critical.contains { $0.id == "battery" })

        let criticalEN = MacConditions.evaluate(
            thermal: .critical,
            lowPowerMode: true,
            onBattery: true,
            refreshRate: 60,
            language: .en
        )
        #expect(criticalEN.first { $0.id == "thermal" }?.title == "Critical thermal throttling")
        #expect(criticalEN.first { $0.id == "low_power" }?.title == "Low Power Mode is enabled")
        #expect(criticalEN.first { $0.id == "battery" }?.title == "Running on battery")
    }

    // MARK: - OpenSourceNotices & TermsAndGuides

    @Test("OpenSourceNotices and TermsAndGuides expose all upstream credits and bilingual content")
    func noticesAndTerms() {
        let groupsEN = OpenSourceNotices.localizedGroups(language: .en)
        let groupsES = OpenSourceNotices.localizedGroups(language: .es)
        #expect(groupsEN.count == 7)
        #expect(groupsES.count == 7)

        let allNames = groupsES.flatMap(\.components).map(\.name)
        let allURLs = groupsES.flatMap(\.components).map(\.url.absoluteString)
        #expect(allNames.contains { $0.contains("WineHQ") })
        #expect(allNames.contains { $0.contains("MetalSharp-Wine") })
        #expect(allNames.contains { $0.contains("FEX-Emu/FEX") })
        #expect(allNames.contains { $0.contains("dttdrv/mullion") })
        #expect(allNames.contains { $0.contains("3Shain/dxmt") })
        #expect(allNames.contains { $0.contains("FlakeIdea/alloy") })
        #expect(allNames.contains { $0.contains("WineMetalGL") })
        #expect(allNames.contains { $0.contains("Wine Mono") })
        #expect(allNames.contains { $0.contains("AMD FidelityFX SDK headers") })
        #expect(allNames.contains { $0.contains("GnuTLS") })
        #expect(allNames.contains { $0.contains("FreeType") })
        #expect(allNames.contains { $0.contains("SDL2") })
        #expect(allNames.contains { $0.contains("llvm-mingw") })
        #expect(allNames.contains { $0.contains("LLVM") })
        #expect(allURLs.contains("https://github.com/JoseHuertasDev/blackwine"))
        #expect(allURLs.contains("https://github.com/JoseHuertasDev/MetalSharp-Wine"))
        #expect(allURLs.contains("https://github.com/JoseHuertasDev/mullion"))

        let mdES = OpenSourceNotices.localizedNoticeMarkdown(language: .es)
        let mdEN = OpenSourceNotices.localizedNoticeMarkdown(language: .en)
        #expect(mdES.contains("# Open-Source Notices & Attribution"))
        #expect(mdES.contains("GNU General Public License v3.0 or later"))
        #expect(mdES.contains("BLACKWINE_TELEMETRY_URL"))
        #expect(mdEN.contains("Zero proprietary Apple translation components"))

        #expect(SupportLinks.cafecitoURL.absoluteString == "https://cafecito.app/jhuertasdev")
        #expect(SupportLinks.githubSponsorsURL.absoluteString == "https://github.com/sponsors/JoseHuertasDev")
        #expect(SupportLinks.githubRepoURL.absoluteString == "https://github.com/JoseHuertasDev/blackwine")
        #expect(SupportLinks.sponsorsURL(from: nil) == nil)
        #expect(SupportLinks.sponsorsURL(from: "") == nil)
        #expect(SupportLinks.sponsorsURL(from: "http://github.com/sponsors/JoseHuertasDev") == nil)
        #expect(SupportLinks.sponsorsURL(from: "https://github.com/sponsors/JoseHuertasDev")?.host == "github.com")

        #expect(SupportLinks.isArgentinaRegion(locale: Locale(identifier: "es_AR")) == true)
        #expect(SupportLinks.isArgentinaRegion(locale: Locale(identifier: "en_AR")) == true)
        #expect(SupportLinks.isArgentinaRegion(locale: Locale(identifier: "en_US")) == false)
        #expect(SupportLinks.isArgentinaRegion(locale: Locale(identifier: "es_ES")) == false)

        #expect(SupportLinks.preferredPlatform(locale: Locale(identifier: "es_AR")) == .cafecito)
        #expect(SupportLinks.secondaryPlatform(locale: Locale(identifier: "es_AR")) == .githubSponsors)
        #expect(SupportLinks.preferredPlatform(locale: Locale(identifier: "en_US")) == .githubSponsors)
        #expect(SupportLinks.secondaryPlatform(locale: Locale(identifier: "en_US")) == .cafecito)

        #expect(TermsOfUse.currentVersion == 1)
        #expect(TermsOfUse.localizedSections(language: .es).count == 4)
        #expect(TermsOfUse.localizedSections(language: .en).count == 4)
        #expect(TermsOfUse.localizedSections(language: .en)[1].paragraphs.joined().contains("NEVER collected"))
        #expect(TermsOfUse.localizedSections(language: .es)[1].paragraphs.joined().contains("NUNCA se recopila"))
    }

    // MARK: - LogRedactor

    @Test("LogRedactor strips home paths, usernames, secrets, SteamID64, and external IPs while preserving loopback")
    func logRedactorSanitizesPII() {
        let sample = """
        Launching /Users/alice/Games/CyberGame/game.exe
        Save path C:\\users\\Alice\\AppData\\Local\\CyberGame\\save.dat
        Fallback unix users/alice/docs and Wine users/steamuser/temp
        Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.secretPayload.sig
        url=https://api.example.com/auth?token=tok_12345&password="my secret pass"&api_key=key_999&auth_code=445566&session_id=sess_abc
        passwd=hunter2 pwd=letmein secret=topsecret
        steamid=76561198012345678
        Connecting to 203.0.113.42:27015 and local proxy http://127.0.0.1:62828 bind 0.0.0.0
        """

        let redacted = LogRedactor.redact(sample, homePath: "/Users/alice", username: "alice")

        #expect(!redacted.contains("/Users/alice"))
        #expect(redacted.contains("~/Games/CyberGame/game.exe"))
        #expect(!redacted.localizedCaseInsensitiveContains("alice"))
        #expect(redacted.contains("users/<user>"))
        #expect(redacted.contains("users/steamuser/temp"))
        #expect(!redacted.contains("eyJhbGciOiJIUzI1NiJ9"))
        #expect(redacted.contains("Bearer <redacted>"))
        #expect(!redacted.contains("tok_12345"))
        #expect(!redacted.contains("my secret pass"))
        #expect(!redacted.contains("key_999"))
        #expect(!redacted.contains("445566"))
        #expect(!redacted.contains("sess_abc"))
        #expect(!redacted.contains("hunter2"))
        #expect(!redacted.contains("letmein"))
        #expect(!redacted.contains("topsecret"))
        #expect(!redacted.contains("76561198012345678"))
        #expect(redacted.contains("<steamid>"))
        #expect(!redacted.contains("203.0.113.42"))
        #expect(redacted.contains("<ip>:27015"))
        #expect(redacted.contains("127.0.0.1:62828"))
        #expect(redacted.contains("0.0.0.0"))
    }

    // MARK: - CrashAnalyzer

    @Test("An optional Qt SVG plugin does not turn a successful launcher exit into a DLL failure")
    func optionalQtPlugin() {
        let warning = #"0114:err:module:import_dll Library Qt5Svg.dll (which is needed by L"C:\\Program Files\\wwm\\Win32\\deploy\\imageformats\\qsvg.dll") not found"#
        let clean = CrashAnalyzer.analyze(logText: warning, launchState: .exited(code: 0))
        #expect(clean.outcome == .cleanExit)
        #expect(clean.redactedLogTail.contains("Qt5Svg.dll"))
        #expect(CrashAnalyzer.analyze(logText: warning, launchState: .exited(code: 53)).outcome == .missingDLL)
        let required = #"err:module:import_dll Library foo.dll (which is needed by L"C:\\game.exe") not found"#
        let failure = CrashAnalyzer.analyze(logText: warning + "\n" + required, launchState: .exited(code: 0))
        #expect(failure.outcome == .missingDLL)
        #expect(failure.missingModule == "foo.dll")
        let crash = CrashAnalyzer.analyze(logText: warning + "\nUnhandled exception 0xc0000005", launchState: .exited(code: 0))
        #expect(crash.outcome == .crash)
        let requiredQt = #"err:module:import_dll Library Qt5Svg.dll (which is needed by L"C:\\game.exe") not found"#
        #expect(CrashAnalyzer.analyze(logText: requiredQt, launchState: .exited(code: 0)).outcome == .missingDLL)
    }

    @Test("CrashAnalyzer classifies outcomes, extracts metadata, generates deterministic signatures, and redacts tail")
    func crashAnalyzerClassification() {
        let clean = CrashAnalyzer.analyze(
            logText: "[  1.00s] [blackwine] Iniciando game.exe\n[  5.00s] [blackwine] Cerrada normalmente",
            launchState: .exited(code: 0),
            language: .en
        )
        #expect(clean.outcome == .cleanExit)
        #expect(clean.signatureHash == nil)
        #expect(clean.title == "Session ended normally")

        let pageFaultA = CrashAnalyzer.analyze(
            logText: "[  2.10s] 0024:wine: Unhandled page fault on read access to 0x0000000000000010 at address 0x0000000140a21000 (thread 0024) (0xc0000005) /Users/alice/game",
            launchState: .exited(code: 5),
            homePath: "/Users/alice",
            username: "alice",
            language: .es
        )
        let pageFaultB = CrashAnalyzer.analyze(
            logText: "[ 99.45s] 0088:wine: Unhandled page fault on read access to 0x0000000000000020 at address 0x0000000140ffff00 (thread 0088) (0xc0000005) /Users/bob/game",
            launchState: .exited(code: 5),
            homePath: "/Users/bob",
            username: "bob",
            language: .en
        )
        #expect(pageFaultA.outcome == .crash)
        #expect(pageFaultA.exceptionCode == "0xc0000005")
        #expect(pageFaultA.signatureHash?.count == 16)
        #expect(pageFaultA.signatureHash == pageFaultB.signatureHash)
        #expect(!pageFaultA.redactedLogTail.contains("/Users/alice"))
        #expect(pageFaultA.redactedLogTail.contains("~/game"))
        #expect(pageFaultA.title == "La aplicación se cerró inesperadamente")
        #expect(pageFaultB.title == "The application crashed unexpectedly")

        let oom = CrashAnalyzer.analyze(
            logText: "err:d3d12:allocate E_OUTOFMEMORY out of video memory",
            launchState: .exited(code: 1)
        )
        #expect(oom.outcome == .outOfMemory)
        #expect(oom.signatureHash?.count == 16)

        let deviceLost = CrashAnalyzer.analyze(
            logText: "err:dxgi:present Failed with DXGI_ERROR_DEVICE_REMOVED",
            launchState: .exited(code: 1)
        )
        #expect(deviceLost.outcome == .deviceLost)
        #expect(deviceLost.exceptionCode == "DXGI_ERROR_DEVICE_REMOVED")

        let missingDLL = CrashAnalyzer.analyze(
            logText: #"0024:err:module:import_dll Library XINPUT1_3.dll (which is needed by L"C:\game.exe") not found"#,
            launchState: .exited(code: 53),
            language: .en
        )
        #expect(missingDLL.outcome == .missingDLL)
        #expect(missingDLL.missingModule == "XINPUT1_3.dll")
        #expect(missingDLL.title == "Missing library XINPUT1_3.dll")

        let antiCheat = CrashAnalyzer.analyze(
            logText: "Failed to load EasyAntiCheat_x64.dll",
            launchState: .exited(code: 1)
        )
        #expect(antiCheat.outcome == .antiCheat)

        let hang = CrashAnalyzer.analyze(
            logText: "0024:err:ntdll:RtlpWaitForCriticalSection wait timed out in thread 0024",
            launchState: .terminatedBySignal(9)
        )
        #expect(hang.outcome == .hang)

        let genericFail = CrashAnalyzer.analyze(
            logText: "unknown exit",
            launchState: .exited(code: 42),
            language: .en
        )
        #expect(genericFail.outcome == .failed)
        #expect(genericFail.detail == "Exited with code 42.")

        // Long logs truncate to 24,000 characters.
        let hugeLog = String(repeating: "A", count: 30_000)
        let truncated = CrashAnalyzer.analyze(logText: hugeLog, launchState: .exited(code: 0))
        #expect(truncated.redactedLogTail.count == 24_000)
    }

    // MARK: - SessionTelemetry & TelemetryClient

    @Test("MullionMetricsSnapshot and SessionTelemetryPayload roundtrip JSON and TelemetryClient stays no-op when unconfigured")
    func sessionTelemetryAndClientBehavior() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("bw-telemetry-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let metricsJSON = """
        {
          "frames_total": 3600,
          "fps_avg": 61.5,
          "fps_p1": 48.2,
          "frame_time_p95_ms": 21.4,
          "stutters_over_50ms": 3,
          "pso_compiles": 142,
          "metal_api": "metal4",
          "metalfx": true,
          "framegen": true,
          "width": 1920,
          "height": 1080
        }
        """
        let metricsURL = tmp.appendingPathComponent("metrics.json")
        try Data(metricsJSON.utf8).write(to: metricsURL)
        let metrics = try #require(MullionMetricsSnapshot.load(from: metricsURL))
        #expect(metrics.framesTotal == 3600)
        #expect(metrics.fpsAvg == 61.5)
        #expect(metrics.fpsP1 == 48.2)
        #expect(metrics.frameTimeP95Ms == 21.4)
        #expect(metrics.stuttersOver50Ms == 3)
        #expect(metrics.psoCompiles == 142)
        #expect(metrics.metalAPI == "metal4")
        #expect(metrics.metalFX == true)
        #expect(metrics.frameGen == true)
        #expect(metrics.width == 1920)
        #expect(metrics.height == 1080)

        let payload = SessionTelemetryPayload(
            sessionID: "sess-001",
            createdAt: "2026-12-17T22:00:00Z",
            build: .init(appVersion: "1.0.0", buildNumber: "1", wineCommit: "abc", fexCommit: "def", mullionCommit: "ghi"),
            hardware: .init(chip: "Apple M3 Max", ramGB: 36, macOSVersion: "27.2.1", displayHz: 120),
            app: .init(nameNormalized: "GravityMark", kind: "game", peArch: "x86-64", durationSec: 125.5),
            outcome: .init(status: SessionOutcomeKind.cleanExit.rawValue, exitCode: 0),
            perf: .init(
                fpsAvg: metrics.fpsAvg,
                fpsP1: metrics.fpsP1,
                frameTimeP95Ms: metrics.frameTimeP95Ms,
                stuttersOver50Ms: metrics.stuttersOver50Ms,
                framesTotal: metrics.framesTotal,
                psoCompiles: metrics.psoCompiles,
                peakRamMB: 2048,
                thermalPeak: "nominal",
                lowPowerMode: false,
                pluggedIn: true,
                profile: "maximum",
                metalAPI: metrics.metalAPI,
                metalFX: metrics.metalFX,
                frameGen: metrics.frameGen,
                width: metrics.width,
                height: metrics.height
            )
        )

        let encoded = try JSONEncoder().encode(payload)
        let decoded = try JSONDecoder().decode(SessionTelemetryPayload.self, from: encoded)
        #expect(decoded == payload)

        #expect(TelemetryClient.configuredEndpoint(environment: [:], infoDictionary: nil) == nil)
        #expect(TelemetryClient.configuredEndpoint(environment: ["BLACKWINE_TELEMETRY_URL": "http://example.com"], infoDictionary: nil) == nil)
        #if STEAM_LAB
        #expect(TelemetryClient.configuredEndpoint(environment: ["BLACKWINE_TELEMETRY_URL": "https://telemetry.blackwine.io"], infoDictionary: nil) == nil)
        #expect(TelemetryClient.configuredEndpoint(environment: ["BLACKWINE_TELEMETRY_URL": "http://127.0.0.1:9999"], infoDictionary: nil) == nil)
        #else
        #expect(TelemetryClient.configuredEndpoint(environment: ["BLACKWINE_TELEMETRY_URL": "https://telemetry.blackwine.io"], infoDictionary: nil)?.host == "telemetry.blackwine.io")
        #expect(TelemetryClient.configuredEndpoint(environment: ["BLACKWINE_TELEMETRY_URL": "http://127.0.0.1:9999"], infoDictionary: nil)?.port == 9999)
        #endif

        // When unconfigured (endpointURL == nil), TelemetryClient does not create queueDirectory or files.
        let unconfiguredQueue = tmp.appendingPathComponent("unconfigured-queue", isDirectory: true)
        let noopClient = TelemetryClient(queueDirectory: unconfiguredQueue, endpointURL: nil)
        await noopClient.enqueueAndFlush(payload)
        #expect(!FileManager.default.fileExists(atPath: unconfiguredQueue.path))

        // When configured against a local loopback server, enqueueAndFlush posts JSON and clears queue on 200.
        let server = try LoopbackHTTPServer { req in
            if req.path == "/v1/session" && req.method == "POST" {
                return .init(statusCode: 200, body: Data("{\"ok\":true}".utf8))
            }
            return .init(statusCode: 404, body: Data())
        }
        defer { server.stop() }

        let activeQueue = tmp.appendingPathComponent("active-queue", isDirectory: true)
        let activeClient = TelemetryClient(queueDirectory: activeQueue, endpointURL: server.baseURL)
        await activeClient.enqueueAndFlush(payload)

        #expect(server.requests.count == 1)
        #expect(server.requests.first?.path == "/v1/session")
        let posted = try JSONDecoder().decode(SessionTelemetryPayload.self, from: server.requests[0].body)
        #expect(posted.sessionID == "sess-001")
        let remaining = try FileManager.default.contentsOfDirectory(at: activeQueue, includingPropertiesForKeys: nil)
        #expect(remaining.isEmpty)

        // Test payload limit enforcement (<= 128 KB) and retry retention on HTTP 500.
        let failingServer = try LoopbackHTTPServer { _ in
            .init(statusCode: 500, body: Data())
        }
        defer { failingServer.stop() }

        let hugeTail = String(repeating: "Z", count: 160_000)
        let builtPayload = SessionTelemetryPayload.build(
            sessionID: "sess-large",
            app: WindowsApp(
                name: "  /tmp/My   Game  ",
                kind: .game,
                folder: tmp,
                executableRelativePath: "game.exe"
            ),
            peArch: "x86-64",
            durationSec: 42,
            launchState: .exited(code: 1),
            analysis: CrashAnalysis(
                outcome: .crash,
                title: "Crash",
                detail: "Detail",
                suggestion: "Hint",
                exceptionCode: "0xc0000005",
                missingModule: nil,
                signatureHash: "0123456789abcdef",
                redactedLogTail: hugeTail
            ),
            metrics: metrics,
            peakRamBytes: 1_073_741_824,
            thermalPeak: .serious,
            lowPowerMode: false,
            pluggedIn: true
        )
        #expect(builtPayload.app.nameNormalized == "My Game")
        #expect(builtPayload.perf.peakRamMB == 1024)
        #expect(builtPayload.perf.thermalPeak == "serious")

        let retryQueue = tmp.appendingPathComponent("retry-queue", isDirectory: true)
        let retryClient = TelemetryClient(queueDirectory: retryQueue, endpointURL: failingServer.baseURL)
        await retryClient.enqueueAndFlush(builtPayload)
        let queuedFiles = try FileManager.default.contentsOfDirectory(at: retryQueue, includingPropertiesForKeys: nil)
        #expect(queuedFiles.count == 1)
        let queuedSize = try Data(contentsOf: queuedFiles[0]).count
        #expect(queuedSize <= TelemetryClient.maxPayloadBytes)
    }

    // MARK: - RuntimeDownloader

    @Test("RuntimeDownloader decodes manifest, hashes files, installs tar.xz atomically, and rejects bad checksums")
    func runtimeDownloaderManifestInstallAndChecksum() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("bw-rt-dl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Build a synthetic runtime tree and pack it as .tar.xz.
        let stagingSource = tmp.appendingPathComponent("src-runtime", isDirectory: true)
        let wineExec = stagingSource.appendingPathComponent("wine.app/Contents/MacOS/wine")
        try FileManager.default.createDirectory(at: wineExec.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho wine-12.0\n".utf8).write(to: wineExec)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wineExec.path)

        let archiveURL = tmp.appendingPathComponent("blackwine-runtime-1.0.0-arm64.tar.xz")
        let tarProc = Process()
        tarProc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tarProc.arguments = ["-cJf", archiveURL.path, "-C", stagingSource.path, "."]
        try tarProc.run()
        tarProc.waitUntilExit()
        #expect(tarProc.terminationStatus == 0)

        let archiveData = try Data(contentsOf: archiveURL)
        let archiveSHA = try RuntimeDownloader.sha256(of: archiveURL)
        let expectedSHA = SHA256.hash(data: archiveData).map { String(format: "%02x", $0) }.joined()
        #expect(archiveSHA == expectedSHA)
        #expect(archiveSHA.count == 64)

        let manifestJSON = """
        {
          "schemaVersion": 1,
          "runtimes": [
            {
              "id": "blackwine-arm64",
              "version": "1.0.0",
              "name": "BlackWine Engine 1.0.0",
              "url": "https://example.com/runtime.tar.xz",
              "sha256": "\(archiveSHA)",
              "downloadBytes": \(archiveData.count),
              "installedBytes": 4096,
              "minimumMacOS": "27.0",
              "wineCommit": "ec6a99c1b7",
              "fexCommit": "c2e74d8290",
              "mullionCommit": "76d7604185"
            }
          ]
        }
        """

        let server = try LoopbackHTTPServer { req in
            switch req.path {
            case "/components.json":
                return .init(statusCode: 200, body: Data(manifestJSON.utf8))
            case "/runtime.tar.xz":
                return .init(statusCode: 200, body: archiveData)
            default:
                return .init(statusCode: 404, body: Data())
            }
        }
        defer { server.stop() }

        #expect(RuntimeDownloader.isTrustedURL(URL(string: "https://github.com/JoseHuertasDev/blackwine")!))
        #expect(RuntimeDownloader.isTrustedURL(URL(string: "http://127.0.0.1:8080/a")!))
        #expect(!RuntimeDownloader.isTrustedURL(URL(string: "http://example.com/a")!))

        let fetched = try await RuntimeDownloader.fetchManifest(
            from: server.baseURL.appendingPathComponent("components.json")
        )
        #expect(fetched.schemaVersion == 1)
        #expect(fetched.runtimes.count == 1)
        #expect(fetched.runtimes[0].version == "1.0.0")

        var pkg = fetched.runtimes[0]
        pkg.url = server.baseURL.appendingPathComponent("runtime.tar.xz")

        let installDir = tmp.appendingPathComponent("installed-runtime", isDirectory: true)
        let downloadsDir = tmp.appendingPathComponent("downloads", isDirectory: true)

        let macOS27 = OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
        let macOS15 = OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0)

        var threwIncompatibleOS = false
        do {
            _ = try await RuntimeDownloader.install(pkg, into: installDir, downloadsDir: downloadsDir, hostVersion: macOS15)
        } catch let error as UpdateError {
            if case .incompatibleMacOS(let required) = error {
                threwIncompatibleOS = (required == "27.0")
            }
        }
        #expect(threwIncompatibleOS)

        let installed = try await RuntimeDownloader.install(pkg, into: installDir, downloadsDir: downloadsDir, hostVersion: macOS27)
        #expect(installed == pkg)
        #expect(FileManager.default.isExecutableFile(atPath: installDir.appendingPathComponent("wine.app/Contents/MacOS/wine").path))
        let markerData = try Data(contentsOf: installDir.appendingPathComponent(".installed-package.json"))
        let markerPkg = try JSONDecoder().decode(RuntimePackageEntry.self, from: markerData)
        #expect(markerPkg == pkg)

        // Reject bad checksums without touching the existing installed runtime.
        var badPkg = pkg
        badPkg.sha256 = String(repeating: "0", count: 64)
        var threwBadChecksum = false
        do {
            _ = try await RuntimeDownloader.install(badPkg, into: installDir, downloadsDir: downloadsDir, hostVersion: macOS27)
        } catch let error as UpdateError {
            if case .checksumMismatch(let expected, let actual) = error {
                threwBadChecksum = (expected == badPkg.sha256 && actual == archiveSHA)
            }
        }
        #expect(threwBadChecksum)
        #expect(FileManager.default.isExecutableFile(atPath: installDir.appendingPathComponent("wine.app/Contents/MacOS/wine").path))

        // Verify nested wrapper directory containing bin/wine also installs cleanly.
        let nestedSrc = tmp.appendingPathComponent("nested-src/blackwine-runtime-1.0.1", isDirectory: true)
        let binWine = nestedSrc.appendingPathComponent("bin/wine")
        try FileManager.default.createDirectory(at: binWine.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho wine-12.1\n".utf8).write(to: binWine)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binWine.path)
        let nestedArchive = tmp.appendingPathComponent("nested.tar.xz")
        let nestedTar = Process()
        nestedTar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        nestedTar.arguments = ["-cJf", nestedArchive.path, "-C", tmp.appendingPathComponent("nested-src").path, "blackwine-runtime-1.0.1"]
        try nestedTar.run()
        nestedTar.waitUntilExit()
        #expect(nestedTar.terminationStatus == 0)

        let nestedData = try Data(contentsOf: nestedArchive)
        let nestedSHA = try RuntimeDownloader.sha256(of: nestedArchive)
        let nestedServer = try LoopbackHTTPServer { _ in
            .init(statusCode: 200, body: nestedData)
        }
        defer { nestedServer.stop() }
        var nestedPkg = pkg
        nestedPkg.version = "1.0.1"
        nestedPkg.url = nestedServer.baseURL.appendingPathComponent("nested.tar.xz")
        nestedPkg.sha256 = nestedSHA
        _ = try await RuntimeDownloader.install(nestedPkg, into: installDir, downloadsDir: downloadsDir, hostVersion: macOS27)
        #expect(FileManager.default.isExecutableFile(atPath: installDir.appendingPathComponent("bin/wine").path))
    }

    // MARK: - AppUpdater

    @Test("AppUpdater compares semver, gates minimumSystemVersion, fetches feed, and prepares verified zip bundles")
    func appUpdaterSemverGatingAndPrepare() async throws {
        #expect(AppUpdater.isNewer("1.0.1", than: "1.0.0"))
        #expect(AppUpdater.isNewer("1.2", than: "1.1.9"))
        #expect(AppUpdater.isNewer("v2.0.0", than: "1.9.9"))
        #expect(AppUpdater.isNewer("1.0.0", than: "1.0.0-rc.1"))
        #expect(!AppUpdater.isNewer("1.0.0-beta.1", than: "1.0.0"))
        #expect(!AppUpdater.isNewer("1.0.0", than: "1.0.0"))
        #expect(!AppUpdater.isNewer("0.9.9", than: "1.0.0"))

        let release27 = AppUpdateRelease(
            version: "1.1.0",
            build: "42",
            url: URL(string: "https://example.com/BlackWine-1.1.0.zip")!,
            sha256: String(repeating: "a", count: 64),
            size: 1024,
            notes: "Release notes",
            minimumSystemVersion: "27.0"
        )
        #expect(AppUpdater.evaluate(
            release: release27,
            currentVersion: "1.1.0",
            systemVersion: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)
        ) == .upToDate("1.1.0"))
        #expect(AppUpdater.evaluate(
            release: release27,
            currentVersion: "1.0.0",
            systemVersion: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)
        ) == .available(release27))

        let release28 = AppUpdateRelease(
            version: "1.2.0",
            build: "50",
            url: URL(string: "https://example.com/BlackWine-1.2.0.zip")!,
            sha256: String(repeating: "a", count: 64),
            size: 1024,
            notes: "Needs macOS 28",
            minimumSystemVersion: "28.0"
        )
        #expect(AppUpdater.evaluate(
            release: release28,
            currentVersion: "1.0.0",
            systemVersion: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 1)
        ) == .needsNewerMacOS(release28))

        // Build a synthetic BlackWine.app bundle and zip it with ditto.
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("bw-app-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        func makeAppZip(bundleID: String, version: String, name: String) throws -> URL {
            let bundleDir = tmp.appendingPathComponent("\(name)/BlackWine.app", isDirectory: true)
            let contents = bundleDir.appendingPathComponent("Contents", isDirectory: true)
            let macOSDir = contents.appendingPathComponent("MacOS", isDirectory: true)
            try FileManager.default.createDirectory(at: macOSDir, withIntermediateDirectories: true)
            try Data("#!/bin/sh\n".utf8).write(to: macOSDir.appendingPathComponent("BlackWine"))
            let plist: [String: Any] = [
                "CFBundleIdentifier": bundleID,
                "CFBundleShortVersionString": version,
                "CFBundleExecutable": "BlackWine",
            ]
            let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try plistData.write(to: contents.appendingPathComponent("Info.plist"))

            let zipURL = tmp.appendingPathComponent("\(name).zip")
            let ditto = Process()
            ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            ditto.arguments = ["-c", "-k", "--keepParent", bundleDir.path, zipURL.path]
            try ditto.run()
            ditto.waitUntilExit()
            #expect(ditto.terminationStatus == 0)
            return zipURL
        }

        let validZip = try makeAppZip(bundleID: "io.blackwine.app", version: "1.1.0", name: "valid")
        let validSHA = try RuntimeDownloader.sha256(of: validZip)
        let validRelease = AppUpdateRelease(
            version: "1.1.0",
            build: "42",
            url: URL(string: "https://example.com/BlackWine-1.1.0.zip")!,
            sha256: validSHA,
            size: 1024,
            notes: "Bug fixes",
            minimumSystemVersion: "27.0"
        )
        let preparedApp = try AppUpdater.prepareUpdate(zipURL: validZip, release: validRelease, currentVersion: "1.0.0")
        defer { try? FileManager.default.removeItem(at: preparedApp.deletingLastPathComponent()) }
        #expect(preparedApp.lastPathComponent == "BlackWine.app")
        #expect(FileManager.default.fileExists(atPath: preparedApp.appendingPathComponent("Contents/Info.plist").path))

        // Check feed fetch via AppUpdater.check.
        let feedJSON = try JSONEncoder().encode(validRelease)
        let feedServer = try LoopbackHTTPServer { _ in
            .init(statusCode: 200, body: feedJSON)
        }
        defer { feedServer.stop() }
        let checkResult = try await AppUpdater.check(
            currentVersion: "1.0.0",
            feedURL: feedServer.baseURL.appendingPathComponent("latest.json"),
            systemVersion: OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
        )
        #expect(checkResult == .available(validRelease))

        let checkOldOS = try await AppUpdater.check(
            currentVersion: "1.0.0",
            feedURL: feedServer.baseURL.appendingPathComponent("latest.json"),
            systemVersion: OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0)
        )
        #expect(checkOldOS == .needsNewerMacOS(validRelease))

        // Reject wrong bundle ID.
        let wrongIDZip = try makeAppZip(bundleID: "com.evil.spoof", version: "1.1.0", name: "wrongid")
        let wrongIDRelease = AppUpdateRelease(
            version: "1.1.0",
            build: "42",
            url: URL(string: "https://example.com/BlackWine-1.1.0.zip")!,
            sha256: try RuntimeDownloader.sha256(of: wrongIDZip),
            size: 1024,
            notes: "Spoof",
            minimumSystemVersion: "27.0"
        )
        var rejectedWrongID = false
        do {
            _ = try AppUpdater.prepareUpdate(zipURL: wrongIDZip, release: wrongIDRelease, currentVersion: "1.0.0")
        } catch let err as UpdateError {
            if case .invalidPackage = err { rejectedWrongID = true }
        }
        #expect(rejectedWrongID)
    }
}

// MARK: - Minimal POSIX 127.0.0.1 HTTP Test Server

private final class LoopbackHTTPServer: @unchecked Sendable {
    struct Request: Sendable {
        let method: String
        let path: String
        let body: Data
    }

    struct Response: Sendable {
        let statusCode: Int
        let body: Data
    }

    let port: UInt16
    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }

    private let lock = NSLock()
    private var _requests: [Request] = []
    var requests: [Request] { lock.withLock { _requests } }

    private let listenFD: Int32
    private let handler: @Sendable (Request) -> Response
    private var stopped = false

    init(handler: @escaping @Sendable (Request) -> Response) throws {
        self.handler = handler

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0, listen(fd, 16) == 0 else {
            close(fd)
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }

        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRes = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(fd, sa, &addrLen)
            }
        }
        guard nameRes == 0 else {
            close(fd)
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }

        self.listenFD = fd
        self.port = UInt16(bigEndian: boundAddr.sin_port)

        Thread.detachNewThread { [weak self] in
            self?.acceptLoop()
        }
    }

    func stop() {
        let alreadyStopped = lock.withLock { () -> Bool in
            if stopped { return true }
            stopped = true
            return false
        }
        if !alreadyStopped {
            close(listenFD)
        }
    }

    deinit {
        stop()
    }

    private func acceptLoop() {
        while !lock.withLock({ stopped }) {
            var clientAddr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    accept(listenFD, sa, &len)
                }
            }
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }
            handleClient(clientFD)
        }
    }

    private func handleClient(_ clientFD: Int32) {
        defer { close(clientFD) }
        var raw = Data()
        var buf = [UInt8](repeating: 0, count: 16_384)
        var headerEnd: Data.Index?
        var expectedBodyLength = 0

        while true {
            let n = recv(clientFD, &buf, buf.count, 0)
            if n <= 0 { break }
            raw.append(contentsOf: buf[..<n])

            if headerEnd == nil, let sep = raw.range(of: Data("\r\n\r\n".utf8)) {
                headerEnd = sep.upperBound
                let headerStr = String(decoding: raw[..<sep.lowerBound], as: UTF8.self)
                for line in headerStr.split(separator: "\r\n") {
                    if line.lowercased().hasPrefix("content-length:"),
                       let val = Int(line.split(separator: ":", maxSplits: 1)[1].trimmingCharacters(in: .whitespaces)) {
                        expectedBodyLength = val
                    }
                }
            }
            if let end = headerEnd, raw.count - end >= expectedBodyLength {
                break
            }
        }

        guard let end = headerEnd else { return }
        let headerStr = String(decoding: raw[..<end], as: UTF8.self)
        let firstLine = headerStr.split(separator: "\r\n").first.map(String.init) ?? ""
        let parts = firstLine.split(separator: " ")
        let method = parts.count > 0 ? String(parts[0]) : "GET"
        let path = parts.count > 1 ? String(parts[1]) : "/"
        let body = Data(raw[end..<min(raw.count, end + expectedBodyLength)])

        let request = Request(method: method, path: path, body: body)
        lock.withLock { _requests.append(request) }
        let response = handler(request)

        let head = "HTTP/1.1 \(response.statusCode) OK\r\nContent-Length: \(response.body.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(head.utf8)
        payload.append(response.body)
        _ = payload.withUnsafeBytes { ptr in
            send(clientFD, ptr.baseAddress, ptr.count, 0)
        }
    }
}
