// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

public struct MullionMetricsSnapshot: Codable, Equatable, Sendable {
    public var framesTotal: UInt64
    public var fpsAvg: Double
    public var fpsP1: Double
    public var frameTimeP95Ms: Double
    public var stuttersOver50Ms: UInt64
    public var psoCompiles: UInt64
    public var metalAPI: String
    public var metalFX: Bool
    public var frameGen: Bool
    public var width: Int
    public var height: Int

    public enum CodingKeys: String, CodingKey {
        case framesTotal = "frames_total"
        case fpsAvg = "fps_avg"
        case fpsP1 = "fps_p1"
        case frameTimeP95Ms = "frame_time_p95_ms"
        case stuttersOver50Ms = "stutters_over_50ms"
        case psoCompiles = "pso_compiles"
        case metalAPI = "metal_api"
        case metalFX = "metalfx"
        case frameGen = "framegen"
        case width
        case height
    }

    public init(
        framesTotal: UInt64,
        fpsAvg: Double,
        fpsP1: Double,
        frameTimeP95Ms: Double,
        stuttersOver50Ms: UInt64,
        psoCompiles: UInt64,
        metalAPI: String,
        metalFX: Bool,
        frameGen: Bool,
        width: Int,
        height: Int
    ) {
        self.framesTotal = framesTotal
        self.fpsAvg = fpsAvg
        self.fpsP1 = fpsP1
        self.frameTimeP95Ms = frameTimeP95Ms
        self.stuttersOver50Ms = stuttersOver50Ms
        self.psoCompiles = psoCompiles
        self.metalAPI = metalAPI
        self.metalFX = metalFX
        self.frameGen = frameGen
        self.width = width
        self.height = height
    }

    public static func load(from url: URL) -> MullionMetricsSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(MullionMetricsSnapshot.self, from: data)
    }
}

public enum PrefixResourceSampler {
    public static func currentResidentBytes(inPrefix prefixPath: String) -> UInt64 {
        currentResidentBytes(for: PrefixProcessInspector.processes(inPrefix: prefixPath))
    }

    public static func currentResidentBytes(for processes: [WinePrefixProcess]) -> UInt64 {
        currentResidentBytes(forPIDs: processes.lazy.map(\.pid))
    }

    public static func currentResidentBytes<S: Sequence>(forPIDs pids: S) -> UInt64 where S.Element == Int32 {
        let expectedSize = Int32(MemoryLayout<proc_taskinfo>.size)
        var total: UInt64 = 0
        for pid in pids where pid > 0 {
            var info = proc_taskinfo()
            let result = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, expectedSize)
            if result == expectedSize {
                total &+= info.pti_resident_size
            }
        }
        return total
    }
}

public struct SessionTelemetryPayload: Codable, Equatable, Sendable {
    public struct BuildInfo: Codable, Equatable, Sendable {
        public var appVersion: String
        public var buildNumber: String
        public var wineCommit: String
        public var fexCommit: String
        public var mullionCommit: String

        public init(
            appVersion: String,
            buildNumber: String,
            wineCommit: String,
            fexCommit: String,
            mullionCommit: String
        ) {
            self.appVersion = appVersion
            self.buildNumber = buildNumber
            self.wineCommit = wineCommit
            self.fexCommit = fexCommit
            self.mullionCommit = mullionCommit
        }

