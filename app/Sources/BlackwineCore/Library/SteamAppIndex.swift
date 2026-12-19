// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Only public app metadata. Ownership is not implied by an AppInfo record.
/// v42 is split into shards. v41 has one shared key table, v40 uses literal keys.
/// Format reference: https://github.com/xPaw/SteamAppInfo#appinfovdf
struct SteamAppIndex {
    struct Entry: Equatable, Sendable {
        let name: String
        let type: String
        var isGame: Bool { ["game", "demo", "beta"].contains(type) }
    }

    private(set) var entries: [UInt32: Entry] = [:]
    private(set) var incomplete = false

    mutating func read(_ data: Data, wanted: Set<UInt32>) {
        do {
            var file = Cursor(data)
            let magic = try file.word()
            try file.skip(4) // universe
            switch magic {
            case 0x0756442a:
                try readShard(&file, wanted: wanted)
            case 0x07564428, 0x07564429:
                try readLegacy(&file, indexed: magic == 0x07564429, wanted: wanted)
            default:
                throw Invalid.data
            }
        } catch {
            incomplete = true
        }
    }

    private mutating func readShard(_ file: inout Cursor, wanted: Set<UInt32>) throws {
        let shard = try file.word()
        let total = try file.word()
        guard shard < total, total <= 256 else { throw Invalid.data }
        let count = try file.size()
        let indexSize = try file.size()
        let keyCount = try file.size()
        let tableSize = try file.size()
        let payloadSize = try file.size()
        try file.skip(8)
        var index = try file.take(indexSize)
        var table = try file.take(tableSize)
        let payload = try file.take(payloadSize)
        guard count <= indexSize / 16 else { throw Invalid.data }
        let keys = try table.keys(count: keyCount)
        for _ in 0..<count {
            let id = try index.word()
            let offset = try index.size()
            let length = try index.size()
            try index.skip(try index.size()) // skip the complete variable length summary
            guard wanted.contains(id) else { continue }
            guard offset <= payloadSize, length <= payloadSize - offset, length >= 20 else {
                incomplete = true
                continue
            }
            var chunk = payload
            try chunk.skip(offset)
            var record = try chunk.take(length)
            try record.skip(20)
            recordEntry(id, record, keys)
        }
    }

    private mutating func readLegacy(_ file: inout Cursor, indexed: Bool, wanted: Set<UInt32>) throws {
        var keys: [String]?
        if indexed {
            let offset = try file.size()
            guard try file.word() == 0, offset >= file.position else { throw Invalid.data }
            var table = file
            try table.skip(offset - file.position)
            keys = try table.keys(count: table.size())
            file = try file.take(offset - file.position)
        }
        while file.position < file.end {
            let id = try file.word()
            if id == 0 { return }
            var record = try file.take(file.size())
            guard wanted.contains(id) else { continue }
            try record.skip(60)
            recordEntry(id, record, keys)
        }
    }

    private mutating func recordEntry(_ id: UInt32, _ record: Cursor, _ keys: [String]?) {
        do {
            var cursor = record
            if let entry = try cursor.common(keys: keys) {
                entries[id] = entry
            }
        } catch {
            incomplete = true
        }
    }

    private enum Invalid: Error { case data }

    /// All bounds apply to this individual record, including NUL terminators.
    private struct Cursor {
        let data: Data
        var position: Int
        var end: Int

        init(_ data: Data) {
            self.data = data
            position = data.startIndex
            end = data.endIndex
        }

        mutating func skip(_ count: Int) throws {
            guard count >= 0, count <= end - position else { throw Invalid.data }
            position += count
        }

        mutating func take(_ count: Int) throws -> Cursor {
            var part = self
            try skip(count)
            part.end = position
            return part
        }

        mutating func word() throws -> UInt32 {
            let start = position - data.startIndex
            try skip(4)
            return UInt32(littleEndian: data.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: start, as: UInt32.self)
            })
        }

        mutating func size() throws -> Int { Int(try word()) }

        mutating func string() throws -> String {
            guard let nul = data[position..<end].firstIndex(of: 0) else { throw Invalid.data }
            defer { position = nul + 1 }
            return String(decoding: data[position..<nul], as: UTF8.self)
        }

        mutating func keys(count: Int) throws -> [String] {
            guard count <= end - position, count <= 1_000_000 else { throw Invalid.data }
            return try (0..<count).map { _ in try string() }
        }

        mutating func common(keys: [String]?) throws -> Entry? {
            var path: [String] = []
            var name = ""
            var type = ""
            while position < end {
                let tag = data[position]
                position += 1
                if tag == 8 {
                    if path == ["appinfo", "common"] || path.isEmpty { break }
                    path.removeLast()
                    continue
                }
                let key: String
                if let keys {
                    let index = try size()
                    guard index < keys.count else { throw Invalid.data }
                    key = keys[index]
                } else {
                    key = try string()
                }
                switch tag {
                case 0:
                    guard path.count < 64 else { throw Invalid.data }
                    path.append(key)
                case 1:
                    let text = try string()
                    if path == ["appinfo", "common"] {
                        if key == "name" { name = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                        if key == "type" { type = text.lowercased() }
                        if !name.isEmpty, !type.isEmpty { return Entry(name: name, type: type) }
                    }
                case 2, 3, 4, 6: try skip(4)
                case 5:
                    while true {
                        try skip(2)
                        if data[position - 2] == 0 && data[position - 1] == 0 { break }
                    }
                case 7, 10: try skip(8)
                default: throw Invalid.data
                }
            }
            return nil
        }
    }
}
