// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct LogLine: Identifiable, Equatable, Sendable {
    public enum Stream: String, Sendable { case stdout, stderr, blackwine }
    public let id: Int
    public let date: Date
    public let stream: Stream
    public let text: String

    public init(id: Int, date: Date, stream: Stream, text: String) {
        self.id = id
        self.date = date
        self.stream = stream
        self.text = text
    }
}

public enum LaunchState: Equatable, Sendable {
    case idle
    case running(pid: Int32)
    case exited(code: Int32)
    case terminatedBySignal(Int32)
    case failed(String)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    public var summary: String {
        switch self {
        case .idle: return "Detenida"
        case .running(let pid): return pid > 0 ? "En ejecución (PID \(pid))" : "Iniciando…"
        case .exited(let code): return code == 0 ? "Cerrada normalmente" : "Finalizó con código \(code)"
        case .terminatedBySignal(let sig): return "Detenida (señal \(sig))"
        case .failed(let msg): return "No se pudo abrir: \(msg)"
        }
    }
}

/// Runs a single Wine/FEX process directly via `Process`, capturing stdout/stderr without blocking
/// and tracking child processes spawned by Windows installers or launchers.
public final class LaunchSession: @unchecked Sendable {
    public let command: LaunchCommand
    public let logFile: URL?
    public var onLine: (@Sendable (LogLine) -> Void)? {
        get { lock.withLock { _onLine } }
        set { lock.withLock { _onLine = newValue } }
    }
    public var onLines: (@Sendable ([LogLine]) -> Void)? {
        get { lock.withLock { _onLines } }
        set { lock.withLock { _onLines = newValue } }
    }
    public var onStateChange: (@Sendable (LaunchState) -> Void)? {
        get { lock.withLock { _onStateChange } }
        set { lock.withLock { _onStateChange = newValue } }
    }

    private let lock = NSLock()
    private var _onLine: (@Sendable (LogLine) -> Void)?
    private var _onLines: (@Sendable ([LogLine]) -> Void)?
    private var _onStateChange: (@Sendable (LaunchState) -> Void)?
    private var _lines: [LogLine] = []
    private var _state: LaunchState = .idle
    private var isFinished = false
    private var requestedStop = false

    /// Mark the actual session before Wine can exit during end-session processing.
    /// A later click while draining output cannot reclassify an earlier failure.
    @discardableResult
    public func requestStop() -> Bool {
        lock.withLock {
            guard _state.isRunning, !isFinished, rootResult == .idle || rootResult == .exited(code: 0) else { return false }
            requestedStop = true
            return true
        }
    }

    public var stopWasRequested: Bool { lock.withLock { requestedStop } }
    private var nextID = 0
    private var partial: [LogLine.Stream: String] = [:]
    private let process = Process()
    private let logLock = NSLock()
    private var logHandle: FileHandle?
    private let rootExit = DispatchGroup()
    private var rootResult: LaunchState = .idle
    private let exitGroup = DispatchGroup()
    private let readers = DispatchGroup()
    private let logWriters = DispatchGroup()
    private let maxLines = 10_000
    private let started = Date()
    private let homeDirectoryPath = FileManager.default.homeDirectoryForCurrentUser.path

    public init(command: LaunchCommand, logFile: URL? = nil) {
        self.command = command
        self.logFile = logFile
    }

    public var lines: [LogLine] { lock.withLock { _lines } }
    public var state: LaunchState { lock.withLock { _state } }
    public var processIdentifier: Int32? {
        let pid = process.processIdentifier
        return pid > 0 ? pid : nil
    }

    public func start() throws {
        try start(capturingOutput: true)
    }