        public static func current(
            infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
            environment: [String: String] = ProcessInfo.processInfo.environment,
            wineCommit: String? = nil,
            fexCommit: String? = nil,
            mullionCommit: String? = nil
        ) -> BuildInfo {
            let appVersion = (infoDictionary?["CFBundleShortVersionString"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let buildNumber = (infoDictionary?["CFBundleVersion"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)

            func resolve(_ explicit: String?, envKey: String, plistKey: String) -> String {
                if let explicit, !explicit.isEmpty { return explicit }
                if let env = environment[envKey]?.trimmingCharacters(in: .whitespacesAndNewlines), !env.isEmpty {
                    return env
                }
                if let plist = (infoDictionary?[plistKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !plist.isEmpty {
                    return plist
                }
                return "unknown"
            }

            return BuildInfo(
                appVersion: (appVersion?.isEmpty == false) ? appVersion! : "dev",
                buildNumber: (buildNumber?.isEmpty == false) ? buildNumber! : "0",
                wineCommit: resolve(wineCommit, envKey: "BLACKWINE_WINE_COMMIT", plistKey: "BlackWineWineCommit"),
                fexCommit: resolve(fexCommit, envKey: "BLACKWINE_FEX_COMMIT", plistKey: "BlackWineFEXCommit"),
                mullionCommit: resolve(mullionCommit, envKey: "BLACKWINE_MULLION_COMMIT", plistKey: "BlackWineMullionCommit")
            )
        }
    }

    public struct HardwareInfo: Codable, Equatable, Sendable {
        public var chip: String
        public var ramGB: Int
        public var macOSVersion: String
        public var displayHz: Int

        public init(chip: String, ramGB: Int, macOSVersion: String, displayHz: Int) {
            self.chip = chip
            self.ramGB = ramGB
            self.macOSVersion = macOSVersion
            self.displayHz = displayHz
        }

        public static func current(
            report: SystemCheckReport = SystemRequirements.current(),
            displayHz: Int = MacConditions.currentRefreshRate()
        ) -> HardwareInfo {
            HardwareInfo(
                chip: report.chipName,
                ramGB: report.ramGB,
                macOSVersion: report.macOSVersion,
                displayHz: displayHz
            )
        }
    }

    public struct AppInfo: Codable, Equatable, Sendable {
        public var nameNormalized: String
        public var kind: String
        public var peArch: String
        public var durationSec: Double

        public init(nameNormalized: String, kind: String, peArch: String, durationSec: Double) {
            self.nameNormalized = nameNormalized
            self.kind = kind
            self.peArch = peArch
            self.durationSec = durationSec
        }
    }

    public struct OutcomeInfo: Codable, Equatable, Sendable {
        public var status: String
        public var exitCode: Int32?
        public var signal: Int32?
        public var exceptionCode: String?
        public var missingModule: String?
        public var crashSignature: String?
        public var redactedLogTail: String

        public init(
            status: String,
            exitCode: Int32? = nil,
            signal: Int32? = nil,
            exceptionCode: String? = nil,
            missingModule: String? = nil,
            crashSignature: String? = nil,
            redactedLogTail: String = ""
        ) {
            self.status = status
            self.exitCode = exitCode
            self.signal = signal
            self.exceptionCode = exceptionCode
            self.missingModule = missingModule
            self.crashSignature = crashSignature
            self.redactedLogTail = redactedLogTail
        }
    }

    public struct PerfInfo: Codable, Equatable, Sendable {
        public var fpsAvg: Double?
        public var fpsP1: Double?
        public var frameTimeP95Ms: Double?
        public var stuttersOver50Ms: UInt64?
        public var framesTotal: UInt64?
        public var psoCompiles: UInt64?
        public var peakRamMB: Int
        public var thermalPeak: String
        public var lowPowerMode: Bool
        public var pluggedIn: Bool
        public var profile: String
        public var metalAPI: String?
        public var metalFX: Bool?
        public var frameGen: Bool?
        public var width: Int?
        public var height: Int?

        public init(
            fpsAvg: Double? = nil,
            fpsP1: Double? = nil,
            frameTimeP95Ms: Double? = nil,
            stuttersOver50Ms: UInt64? = nil,
            framesTotal: UInt64? = nil,
            psoCompiles: UInt64? = nil,
            peakRamMB: Int,
            thermalPeak: String,
            lowPowerMode: Bool,
            pluggedIn: Bool,
            profile: String,
            metalAPI: String? = nil,
            metalFX: Bool? = nil,
            frameGen: Bool? = nil,
            width: Int? = nil,
            height: Int? = nil
        ) {
            self.fpsAvg = fpsAvg
            self.fpsP1 = fpsP1
            self.frameTimeP95Ms = frameTimeP95Ms
            self.stuttersOver50Ms = stuttersOver50Ms
            self.framesTotal = framesTotal
            self.psoCompiles = psoCompiles
            self.peakRamMB = peakRamMB
            self.thermalPeak = thermalPeak
            self.lowPowerMode = lowPowerMode
            self.pluggedIn = pluggedIn
            self.profile = profile
            self.metalAPI = metalAPI
            self.metalFX = metalFX
            self.frameGen = frameGen
            self.width = width
            self.height = height
        }
    }

    public var schemaVersion: Int
    public var sessionID: String
    public var createdAt: String
    public var build: BuildInfo
    public var hardware: HardwareInfo
    public var app: AppInfo
    public var outcome: OutcomeInfo
    public var perf: PerfInfo

    public init(
        schemaVersion: Int = 1,
        sessionID: String = UUID().uuidString,
        createdAt: String = SessionTelemetryPayload.iso8601Now(),
        build: BuildInfo,
        hardware: HardwareInfo,
        app: AppInfo,
        outcome: OutcomeInfo,
        perf: PerfInfo
    ) {
        self.schemaVersion = schemaVersion
        self.sessionID = sessionID
        self.createdAt = createdAt
        self.build = build
        self.hardware = hardware
        self.app = app
        self.outcome = outcome
        self.perf = perf
    }

    public static func iso8601Now() -> String {
        ISO8601DateFormatter().string(from: Date())
    }

    public static func normalizeAppName(_ rawName: String) -> String {
        let base = URL(fileURLWithPath: rawName).lastPathComponent
        let collapsed = base
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let trimmed = collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "unknown" }
        return String(trimmed.prefix(120))
    }

    public static func thermalStateName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    public static func build(
        sessionID: String = UUID().uuidString,
        app: WindowsApp,
        peArch: String,
        durationSec: Double,
        launchState: LaunchState,
        analysis: CrashAnalysis,
        metrics: MullionMetricsSnapshot?,
        peakRamBytes: UInt64,
        thermalPeak: ProcessInfo.ThermalState,
        lowPowerMode: Bool,
        pluggedIn: Bool,
        build: BuildInfo = .current(),
        hardware: HardwareInfo = .current()
    ) -> SessionTelemetryPayload {
        let exitCode: Int32?
        let signal: Int32?
        switch launchState {
        case .exited(let code):
            exitCode = code
            signal = nil
        case .terminatedBySignal(let sig):
            exitCode = nil
            signal = sig
        case .idle, .running, .failed:
            exitCode = nil
            signal = nil
        }

        let peakRamMB = Int((Double(peakRamBytes) / (1024.0 * 1024.0)).rounded())

        return SessionTelemetryPayload(
            schemaVersion: 1,
            sessionID: sessionID,
            createdAt: iso8601Now(),
            build: build,
            hardware: hardware,
            app: AppInfo(
                nameNormalized: normalizeAppName(app.name),
                kind: app.kind.rawValue,
                peArch: peArch,
                durationSec: max(0, durationSec)
            ),
            outcome: OutcomeInfo(
                status: analysis.outcome.rawValue,
                exitCode: exitCode,
                signal: signal,
                exceptionCode: analysis.exceptionCode,
                missingModule: analysis.missingModule,
                crashSignature: analysis.signatureHash,
                redactedLogTail: analysis.redactedLogTail
            ),
            perf: PerfInfo(
                fpsAvg: metrics?.fpsAvg,
                fpsP1: metrics?.fpsP1,
                frameTimeP95Ms: metrics?.frameTimeP95Ms,
                stuttersOver50Ms: metrics?.stuttersOver50Ms,
                framesTotal: metrics?.framesTotal,
                psoCompiles: metrics?.psoCompiles,
                peakRamMB: max(0, peakRamMB),
                thermalPeak: thermalStateName(thermalPeak),
                lowPowerMode: lowPowerMode,
                pluggedIn: pluggedIn,
                profile: app.graphics.profile.rawValue,
                metalAPI: metrics?.metalAPI,
                metalFX: metrics?.metalFX,
                frameGen: metrics?.frameGen,
                width: metrics?.width,
                height: metrics?.height
            )
        )
    }
}

public actor TelemetryClient {
    public static let maxPayloadBytes = 128 * 1024

    public let queueDirectory: URL
    public let endpointURL: URL?
    private let session: URLSession

    public init(
        queueDirectory: URL = AppSettings.supportDirectory.appendingPathComponent("TelemetryQueue", isDirectory: true),
        endpointURL: URL? = TelemetryClient.configuredEndpoint(),
        session: URLSession = .shared
    ) {
        self.queueDirectory = queueDirectory
        self.endpointURL = endpointURL
        self.session = session
    }

    public static func configuredEndpoint(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary
    ) -> URL? {
        #if STEAM_LAB
        return nil
        #else
        let raw = environment["BLACKWINE_TELEMETRY_URL"] ?? (infoDictionary?["BlackWineTelemetryURL"] as? String)
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else {
            return nil
        }
        guard RuntimeDownloader.isTrustedURL(url) else {
            return nil
        }
        return url
        #endif
    }

    public func enqueueAndFlush(_ payload: SessionTelemetryPayload) async {
        guard endpointURL != nil else { return }

        guard let data = encodeFittingLimit(payload) else { return }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: queueDirectory, withIntermediateDirectories: true)
            let safeID = payload.sessionID
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "..", with: "_")
            let fileName = safeID.isEmpty ? UUID().uuidString : safeID
            let fileURL = queueDirectory.appendingPathComponent("\(fileName).json")
            try data.write(to: fileURL, options: .atomic)
        } catch {
            return
        }

        await flushPending()
    }

