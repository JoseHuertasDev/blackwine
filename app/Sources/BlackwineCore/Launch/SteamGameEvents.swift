// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Steam also starts games from its own window, and short-lived games can
/// disappear between process samples. Only match new, paired Windows PID
/// events. Never use these PIDs as macOS process identifiers.
public struct SteamGameEvents: Sendable {
    private let file: URL
    private let gameID: UInt64?
    private var offset: UInt64
    private var running = [UInt64: Set<UInt32>]()
    private var ended = false

    public init(source: SteamLibrary, action: SteamLibrary.Action) {
        file = source.root.appendingPathComponent("logs/gameprocess_log.txt")
        switch action {
        case .play(let id): gameID = UInt64(id)
        case .shortcut(let shortcut): gameID = shortcut.gameID
        default: gameID = nil
        }
        offset = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(UInt64.init) ?? 0
    }

    public mutating func finished() -> Bool {
        guard file.resolvingSymlinksInPath().path == file.path,
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        do {
            let size = try handle.seekToEnd()
            if size < offset || size - offset > 256 * 1024 {
                offset = size
                running.removeAll()
                ended = false
                return false
            }
            if size == offset { return ended }
            try handle.seek(toOffset: offset)
            guard let data = try handle.read(upToCount: Int(size - offset)),
                  let last = data.lastIndex(of: 10) else { return false }
            offset += UInt64(last + 1)
            for line in String(decoding: data[...last], as: UTF8.self).split(whereSeparator: \.isNewline) {
                let fields = line.split(separator: " ", maxSplits: 9)
                guard fields.count >= 9, fields[0].hasPrefix("["), fields[1].hasSuffix("]"),
                      fields[2] == "AppID", let id = UInt64(fields[3]),
                      gameID == nil || id == gameID else { continue }
                if fields[4...5] == ["adding", "PID"], let pid = UInt32(fields[6]) {
                    running[id, default: []].insert(pid)
                    ended = false
                } else if fields[4...7] == ["no", "longer", "tracking", "PID"],
                          fields[8].hasSuffix(","), let pid = UInt32(fields[8].dropLast()),
                          running[id]?.remove(pid) != nil {
                    if running[id]?.isEmpty == true { running[id] = nil }
                    ended = running.isEmpty
                }
            }
            return ended && offset == size
        } catch { return false }
    }

    /// Reset the grace period if Steam hands off to another process.
    public mutating func waitForLastExit() async throws {
        while true {
            try await Task.sleep(for: .seconds(3))
            guard finished() else { continue }
            try await Task.sleep(for: .seconds(10))
            if finished() { return }
        }
    }
}
