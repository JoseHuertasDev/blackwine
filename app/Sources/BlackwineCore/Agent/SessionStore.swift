// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

public enum SessionOrigin: String, Codable, CaseIterable, Sendable {
    case gui
    case hostShortcut = "host-shortcut"
    case cli
    case steam
}

public enum SessionRecordStatus: String, Codable, CaseIterable, Sendable {
    case running
    case exited
    case signal
    case failed
    case unknownExit = "unknown_exit"
}

public enum SessionVerdict: String, Codable, CaseIterable, Sendable {
    case works
    case crashed
    case visual
    case stutters
    case incomplete
}

public struct SessionAnnotation: Codable, Equatable, Sendable {
    public var id: String
    public var verdict: SessionVerdict?
    public var note: String
    public var tags: [String]
    public var author: String?
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        verdict: SessionVerdict? = nil,
        note: String = "",
        tags: [String] = [],
        author: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.verdict = verdict
        self.note = note
        self.tags = tags
        self.author = author
        self.createdAt = createdAt
    }
}

public struct SessionRuntimeSnapshot: Codable, Equatable, Sendable {
    public var rootPath: String
    public var source: String
    public var wineVersion: String?
    public var architectures: [String]
    public var wineCommit: String
    public var fexCommit: String
    public var mullionCommit: String
    public var alloyCommit: String
    public var hasFEXArm64EC: Bool
    public var hasFEXWoW64: Bool
    public var hasDXMTD3D12: Bool
    public var hasMetal4: Bool
    public var hasAlloyFrameGen: Bool
    public var hasMSync: Bool

    public static func from(runtime: WineRuntime) -> SessionRuntimeSnapshot {
        let prov = BlackwineArchitecture.resolveProvenance(runtime: runtime)
        return SessionRuntimeSnapshot(
            rootPath: runtime.root.path,
            source: runtime.source.rawValue,
            wineVersion: runtime.version,
            architectures: runtime.architectures.map(\.rawValue),
            wineCommit: prov.wineCommit,
            fexCommit: prov.fexCommit,
            mullionCommit: prov.mullionCommit,
            alloyCommit: prov.alloyCommit,
            hasFEXArm64EC: runtime.hasFEXArm64EC,
            hasFEXWoW64: runtime.hasFEXWoW64,
            hasDXMTD3D12: runtime.hasDXMTD3D12,
            hasMetal4: runtime.hasMetal4,
            hasAlloyFrameGen: runtime.hasAlloyFrameGen,
            hasMSync: runtime.hasMSync
        )
    }
}

public struct SessionHostSnapshot: Codable, Equatable, Sendable {
    public var chip: String
    public var siliconGeneration: String
    public var ramGB: Int
    public var macOSVersion: String
    public var displayHz: Int

    public static func current() -> SessionHostSnapshot {
        let report = SystemRequirements.current()
        return SessionHostSnapshot(
            chip: report.chipName,
            siliconGeneration: AppleSiliconGeneration.current.rawValue,
            ramGB: report.ramGB,
            macOSVersion: report.macOSVersion,
            displayHz: MacConditions.currentRefreshRate()
        )
    }
}

public struct SessionLaunchSnapshot: Codable, Equatable, Sendable {
    public var executable: String
    public var arguments: [String]
    public var workingDirectory: String?
    public var environment: [String: String]
    public var graphics: GraphicsSettings
    public var logLevel: String
    public var notes: [String]

    public init(
        command: LaunchCommand,
        graphics: GraphicsSettings,
        logLevel: LogLevel
    ) {
        self.executable = command.executable.path
        self.arguments = command.arguments
        self.workingDirectory = command.workingDirectory?.path
        self.environment = command.environment
        self.graphics = graphics
        self.logLevel = logLevel.rawValue
        self.notes = command.notes
    }
}

public struct SessionArtifactPaths: Codable, Equatable, Sendable {
    public var sessionDirectory: String
    public var logPath: String
    public var metricsPath: String
    public var samplesPath: String