    public func flushPending(maxAgeDays: Int = 7, maxQueued: Int = 50) async {
        guard let endpointURL else { return }
        let fm = FileManager.default
        guard fm.fileExists(atPath: queueDirectory.path) else { return }

        let keys: [URLResourceKey] = [.contentModificationDateKey, .creationDateKey]
        guard let entries = try? fm.contentsOfDirectory(
            at: queueDirectory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        let jsonFiles = entries.filter { $0.pathExtension.lowercased() == "json" }
        guard !jsonFiles.isEmpty else { return }

        let cutoff = Date().addingTimeInterval(-TimeInterval(max(1, maxAgeDays)) * 86_400)
        var validFiles: [(url: URL, date: Date)] = []

        for fileURL in jsonFiles {
            let values = try? fileURL.resourceValues(forKeys: Set(keys))
            let date = values?.contentModificationDate ?? values?.creationDate ?? Date()
            if date < cutoff {
                try? fm.removeItem(at: fileURL)
            } else {
                validFiles.append((fileURL, date))
            }
        }

        // Keep newest `maxQueued` entries, prune oldest overflow.
        validFiles.sort { $0.date > $1.date }
        if validFiles.count > max(1, maxQueued) {
            for overflow in validFiles[max(1, maxQueued)...] {
                try? fm.removeItem(at: overflow.url)
            }
            validFiles = Array(validFiles.prefix(max(1, maxQueued)))
        }

        let postURL = endpointURL.appendingPathComponent("v1/session")
        for item in validFiles.reversed() {
            guard let body = try? Data(contentsOf: item.url),
                  !body.isEmpty,
                  body.count <= Self.maxPayloadBytes else {
                try? fm.removeItem(at: item.url)
                continue
            }

            var request = URLRequest(url: postURL)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = 10
            request.httpBody = body

            do {
                let (_, response) = try await session.data(for: request)
                if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                    try? fm.removeItem(at: item.url)
                }
            } catch {
                // Keep queued on transient network failures.
                continue
            }
        }
    }

    private func encodeFittingLimit(_ payload: SessionTelemetryPayload) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard var data = try? encoder.encode(payload) else { return nil }
        if data.count <= Self.maxPayloadBytes {
            return data
        }

        var trimmed = payload
        let excess = data.count - Self.maxPayloadBytes
        let currentCount = trimmed.outcome.redactedLogTail.utf8.count
        let targetByteBudget = max(0, currentCount - excess - 128)
        trimmed.outcome.redactedLogTail = String(trimmed.outcome.redactedLogTail.suffix(targetByteBudget))

        data = (try? encoder.encode(trimmed)) ?? Data()
        if data.count <= Self.maxPayloadBytes {
            return data
        }

        trimmed.outcome.redactedLogTail = ""
        data = (try? encoder.encode(trimmed)) ?? Data()
        return data.count <= Self.maxPayloadBytes ? data : nil
    }
}