    func start(capturingOutput: Bool) throws {
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.currentDirectoryURL = command.workingDirectory

        var env = ProcessInfo.processInfo.environment.filter { key, _ in
            !key.hasPrefix("DYLD_") && !key.hasPrefix("LD_")
        }
        env.merge(command.environment) { _, new in new }
        process.environment = env

        if let logFile {
            try? FileManager.default.createDirectory(at: logFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: logFile.path, contents: nil)
            logHandle = try? FileHandle(forWritingTo: logFile)
        }

        let outPipe = capturingOutput ? Pipe() : nil
        let errPipe = capturingOutput ? Pipe() : nil
        process.standardInput = FileHandle.nullDevice
        if let outPipe, let errPipe {
            process.standardOutput = outPipe
            process.standardError = errPipe
            attach(outPipe.fileHandleForReading, stream: .stdout)
            attach(errPipe.fileHandleForReading, stream: .stderr)
        } else {
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        }

        rootExit.enter()
        exitGroup.enter()
        logWriters.enter()
        logWriters.notify(queue: .global()) { [weak self] in self?.closeLog() }

        process.terminationHandler = { [weak self] p in
            guard let self else { return }
            let finalState: LaunchState = p.terminationReason == .uncaughtSignal
                ? .terminatedBySignal(p.terminationStatus)
                : .exited(code: p.terminationStatus)
            self.recordRootExit(finalState)
            if self.readers.wait(timeout: .now() + 1.5) == .timedOut && self.command.waitsForChildProcesses {
                self.append(.blackwine, "[blackwine] Esperando procesos hijos de la app…")
                self.readers.notify(queue: .global()) { self.finish(finalState) }
                if let prefixPath = self.command.environment["WINEPREFIX"], !prefixPath.isEmpty {
                    self.startChildProcessWatchdog(prefixPath: prefixPath, finalState: finalState)
                }
            } else {
                self.finish(finalState)
            }
        }

        append(.blackwine, "[blackwine] Iniciando \(command.executable.lastPathComponent)")
        for note in command.notes {
            append(.blackwine, "[blackwine] \(note)")
        }

        do {
            try process.run()
            try? outPipe?.fileHandleForWriting.close()
            try? errPipe?.fileHandleForWriting.close()
        } catch {
            process.terminationHandler = nil
            try? outPipe?.fileHandleForWriting.close()
            try? errPipe?.fileHandleForWriting.close()
            exitGroup.leave()
            logWriters.leave()
            let failed = LaunchState.failed(error.localizedDescription)
            append(.blackwine, "[blackwine] \(failed.summary)")
            recordRootExit(failed)
            setState(failed)
            throw BlackwineError.launchFailed(error.localizedDescription)
        }

        setState(.running(pid: process.processIdentifier))
    }

    @discardableResult
    public func stop(grace: TimeInterval = 3) -> Bool {
        requestStop()
        if process.isRunning {
            append(.blackwine, "[blackwine] Deteniendo aplicación…")
            process.terminate()
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [weak self] in
                if self?.process.isRunning == true { kill(pid, SIGKILL) }
            }
            return true
        }
        if state.isRunning {
            append(.blackwine, "[blackwine] Deteniendo procesos hijos de la aplicación…")
            finish(.terminatedBySignal(SIGTERM))
            return true
        }
        return false
    }

    @discardableResult
    public func waitUntilExit(timeout: TimeInterval? = nil) -> LaunchState {
        if let timeout { _ = exitGroup.wait(timeout: .now() + timeout) } else { exitGroup.wait() }
        return state
    }

    private func recordRootExit(_ result: LaunchState) {
        lock.withLock { rootResult = result }
        rootExit.leave()
    }

    /// For setup and one-shot handoffs. Leave normal session tracking intact.
    func waitForRootExit() async -> LaunchState {
        await withCheckedContinuation { continuation in
            rootExit.notify(queue: .global()) { [self] in
                continuation.resume(returning: lock.withLock { rootResult })
            }
        }
    }

    func waitForRootExitSynchronously() -> LaunchState {
        rootExit.wait()
        return lock.withLock { rootResult }
    }

    public func waitForExit() async -> LaunchState {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                cont.resume(returning: self.waitUntilExit())
            }
        }
    }

    private func attach(_ handle: FileHandle, stream: LogLine.Stream) {
        readers.enter()
        logWriters.enter()
        let group = logWriters
        Thread.detachNewThread { [weak self] in
            defer { self?.readers.leave(); group.leave() }
            let fd = handle.fileDescriptor
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if count > 0 {
                    self?.ingest(Data(buffer[..<count]), stream: stream)
                } else if count < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
            withExtendedLifetime(handle) {}
        }
    }

    private func ingest(_ data: Data, stream: LogLine.Stream) {
        let text = String(decoding: data, as: UTF8.self)
        let linesToAppend: [String] = lock.withLock {
            let combined = (partial[stream] ?? "") + text
            var parts = combined.components(separatedBy: "\n")
            partial[stream] = parts.removeLast()
            return parts
        }
        appendBatch(stream, linesToAppend)
    }

    private func startChildProcessWatchdog(prefixPath: String, finalState: LaunchState) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var idleChecks = 0
            while let self, self.state.isRunning {
                Thread.sleep(forTimeInterval: 1.0)
                guard self.state.isRunning else { return }
                if PrefixProcessInspector.hasInteractiveProcess(inPrefix: prefixPath) {
                    idleChecks = 0
                } else {
                    idleChecks += 1
                    if idleChecks >= 5 {
                        self.finish(finalState)
                        return
                    }
                }
            }
        }
    }

    private func finish(_ state: LaunchState) {
        let shouldFinish: Bool = lock.withLock {
            if isFinished { return false }
            isFinished = true
            return true
        }
        guard shouldFinish else { return }
        for stream in [LogLine.Stream.stdout, .stderr] {
            if let leftover = lock.withLock({ partial.removeValue(forKey: stream) }), !leftover.isEmpty {
                append(stream, leftover)
            }
        }
        append(.blackwine, "[blackwine] \(state.summary)")
        setState(state)
        exitGroup.leave()
        logWriters.leave()
    }

    private func append(_ stream: LogLine.Stream, _ raw: String) {
        appendBatch(stream, [raw])
    }

    private func appendBatch(_ stream: LogLine.Stream, _ rawLines: [String]) {
        guard !rawLines.isEmpty else { return }
        let timestamp = Date()
        let elapsed = timestamp.timeIntervalSince(started)
        var cleaned: [String] = []
        cleaned.reserveCapacity(rawLines.count)
        for raw in rawLines {
            cleaned.append(
                raw
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                    .replacingOccurrences(of: homeDirectoryPath, with: "~")
            )
        }

        let (items, lineCallback, batchCallback): (
            [LogLine],
            (@Sendable (LogLine) -> Void)?,
            (@Sendable ([LogLine]) -> Void)?
        ) = lock.withLock {
            var created: [LogLine] = []
            created.reserveCapacity(cleaned.count)
            for text in cleaned {
                let item = LogLine(id: nextID, date: timestamp, stream: stream, text: text)
                nextID += 1
                created.append(item)
            }
            _lines.append(contentsOf: created)
            if _lines.count > maxLines { _lines.removeFirst(_lines.count - maxLines) }
            return (created, _onLine, _onLines)
        }

        if logFile != nil {
            let stampPrefix = String(format: "[%7.2fs] ", elapsed)
            var formatted = ""
            formatted.reserveCapacity(cleaned.reduce(0) { $0 + $1.utf8.count + stampPrefix.utf8.count + 1 })
            for text in cleaned {
                formatted += stampPrefix
                formatted += text
                formatted += "\n"
            }
            let data = Data(formatted.utf8)
            logLock.withLock { try? logHandle?.write(contentsOf: data) }
        }

        if let batchCallback {
            batchCallback(items)
        }
        if let lineCallback {
            for item in items {
                lineCallback(item)
            }
        }
    }

    private func closeLog() {
        logLock.withLock {
            try? logHandle?.close()
            logHandle = nil
        }
    }

    private func setState(_ state: LaunchState) {
        let cb: (@Sendable (LaunchState) -> Void)? = lock.withLock {
            if state.isRunning && isFinished { return nil }
            _state = state
            return _onStateChange
        }
        cb?(state)
    }
}

