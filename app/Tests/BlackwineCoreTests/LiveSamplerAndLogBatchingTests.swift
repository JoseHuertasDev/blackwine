// SPDX-License-Identifier: GPL-3.0-or-later

@testable import BlackwineCore
import Darwin
import Foundation
import Testing

@Suite("Live sampler and log batching")
struct LiveSamplerAndLogBatchingTests {
    private final class BatchRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var batches: [[LogLine]] = []

        func record(_ batch: [LogLine]) {
            lock.withLock { batches.append(batch) }
        }

        func snapshot() -> [[LogLine]] {
            lock.withLock { batches }
        }
    }

    @Test("PrefixResourceSampler measures resident bytes directly from prefetched processes and PIDs")
    func residentBytesFromPrefetchedProcesses() {
        #expect(PrefixResourceSampler.currentResidentBytes(for: []) == 0)
        #expect(PrefixResourceSampler.currentResidentBytes(forPIDs: [Int32]()) == 0)
        #expect(PrefixResourceSampler.currentResidentBytes(forPIDs: [-1, 0]) == 0)

        let currentPID = getpid()
        let process = WinePrefixProcess(
            pid: currentPID,
            executablePath: "/usr/bin/env",
            commandLine: "test.exe",
            winePrefix: "/tmp/unused-prefix"
        )
        let bytesFromProcess = PrefixResourceSampler.currentResidentBytes(for: [process])
        let bytesFromPID = PrefixResourceSampler.currentResidentBytes(forPIDs: [currentPID])
        #expect(bytesFromProcess > 0)
        #expect(bytesFromPID > 0)
    }

    @Test("LogLineBatcher coalesces rapid lines into one capped batch")
    func batcherCoalescesAndCapsBurst() {
        let queue = DispatchQueue(label: "io.blackwine.tests.log-batcher.coalesce")
        let recorder = BatchRecorder()
        let delivered = DispatchSemaphore(value: 0)
        let batcher = LogLineBatcher(
            flushInterval: 0.05,
            maxBufferedLines: 3,
            deliveryQueue: queue
        ) { batch in
            recorder.record(batch)
            delivered.signal()
        }

        let now = Date()
        for index in 0..<5 {
            batcher.append(LogLine(id: index, date: now, stream: .stdout, text: "line-\(index)"))
        }

        #expect(delivered.wait(timeout: .now() + 2.0) == .success)
        let batches = recorder.snapshot()
        #expect(batches.count == 1)
        #expect(batches[0].map(\.text) == ["line-2", "line-3", "line-4"])
    }

    @Test("LogLineBatcher.finish flushes pending lines immediately and forwards late lines")
    func batcherFinishFlushesImmediatelyAndForwardsLateLines() {
        let queue = DispatchQueue(label: "io.blackwine.tests.log-batcher.finish")
        let recorder = BatchRecorder()
        let batcher = LogLineBatcher(
            flushInterval: 10.0,
            maxBufferedLines: 400,
            deliveryQueue: queue
        ) { batch in
            recorder.record(batch)
        }

        let now = Date()
        batcher.append(LogLine(id: 1, date: now, stream: .stdout, text: "first"))
        batcher.append(LogLine(id: 2, date: now, stream: .stderr, text: "second"))

        // Still buffered before finish since flushInterval is 10s.
        queue.sync {}
        #expect(recorder.snapshot().isEmpty)

        batcher.finish()
        queue.sync {}
        #expect(recorder.snapshot().map { $0.map(\.text) } == [["first", "second"]])

        // Any trailing line after exit is forwarded without waiting on a timer.
        batcher.append(LogLine(id: 3, date: now, stream: .blackwine, text: "trailing"))
        queue.sync {}
        #expect(recorder.snapshot().map { $0.map(\.text) } == [["first", "second"], ["trailing"]])
    }

    @Test("LaunchSession.onLines with LogLineBatcher retains all final lines on fast exit")
    func launchSessionFlushesFinalLinesOnExit() throws {
        let queue = DispatchQueue(label: "io.blackwine.tests.log-batcher.session")
        let recorder = BatchRecorder()
        let batcher = LogLineBatcher(
            flushInterval: 10.0,
            maxBufferedLines: 400,
            deliveryQueue: queue
        ) { batch in
            recorder.record(batch)
        }

        let command = LaunchCommand(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf 'alpha\\nbeta\\ngamma\\n'"],
            waitsForChildProcesses: false
        )
        let session = LaunchSession(command: command)
        session.onLines = { lines in
            batcher.append(contentsOf: lines)
        }
        session.onStateChange = { state in
            if !state.isRunning {
                batcher.finish()
            }
        }

        try session.start()
        let finalState = session.waitUntilExit(timeout: 5.0)
        #expect(finalState == .exited(code: 0))

        queue.sync {}
        let allTexts = recorder.snapshot().flatMap { $0.map(\.text) }
        #expect(allTexts.contains("alpha"))
        #expect(allTexts.contains("beta"))
        #expect(allTexts.contains("gamma"))
        #expect(allTexts.contains { $0.contains("[blackwine]") })
    }
}