    public init(sessionDirectory: String, logPath: String, metricsPath: String, samplesPath: String) {
        self.sessionDirectory = sessionDirectory
        self.logPath = logPath
        self.metricsPath = metricsPath
        self.samplesPath = samplesPath
    }
}

/// Auxiliary factual pattern extractions from logs/exit status.
/// Always stored alongside (never replacing) the raw log file and full launch context.
public struct SessionRawSignals: Codable, Equatable, Sendable {
    public var outcomeCategory: String
    public var exceptionCode: String?
    public var missingModule: String?
    public var crashSignature: String?

    public init(
        outcomeCategory: String,
        exceptionCode: String? = nil,
        missingModule: String? = nil,
        crashSignature: String? = nil
    ) {
        self.outcomeCategory = outcomeCategory
        self.exceptionCode = exceptionCode
        self.missingModule = missingModule
        self.crashSignature = crashSignature
    }
}

public struct SessionSample: Codable, Equatable, Sendable {
    public var timestamp: Date
    public var elapsedSec: Double
    public var residentBytes: UInt64
    public var thermalState: String
    public var lowPowerMode: Bool
    public var onBattery: Bool
    public var processCount: Int
    public var interactiveProcesses: [String]

    public init(
        timestamp: Date = Date(),
        elapsedSec: Double,
        residentBytes: UInt64,
        thermalState: String,
        lowPowerMode: Bool,
        onBattery: Bool,
        processCount: Int,
        interactiveProcesses: [String]
    ) {
        self.timestamp = timestamp
        self.elapsedSec = elapsedSec
        self.residentBytes = residentBytes
        self.thermalState = thermalState
        self.lowPowerMode = lowPowerMode
        self.onBattery = onBattery
        self.processCount = processCount
        self.interactiveProcesses = interactiveProcesses
    }
}

public struct SessionRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: String { sessionID }
    public var schemaVersion: Int
    public var sessionID: String
    public var origin: SessionOrigin
    public var appID: UUID?
    public var appName: String
    public var appKind: String
    public var executablePath: String
    public var peArch: String?
    public var prefixID: UUID?
    public var prefixName: String?
    public var prefixPath: String
    public var startedAt: Date
    public var endedAt: Date?
    public var durationSec: Double?
    public var status: SessionRecordStatus
    public var pid: Int32?
    public var pidStartMicros: UInt64?
    public var supervisorPID: Int32?
    public var exitCode: Int32?
    public var signal: Int32?
    public var stopRequested: Bool
    public var failureMessage: String?
    public var peakRamBytes: UInt64?
    public var thermalPeak: String?
    public var lowPowerMode: Bool?
    public var onBattery: Bool?
    public var runtime: SessionRuntimeSnapshot
    public var host: SessionHostSnapshot
    public var launch: SessionLaunchSnapshot
    public var paths: SessionArtifactPaths
    public var metrics: MullionMetricsSnapshot?
    public var signals: SessionRawSignals?
    public var annotations: [SessionAnnotation]

    /// A historical PID can be reused. Older records without a launch identity are not safe to signal.
    public var verifiedRunningPID: Int32? {
        guard status == .running, let pid, pid > 1, let pidStartMicros,
              SteamGameTarget.birth(pid) == pidStartMicros else { return nil }
        return pid
    }

    public func redacted(homePath: String = LogRedactor.homePath, username: String = NSUserName()) -> SessionRecord {
        func clean(_ s: String) -> String {
            LogRedactor.redact(s, homePath: homePath, username: username)
        }
        var copy = self
        copy.appName = clean(copy.appName)
        copy.prefixName = copy.prefixName.map(clean)
        copy.failureMessage = copy.failureMessage.map(clean)
        if let module = copy.signals?.missingModule { copy.signals?.missingModule = clean(module) }
        copy.executablePath = clean(copy.executablePath)
        copy.prefixPath = clean(copy.prefixPath)
        copy.runtime.rootPath = clean(copy.runtime.rootPath)
        copy.launch.executable = clean(copy.launch.executable)
        copy.launch.arguments = LogRedactor.redactArguments(copy.launch.arguments, clean: clean)
        copy.launch.notes = copy.launch.notes.map(clean)
        copy.launch.workingDirectory = copy.launch.workingDirectory.map(clean)
        copy.launch.environment = LogRedactor.redactEnvironment(copy.launch.environment, clean: clean)
        copy.annotations = copy.annotations.map { annotation in
            var item = annotation
            item.note = clean(item.note)
            item.tags = item.tags.map(clean)
            item.author = item.author.map(clean)
            return item
        }
        copy.paths = SessionArtifactPaths(
            sessionDirectory: clean(copy.paths.sessionDirectory),
            logPath: clean(copy.paths.logPath),
            metricsPath: clean(copy.paths.metricsPath),
            samplesPath: clean(copy.paths.samplesPath)
        )
        return copy
    }
}