public final class ProcessTracker: @unchecked Sendable {
    public let logsDirectory: URL
    private let lock = NSLock()
    private var sessions: [UUID: LaunchSession] = [:]

    public init(logsDirectory: URL = AppSettings.supportDirectory.appendingPathComponent("Logs", isDirectory: true)) {
        self.logsDirectory = logsDirectory
    }

    public func session(for id: UUID) -> LaunchSession? {
        lock.withLock { sessions[id] }
    }

    public var hasActiveSessions: Bool {
        lock.withLock { sessions.values.contains { $0.state.isRunning } }
    }

    public var activeSessionIDs: Set<UUID> {
        lock.withLock {
            Set(sessions.compactMap { $0.value.state.isRunning ? $0.key : nil })
        }
    }

    public func launch(
        id: UUID,
        name: String,
        command: LaunchCommand,
        logFile: URL? = nil,
        onLine: (@Sendable (LogLine) -> Void)? = nil,
        onLines: (@Sendable ([LogLine]) -> Void)? = nil,
        onSessionState: (@Sendable (LaunchState, Bool) -> Void)? = nil,
        onStateChange: (@Sendable (LaunchState) -> Void)? = nil
    ) throws -> LaunchSession {
        if let existing = session(for: id), existing.state.isRunning {
            throw BlackwineError.alreadyRunning
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let logURL = logFile ?? logsDirectory.appendingPathComponent("\(PrefixManager.slug(name))-\(formatter.string(from: Date())).log")
        let session = LaunchSession(command: command, logFile: logURL)
        session.onLine = onLine
        session.onLines = onLines
        session.onStateChange = { [weak session] state in
            onStateChange?(state)
            onSessionState?(state, session?.stopWasRequested == true)
        }
        lock.withLock { sessions[id] = session }
        try session.start()
        return session
    }

    @discardableResult
    public func stop(id: UUID, grace: TimeInterval = 3) -> Bool {
        session(for: id)?.stop(grace: grace) ?? false
    }
}
