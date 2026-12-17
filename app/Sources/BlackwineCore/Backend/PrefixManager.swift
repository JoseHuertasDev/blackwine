// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Manages isolated Windows containers (Wine prefixes) without exposing Wine jargon to end users.
public final class PrefixManager: @unchecked Sendable {
    public let storageRoot: URL
    private let store: JSONFileStore<[WinePrefix]>
    private let lock = NSLock()
    private var _prefixes: [WinePrefix]

    public init(storageRoot: URL = AppSettings.supportDirectory) {
        self.storageRoot = storageRoot
        self.store = JSONFileStore(fileURL: storageRoot.appendingPathComponent("prefixes.json"))
        self._prefixes = store.load(default: [])
    }

    public var allPrefixes: [WinePrefix] { lock.withLock { _prefixes } }

    public func prefix(id: UUID) -> WinePrefix? {
        lock.withLock { _prefixes.first { $0.id == id } }
    }

    public func createPrefix(name: String, runtimeID: String?) throws -> WinePrefix {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = UUID()
        let slug = Self.slug(trimmed.isEmpty ? "app" : trimmed)
        let path = storageRoot.appendingPathComponent("Prefixes/\(slug)-\(id.uuidString.prefix(8))", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        } catch {
            throw BlackwineError.persistenceFailed(error.localizedDescription)
        }
        let prefix = WinePrefix(id: id, name: trimmed.isEmpty ? "App" : trimmed, path: path, runtimeID: runtimeID)
        try lock.withLock {
            _prefixes.append(prefix)
            try store.save(_prefixes)
        }
        return prefix
    }

    /// Returns (or creates) a shared lightweight container for one-off portable `.exe` launches.
    public func sharedPortablePrefix(runtimeID: String?) throws -> WinePrefix {
        if let existing = lock.withLock({ _prefixes.first { $0.name == "Portable" } }) {
            return existing
        }
        return try createPrefix(name: "Portable", runtimeID: runtimeID)
    }

    public func trashPrefix(id: UUID) throws {
        let target: WinePrefix? = lock.withLock { _prefixes.first { $0.id == id } }
        guard let prefix = target else { throw BlackwineError.prefixNotFound }
        if FileManager.default.fileExists(atPath: prefix.path.path) {
            try FileManager.default.trashItem(at: prefix.path, resultingItemURL: nil)
        }
        try lock.withLock {
            _prefixes.removeAll { $0.id == id }
            try store.save(_prefixes)
        }
    }

    public static func slug(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let mapped = name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(mapped).split(separator: "-").joined(separator: "-")
        let result = String(collapsed.prefix(40)).lowercased()
        return result.isEmpty ? "app" : result
    }