public struct SessionDiff: Codable, Equatable, Sendable {
    public struct FieldChange: Codable, Equatable, Sendable {
        public var field: String
        public var from: String?
        public var to: String?
    }

    public struct MetricDelta: Codable, Equatable, Sendable {
        public var metric: String
        public var from: Double?
        public var to: Double?
        public var delta: Double?
    }

    public var fromSessionID: String
    public var toSessionID: String
    public var appChanges: [FieldChange]
    public var runtimeChanges: [FieldChange]
    public var graphicsChanges: [FieldChange]
    public var environmentAdded: [String: String]
    public var environmentRemoved: [String: String]
    public var environmentChanged: [FieldChange]
    public var argumentsChanged: Bool
    public var fromArguments: [String]
    public var toArguments: [String]
    public var outcomeChanges: [FieldChange]
    public var metricDeltas: [MetricDelta]
}

/// Persistent, local, telemetry-independent store for live and completed BlackWine sessions.
/// Each session lives in `<root>/<session-id>/` with `session.json`, `session.log`,
/// `metrics.json` (Mullion HUD-free snapshot), and `samples.jsonl` (periodic runtime samples).
public struct SessionStore: Sendable {
    public let rootDirectory: URL
    public let supportDirectory: URL

    public init(supportDirectory: URL = AppSettings.supportDirectory) {
        self.supportDirectory = supportDirectory
        self.rootDirectory = supportDirectory.appendingPathComponent("Sessions", isDirectory: true)
    }

    public static func makeSessionID(for appName: String, at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        let slug = PrefixManager.slug(appName)
        let suffix = UUID().uuidString.prefix(6).lowercased()
        return "\(formatter.string(from: date))-\(slug)-\(suffix)"
    }

    public func sessionDirectory(for sessionID: String) -> URL {
        rootDirectory.appendingPathComponent(sanitize(sessionID), isDirectory: true)
    }

    public func recordURL(for sessionID: String) -> URL {
        sessionDirectory(for: sessionID).appendingPathComponent("session.json")
    }

    public func artifactPaths(for sessionID: String, existingLogURL: URL? = nil) -> SessionArtifactPaths {
        let dir = sessionDirectory(for: sessionID)
        return SessionArtifactPaths(
            sessionDirectory: dir.path,
            logPath: existingLogURL?.path ?? dir.appendingPathComponent("session.log").path,
            metricsPath: dir.appendingPathComponent("metrics.json").path,
            samplesPath: dir.appendingPathComponent("samples.jsonl").path
        )
    }

