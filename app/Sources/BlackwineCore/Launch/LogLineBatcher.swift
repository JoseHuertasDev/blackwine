// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Coalesces log lines and delivers them in batches on a serial queue to avoid per-line
/// main-actor hops and collection copies during high-output sessions.
public final class LogLineBatcher: @unchecked Sendable {
    private let lock = NSLock()
    private let flushInterval: TimeInterval
    private let maxBufferedLines: Int
    private let deliveryQueue: DispatchQueue
    private let onFlush: @Sendable ([LogLine]) -> Void

    private var pending: [LogLine] = []
    private var scheduledFlush: DispatchWorkItem?
    private var flushGeneration: UInt64 = 0
    private var passThroughAfterFinish = false

    public init(
        flushInterval: TimeInterval = 0.2,
        maxBufferedLines: Int = 400,
        deliveryQueue: DispatchQueue = .main,
        onFlush: @escaping @Sendable ([LogLine]) -> Void
    ) {
        self.flushInterval = max(0, flushInterval)
        self.maxBufferedLines = max(0, maxBufferedLines)
        self.deliveryQueue = deliveryQueue
        self.onFlush = onFlush
    }

    deinit {
        lock.withLock {
            flushGeneration &+= 1
            scheduledFlush?.cancel()
            scheduledFlush = nil
        }
    }

    public func append(_ line: LogLine) {
        append(contentsOf: [line])
    }

    public func append(contentsOf lines: [LogLine]) {
        guard !lines.isEmpty else { return }
        lock.withLock {
            if passThroughAfterFinish || flushInterval == 0 {
                let batch = maxBufferedLines > 0 && lines.count > maxBufferedLines
                    ? Array(lines.suffix(maxBufferedLines))
                    : lines
                enqueueLocked(batch)
                return
            }

            pending.append(contentsOf: lines)
            if maxBufferedLines > 0 && pending.count > maxBufferedLines {
                pending.removeFirst(pending.count - maxBufferedLines)
            }

            if scheduledFlush == nil {
                flushGeneration &+= 1
                let expectedGeneration = flushGeneration
                let workItem = DispatchWorkItem { [weak self] in
                    self?.flushFromTimer(generation: expectedGeneration)
                }
                scheduledFlush = workItem
                deliveryQueue.asyncAfter(deadline: .now() + flushInterval, execute: workItem)
            }
        }
    }

    /// Flushes all currently buffered lines immediately onto `deliveryQueue`.
    public func flush() {
        lock.withLock {
            flushGeneration &+= 1
            scheduledFlush?.cancel()
            scheduledFlush = nil
            drainAndEnqueueLocked()
        }
    }

    /// Flushes all buffered lines on process exit and delivers any late trailing lines immediately.
    public func finish() {
        lock.withLock {
            passThroughAfterFinish = true
            flushGeneration &+= 1
            scheduledFlush?.cancel()
            scheduledFlush = nil
            drainAndEnqueueLocked()
        }
    }

    private func flushFromTimer(generation: UInt64) {
        let batch: [LogLine] = lock.withLock {
            guard generation == flushGeneration else { return [] }
            scheduledFlush = nil
            guard !pending.isEmpty else { return [] }
            let drained = pending
            pending.removeAll(keepingCapacity: true)
            return drained
        }
        if !batch.isEmpty {
            onFlush(batch)
        }
    }

    private func drainAndEnqueueLocked() {
        guard !pending.isEmpty else { return }
        let drained = pending
        pending.removeAll(keepingCapacity: false)
        enqueueLocked(drained)
    }

    private func enqueueLocked(_ batch: [LogLine]) {
        let handler = onFlush
        deliveryQueue.async {
            handler(batch)
        }
    }
}