    /// Removes stale `*.crash` markers left inside Windows `%LOCALAPPDATA%\Temp` folders after an
    /// unclean exit so engine safe-mode launchers do not misfire on the next launch.
    @discardableResult
    public static func clearStaleCrashMarkers(in prefix: WinePrefix, fileManager: FileManager = .default) -> Int {
        let usersDir = prefix.driveC.appendingPathComponent("users", isDirectory: true)
        guard let users = try? fileManager.contentsOfDirectory(
            at: usersDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var removed = 0
        for userDir in users {
            let isDir = (try? userDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
            let tempDir = userDir
                .appendingPathComponent("AppData", isDirectory: true)
                .appendingPathComponent("Local", isDirectory: true)
                .appendingPathComponent("Temp", isDirectory: true)
            guard let items = try? fileManager.contentsOfDirectory(
                at: tempDir,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for item in items where item.pathExtension.caseInsensitiveCompare("crash") == .orderedSame {
                let isRegular = (try? item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? true
                guard isRegular else { continue }
                if (try? fileManager.removeItem(at: item)) != nil {
                    removed += 1
                }
            }
        }
        return removed
    }

    /// Ensures modern Windows ClearType font smoothing defaults in `user.reg` so small UI fonts stay
    /// antialiased at 96 DPI (non-Retina mode) and DirectWrite/CEF apps (like Steam) enable ClearType.
    /// Respects an explicit `"FontSmoothing"="0"` opt-out and never alters `RetinaMode` or `LogPixels`.
    @discardableResult
    public static func ensureFontSmoothingDefaults(in prefix: WinePrefix) -> Bool {
        let userReg = prefix.path.appendingPathComponent("user.reg")
        guard FileManager.default.fileExists(atPath: userReg.path),
              var content = try? String(contentsOf: userReg, encoding: .utf8)
        else { return false }

        let desktopSection = "[Control Panel\\\\Desktop]"
        if registryValue(in: content, section: desktopSection, key: "\"FontSmoothing\"") == "\"0\"" {
            return false
        }

        let original = content
        let timestamp = Int(Date().timeIntervalSince1970)
        content = upsertRegistryValue(
            in: content,
            section: desktopSection,
            key: "\"FontSmoothing\"",
            value: "\"2\"",
            replaceIfCurrentIn: [],
            timestamp: timestamp
        )
        content = upsertRegistryValue(
            in: content,
            section: desktopSection,
            key: "\"FontSmoothingType\"",
            value: "dword:00000002",
            replaceIfCurrentIn: ["dword:00000001"],
            timestamp: timestamp
        )
        content = upsertRegistryValue(
            in: content,
            section: desktopSection,
            key: "\"FontSmoothingOrientation\"",
            value: "dword:00000001",
            replaceIfCurrentIn: [],
            timestamp: timestamp
        )
        content = upsertRegistryValue(
            in: content,
            section: desktopSection,
            key: "\"FontSmoothingGamma\"",
            value: "dword:00000578",
            replaceIfCurrentIn: ["dword:00000000"],
            timestamp: timestamp
        )

        guard content != original else { return false }
        try? content.write(to: userReg, atomically: true, encoding: .utf8)
        return true
    }

    private static func registryValue(in content: String, section: String, key: String) -> String? {
        let lines = content.components(separatedBy: "\n")
        var inSection = false
        let prefix = key.lowercased() + "="
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") {
                inSection = trimmed.lowercased().hasPrefix(section.lowercased())
                continue
            }
            if inSection && trimmed.lowercased().hasPrefix(prefix) {
                return String(trimmed.dropFirst(prefix.count))
            }
        }
        return nil
    }

    private static func upsertRegistryValue(
        in content: String,
        section: String,
        key: String,
        value: String,
        replaceIfCurrentIn replaceable: Set<String>,
        timestamp: Int
    ) -> String {
        var lines = content.components(separatedBy: "\n")
        var sectionStart: Int?
        var sectionEnd = lines.count
        let sectionLower = section.lowercased()
        let keyPrefix = key.lowercased() + "="
        let replaceableLower = Set(replaceable.map { $0.lowercased() })

        for i in lines.indices {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") {
                if sectionStart != nil {
                    sectionEnd = i
                    break
                }
                if trimmed.lowercased().hasPrefix(sectionLower) {
                    sectionStart = i
                }
            } else if sectionStart != nil && trimmed.lowercased().hasPrefix(keyPrefix) {
                let current = String(trimmed.dropFirst(keyPrefix.count)).lowercased()
                if replaceableLower.contains(current) {
                    lines[i] = "\(key)=\(value)"
                    return lines.joined(separator: "\n")
                }
                return content
            }
        }

        let entry = "\(key)=\(value)"
        if let start = sectionStart {
            var insertAt = sectionEnd
            while insertAt > start + 1 && lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty {
                insertAt -= 1
            }
            lines.insert(entry, at: insertAt)
            return lines.joined(separator: "\n")
        }

        var result = content
        if !result.isEmpty && !result.hasSuffix("\n") { result += "\n" }
        if !result.isEmpty && !result.hasSuffix("\n\n") { result += "\n" }
        result += "\(section) \(timestamp)\n\(entry)\n"
        return result
    }
}