    @discardableResult
    public func beginSession(
        sessionID: String? = nil,
        origin: SessionOrigin,
        app: WindowsApp,
        peArch: String? = nil,
        prefix: WinePrefix,
        runtime: WineRuntime,
        command: LaunchCommand,
        logLevel: LogLevel,
        pid: Int32? = nil,
        supervisorPID: Int32? = nil,
        existingLogURL: URL? = nil,
        startedAt: Date = Date()
    ) throws -> SessionRecord {
        let id = sessionID ?? Self.makeSessionID(for: app.name, at: startedAt)
        let dir = sessionDirectory(for: id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let paths = artifactPaths(for: id, existingLogURL: existingLogURL)

        let record = SessionRecord(
            schemaVersion: 1,
            sessionID: id,
            origin: origin,
            appID: app.id,
            appName: app.name,
            appKind: app.kind.rawValue,
            executablePath: app.executableURL.path,
            peArch: peArch,
            prefixID: prefix.id,
            prefixName: prefix.name,
            prefixPath: prefix.path.path,
            startedAt: startedAt,
            endedAt: nil,
            durationSec: nil,
            status: .running,
            pid: pid,
            pidStartMicros: pid.flatMap(SteamGameTarget.birth),
            supervisorPID: supervisorPID,
            exitCode: nil,
            signal: nil,
            stopRequested: false,
            failureMessage: nil,
            peakRamBytes: nil,
            thermalPeak: nil,
            lowPowerMode: nil,
            onBattery: nil,
            runtime: SessionRuntimeSnapshot.from(runtime: runtime),
            host: SessionHostSnapshot.current(),
            launch: SessionLaunchSnapshot(command: command, graphics: app.graphics, logLevel: logLevel),
            paths: paths,
            metrics: nil,
            signals: nil,
            annotations: []
        )
        try saveRecord(record)
        return record
    }

    public func updatePID(_ pid: Int32, for sessionID: String) {
        let startMicros = SteamGameTarget.birth(pid)
        _ = try? mutateRecord(sessionID: sessionID) { rec in
            rec.pid = pid
            rec.pidStartMicros = startMicros
        }
    }

    public func updateSupervisorPID(_ supervisorPID: Int32?, for sessionID: String) {
        _ = try? mutateRecord(sessionID: sessionID) { rec in
            guard rec.status == .running else { return }
            rec.supervisorPID = supervisorPID
        }
    }

    public func markStopRequested(for sessionID: String) {
        _ = try? mutateRecord(sessionID: sessionID) { rec in
            rec.stopRequested = true
        }
    }

    public func appendSample(_ sample: SessionSample, to sessionID: String) {
        let url = URL(fileURLWithPath: artifactPaths(for: sessionID).samplesPath)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var data = try? encoder.encode(sample) else { return }
        data.append(0x0A) // newline
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        }
    }

    @discardableResult
    public func finishSession(
        sessionID: String,
        launchState: LaunchState,
        stopRequested: Bool = false,
        endedAt: Date = Date(),
        peakRamBytes: UInt64? = nil,
        thermalPeak: ProcessInfo.ThermalState? = nil,
        lowPowerMode: Bool? = nil,
        onBattery: Bool? = nil,
        metrics: MullionMetricsSnapshot? = nil,
        signals: SessionRawSignals? = nil
    ) throws -> SessionRecord {
        let updated = try mutateRecord(sessionID: sessionID) { rec in
            rec.endedAt = endedAt
            rec.durationSec = max(0, endedAt.timeIntervalSince(rec.startedAt))
            rec.stopRequested = rec.stopRequested || stopRequested
            rec.supervisorPID = nil
            if let peakRamBytes { rec.peakRamBytes = peakRamBytes }
            if let thermalPeak { rec.thermalPeak = SessionTelemetryPayload.thermalStateName(thermalPeak) }
            if let lowPowerMode { rec.lowPowerMode = lowPowerMode }
            if let onBattery { rec.onBattery = onBattery }
            // CLI and shortcut callers report a final reading. Keep earlier peaks from the prefix.
            if rec.origin == .cli || rec.origin == .hostShortcut {
                let thermalOrder = ["nominal", "fair", "serious", "critical"]
                let samples = Self.loadSamples(at: URL(fileURLWithPath: rec.paths.samplesPath))
                for sample in samples {
                    rec.peakRamBytes = max(rec.peakRamBytes ?? 0, sample.residentBytes)
                    if let level = thermalOrder.firstIndex(of: sample.thermalState),
                       level > (thermalOrder.firstIndex(of: rec.thermalPeak ?? "") ?? -1) {
                        rec.thermalPeak = sample.thermalState
                    }
                    rec.lowPowerMode = rec.lowPowerMode == true || sample.lowPowerMode
                    rec.onBattery = rec.onBattery == true || sample.onBattery
                }
            }
            if let metrics { rec.metrics = metrics }
            if let signals { rec.signals = signals }

            switch launchState {
            case .exited(let code):
                rec.status = .exited
                rec.exitCode = code
            case .terminatedBySignal(let sig):
                rec.status = .signal
                rec.signal = sig
            case .failed(let message):
                rec.status = .failed
                rec.failureMessage = message
            case .idle, .running:
                rec.status = .unknownExit
            }
        }
        prune()
        return updated
    }

    @discardableResult
    public func annotate(
        sessionID: String,
        verdict: SessionVerdict?,
        note: String,
        tags: [String] = [],
        author: String? = nil
    ) throws -> SessionRecord {
        let entry = SessionAnnotation(verdict: verdict, note: note, tags: tags, author: author)
        let id = sessionID == "latest" ? try get(sessionID: sessionID, reconcileRunning: false).sessionID : sessionID
        return try mutateRecord(sessionID: id) { rec in
            rec.annotations.append(entry)
        }
    }

    public func get(sessionID: String, reconcileRunning: Bool = true) throws -> SessionRecord {
        if sessionID == "latest" {
            guard let first = list(limit: 1, reconcileRunning: reconcileRunning).first else {
                throw BlackwineError.notFound("No recorded sessions found.")
            }
            return first
        }
        let url = recordURL(for: sessionID)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw BlackwineError.notFound("Session not found: \(sessionID)")
        }
        let record = try loadRecord(from: url)
        return reconcileRunning ? reconcileIfStale(record) : record
    }

    public func list(
        appID: UUID? = nil,
        appNameContains: String? = nil,
        runningOnly: Bool = false,
        limit: Int = 50,
        reconcileRunning: Bool = true
    ) -> [SessionRecord] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var records: [SessionRecord] = []
        for dir in dirs {
            let file = dir.appendingPathComponent("session.json")
            guard fm.fileExists(atPath: file.path),
                  var rec = try? loadRecord(from: file) else {
                continue
            }
            if reconcileRunning {
                rec = reconcileIfStale(rec)
            }
            if let appID, rec.appID != appID { continue }
            if let query = appNameContains?.trimmingCharacters(in: .whitespacesAndNewlines),
               !query.isEmpty,
               rec.appName.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) == nil {
                continue
            }
            if runningOnly && rec.status != .running { continue }
            records.append(rec)
        }

        records.sort { lhs, rhs in
            if lhs.startedAt != rhs.startedAt { return lhs.startedAt > rhs.startedAt }
            return lhs.sessionID > rhs.sessionID
        }
        if limit > 0 && records.count > limit {
            return Array(records.prefix(limit))
        }
        return records
    }

    public func delete(sessionID: String) throws {
        let dir = sessionDirectory(for: sessionID)
        guard FileManager.default.fileExists(atPath: dir.path) else {
            throw BlackwineError.notFound("Session not found: \(sessionID)")
        }
        try FileManager.default.removeItem(at: dir)
        StoreChangeNotifier.post(.sessions, supportDirectory: supportDirectory)
    }

    public func readSamples(sessionID: String) throws -> [SessionSample] {
        let record = try get(sessionID: sessionID, reconcileRunning: false)
        return Self.loadSamples(at: URL(fileURLWithPath: record.paths.samplesPath))
    }

    private static func loadSamples(at url: URL) -> [SessionSample] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var result: [SessionSample] = []
        for line in text.split(whereSeparator: \.isNewline) where !line.isEmpty {
            if let data = line.data(using: .utf8),
               let sample = try? decoder.decode(SessionSample.self, from: data) {
                result.append(sample)
            }
        }
        return result
    }

    public struct LogSlice: Codable, Equatable, Sendable {
        public var sessionID: String
        public var logPath: String
        public var totalLines: Int
        public var returnedLines: Int
        public var redacted: Bool
        public var lines: [String]
    }

    public func readLogs(
        sessionID: String,
        tail: Int? = 200,
        grep: String? = nil,
        redact: Bool = false
    ) throws -> LogSlice {
        let record = try get(sessionID: sessionID, reconcileRunning: false)
        let url = URL(fileURLWithPath: record.paths.logPath)
        let raw = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        var allLines = raw.isEmpty ? [] : raw.components(separatedBy: .newlines)
        if allLines.last == "" { allLines.removeLast() }
        let total = allLines.count

        if let grep, !grep.isEmpty {
            allLines = allLines.filter { $0.range(of: grep, options: [.caseInsensitive]) != nil }
        }
        if let tail, tail > 0, allLines.count > tail {
            allLines = Array(allLines.suffix(tail))
        }
        let finalLines = redact ? allLines.map { LogRedactor.redact($0) } : allLines
        let shownPath = redact ? LogRedactor.redact(record.paths.logPath) : record.paths.logPath
        return LogSlice(
            sessionID: record.sessionID,
            logPath: shownPath,
            totalLines: total,
            returnedLines: finalLines.count,
            redacted: redact,
            lines: finalLines
        )
    }

    public func diff(from fromID: String, to toID: String, redact: Bool = false) throws -> SessionDiff {
        let originalA = try get(sessionID: fromID)
        let originalB = try get(sessionID: toID)
        let a = redact ? originalA.redacted() : originalA
        let b = redact ? originalB.redacted() : originalB

        func addChange(_ list: inout [SessionDiff.FieldChange], _ field: String, _ lhs: String?, _ rhs: String?) {
            if lhs != rhs {
                list.append(SessionDiff.FieldChange(field: field, from: lhs, to: rhs))
            }
        }

        var appChanges: [SessionDiff.FieldChange] = []
        addChange(&appChanges, "appName", a.appName, b.appName)
        addChange(&appChanges, "executablePath", a.executablePath, b.executablePath)
        addChange(&appChanges, "prefixPath", a.prefixPath, b.prefixPath)
        addChange(&appChanges, "workingDirectory", a.launch.workingDirectory, b.launch.workingDirectory)
        addChange(&appChanges, "origin", a.origin.rawValue, b.origin.rawValue)

        var runtimeChanges: [SessionDiff.FieldChange] = []
        addChange(&runtimeChanges, "runtime.rootPath", a.runtime.rootPath, b.runtime.rootPath)
        addChange(&runtimeChanges, "runtime.wineCommit", a.runtime.wineCommit, b.runtime.wineCommit)
        addChange(&runtimeChanges, "runtime.fexCommit", a.runtime.fexCommit, b.runtime.fexCommit)
        addChange(&runtimeChanges, "runtime.mullionCommit", a.runtime.mullionCommit, b.runtime.mullionCommit)
        addChange(&runtimeChanges, "runtime.alloyCommit", a.runtime.alloyCommit, b.runtime.alloyCommit)

        var graphicsChanges: [SessionDiff.FieldChange] = []
        addChange(&graphicsChanges, "graphics.profile", a.launch.graphics.profile.rawValue, b.launch.graphics.profile.rawValue)
        addChange(&graphicsChanges, "graphics.preferMetal4", String(a.launch.graphics.preferMetal4), String(b.launch.graphics.preferMetal4))
        addChange(&graphicsChanges, "graphics.metalFXUpscaling", String(a.launch.graphics.metalFXUpscaling), String(b.launch.graphics.metalFXUpscaling))
        addChange(&graphicsChanges, "graphics.frameGeneration", String(a.launch.graphics.frameGeneration), String(b.launch.graphics.frameGeneration))
        addChange(&graphicsChanges, "graphics.metalHUD", String(a.launch.graphics.metalHUD), String(b.launch.graphics.metalHUD))
        addChange(&graphicsChanges, "graphics.syncMode", a.launch.graphics.syncMode.rawValue, b.launch.graphics.syncMode.rawValue)
        addChange(&graphicsChanges, "logLevel", a.launch.logLevel, b.launch.logLevel)

        let envA = a.launch.environment
        let envB = b.launch.environment
        let ignoredVolatile: Set<String> = ["BLACKWINE_METRICS_OUT", "BLACKWINE_HOST_PID"]
        var envAdded: [String: String] = [:]
        var envRemoved: [String: String] = [:]
        var envChanged: [SessionDiff.FieldChange] = []
        for key in Set(envA.keys).union(envB.keys).sorted() where !ignoredVolatile.contains(key) {
            switch (envA[key], envB[key]) {
            case (nil, let v?): envAdded[key] = v
            case (let v?, nil): envRemoved[key] = v
            // Preserve the fact that a value changed even when both values become "<redacted>".
            case (let l?, let r?) where originalA.launch.environment[key] != originalB.launch.environment[key]:
                envChanged.append(SessionDiff.FieldChange(field: key, from: l, to: r))
            default: break
            }
        }

        var outcomeChanges: [SessionDiff.FieldChange] = []
        addChange(&outcomeChanges, "status", a.status.rawValue, b.status.rawValue)
        addChange(&outcomeChanges, "exitCode", a.exitCode.map(String.init), b.exitCode.map(String.init))
        addChange(&outcomeChanges, "signal", a.signal.map(String.init), b.signal.map(String.init))
        addChange(&outcomeChanges, "signals.outcomeCategory", a.signals?.outcomeCategory, b.signals?.outcomeCategory)
        addChange(&outcomeChanges, "signals.missingModule", a.signals?.missingModule, b.signals?.missingModule)
        addChange(&outcomeChanges, "thermalPeak", a.thermalPeak, b.thermalPeak)
        addChange(&outcomeChanges, "lowPowerMode", a.lowPowerMode.map(String.init), b.lowPowerMode.map(String.init))
        addChange(&outcomeChanges, "onBattery", a.onBattery.map(String.init), b.onBattery.map(String.init))

        func metricDelta(_ name: String, _ lhs: Double?, _ rhs: Double?) -> SessionDiff.MetricDelta? {
            guard lhs != nil || rhs != nil else { return nil }
            let d: Double? = (lhs != nil && rhs != nil) ? (rhs! - lhs!) : nil
            return SessionDiff.MetricDelta(metric: name, from: lhs, to: rhs, delta: d)
        }
        let metricDeltas: [SessionDiff.MetricDelta] = [
            metricDelta("fps_avg", a.metrics?.fpsAvg, b.metrics?.fpsAvg),
            metricDelta("fps_p1", a.metrics?.fpsP1, b.metrics?.fpsP1),
            metricDelta("frame_time_p95_ms", a.metrics?.frameTimeP95Ms, b.metrics?.frameTimeP95Ms),
            metricDelta("stutters_over_50ms", a.metrics.map { Double($0.stuttersOver50Ms) }, b.metrics.map { Double($0.stuttersOver50Ms) }),
            metricDelta("pso_compiles", a.metrics.map { Double($0.psoCompiles) }, b.metrics.map { Double($0.psoCompiles) }),
            metricDelta("frames_total", a.metrics.map { Double($0.framesTotal) }, b.metrics.map { Double($0.framesTotal) }),
            metricDelta("peak_ram_mb", a.peakRamBytes.map { Double($0) / 1_048_576.0 }, b.peakRamBytes.map { Double($0) / 1_048_576.0 }),
            metricDelta("duration_sec", a.durationSec, b.durationSec),
        ].compactMap { $0 }

        return SessionDiff(
            fromSessionID: a.sessionID,
            toSessionID: b.sessionID,
            appChanges: appChanges,
            runtimeChanges: runtimeChanges,
            graphicsChanges: graphicsChanges,
            environmentAdded: envAdded,
            environmentRemoved: envRemoved,
            environmentChanged: envChanged,
            argumentsChanged: originalA.launch.arguments != originalB.launch.arguments,
            fromArguments: a.launch.arguments,
            toArguments: b.launch.arguments,
            outcomeChanges: outcomeChanges,
            metricDeltas: metricDeltas
        )
    }

    public func prune(maxSessions: Int = 100, maxAgeDays: Int = 30) {
        let all = list(limit: 0, reconcileRunning: false)
        guard !all.isEmpty else { return }
        let cutoff = Date().addingTimeInterval(-TimeInterval(max(1, maxAgeDays)) * 86_400)
        for (idx, rec) in all.enumerated() where rec.status != .running {
            if idx >= maxSessions || rec.startedAt < cutoff {
                try? FileManager.default.removeItem(at: sessionDirectory(for: rec.sessionID))
            }
        }
    }

    private func reconcileIfStale(_ record: SessionRecord) -> SessionRecord {
        guard record.status == .running else { return record }
        if let supPID = record.supervisorPID, supPID > 0, (kill(supPID, 0) == 0 || errno == EPERM) {
            return record
        }
        let pidAlive: Bool
        if let pid = record.pid, pid > 0 {
            pidAlive = kill(pid, 0) == 0 || errno == EPERM
        } else {
            pidAlive = false
        }
        if pidAlive { return record }
        // Also check if interactive prefix processes remain only if PID was unset.
        if record.pid == nil && PrefixProcessInspector.hasInteractiveProcess(inPrefix: record.prefixPath) {
            return record
        }
        // Reconcile stale running session on disk so agents never assume a dead session is live.
        let metrics = MullionMetricsSnapshot.load(from: URL(fileURLWithPath: record.paths.metricsPath))
        if let updated = try? mutateRecord(sessionID: record.sessionID, { rec in
            guard rec.status == .running else { return }
            if let supPID = rec.supervisorPID, supPID > 0, (kill(supPID, 0) == 0 || errno == EPERM) {
                return
            }
            rec.status = .unknownExit
            rec.supervisorPID = nil
            if rec.endedAt == nil { rec.endedAt = Date() }
            if let end = rec.endedAt { rec.durationSec = max(0, end.timeIntervalSince(rec.startedAt)) }
            if let metrics, rec.metrics == nil { rec.metrics = metrics }
        }) {
            return updated
        }
        return record
    }

    private func loadRecord(from url: URL) throws -> SessionRecord {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SessionRecord.self, from: data)
    }

    private func saveRecord(_ record: SessionRecord) throws {
        let url = recordURL(for: record.sessionID)
        try CoordinatedFileLock.withExclusiveLock(on: url) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(record)
            try data.write(to: url, options: .atomic)
        }
        StoreChangeNotifier.post(.sessions, supportDirectory: supportDirectory)
    }

    private func mutateRecord(sessionID: String, _ mutate: (inout SessionRecord) -> Void) throws -> SessionRecord {
        let url = recordURL(for: sessionID)
        let updated: SessionRecord = try CoordinatedFileLock.withExclusiveLock(on: url) {
            var current = try loadRecord(from: url)
            mutate(&current)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(current)
            try data.write(to: url, options: .atomic)
            return current
        }
        StoreChangeNotifier.post(.sessions, supportDirectory: supportDirectory)
        return updated
    }

    private func sanitize(_ raw: String) -> String {
        let cleaned = raw.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "..", with: "_")
        return cleaned.isEmpty ? "invalid" : cleaned
    }
}
