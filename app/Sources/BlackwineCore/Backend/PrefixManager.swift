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

    @discardableResult
    public func reload() -> [WinePrefix] {
        lock.withLock {
            _prefixes = store.load(default: [])
            return _prefixes
        }
    }

    /// Reads `prefixes.json` strictly, throwing if the file exists and contains malformed JSON.
    public func loadStrict() throws -> [WinePrefix] {
        try lock.withLock {
            let loaded = try store.loadStrict(default: [])
            _prefixes = loaded
            return loaded
        }
    }

    public func prefix(id: UUID) -> WinePrefix? {
        lock.withLock { _prefixes.first { $0.id == id } }
    }

    public func createPrefix(name: String, runtimeID: String?) throws -> WinePrefix {
        try lock.withLock { try createPrefixLocked(name: name, runtimeID: runtimeID) }
    }

    private func mergedWithDiskLocked() throws -> [WinePrefix] {
        guard FileManager.default.fileExists(atPath: store.fileURL.path) else { return _prefixes }
        let onDisk = try store.loadStrict(default: _prefixes)
        let inMemoryByID = Dictionary(uniqueKeysWithValues: _prefixes.map { ($0.id, $0) })
        return onDisk.map { diskItem in
            if let mem = inMemoryByID[diskItem.id],
               mem.name == diskItem.name,
               mem.path == diskItem.path,
               mem.runtimeID == diskItem.runtimeID,
               mem.sharedWindows == diskItem.sharedWindows {
                return mem
            }
            return diskItem
        }
    }

    private func createPrefixLocked(name: String, runtimeID: String?, shared: Bool = false) throws -> WinePrefix {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = UUID()
        let slug = Self.slug(trimmed.isEmpty ? "app" : trimmed)
        let path = storageRoot.appendingPathComponent("Prefixes/\(slug)-\(id.uuidString.prefix(8))", isDirectory: true)
        var prefix = WinePrefix(id: id, name: trimmed.isEmpty ? "App" : trimmed, path: path, runtimeID: runtimeID)
        if shared { prefix.sharedWindows = true }
        let updated: [WinePrefix] = try CoordinatedFileLock.withExclusiveLock(on: store.fileURL) {
            var current = try mergedWithDiskLocked()
            do {
                try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            } catch {
                throw BlackwineError.persistenceFailed(error.localizedDescription)
            }
            current.append(prefix)
            try store.save(current)
            return current
        }
        _prefixes = updated
        StoreChangeNotifier.post(.prefixes, supportDirectory: storageRoot)
        return prefix
    }

    public func sharedWindowsPrefix(runtimeID: String?) throws -> WinePrefix {
        try lock.withLock {
            let result: WinePrefix = try CoordinatedFileLock.withExclusiveLock(on: store.fileURL) {
                var current = try mergedWithDiskLocked()
                if let shared = current.first(where: { $0.sharedWindows == true }) {
                    _prefixes = current
                    return shared
                }

                // Reuse a registered Steam installation so games can find the existing client.
                let steam = current.firstIndex {
                    $0.isInitialized() && FileManager.default.fileExists(
                        atPath: $0.driveC.appendingPathComponent("Program Files (x86)/Steam/steam.exe").path
                    )
                }
                guard let index = steam ?? current.firstIndex(where: { $0.name == "Portable" }) else {
                    let id = UUID()
                    let path = storageRoot.appendingPathComponent("Prefixes/windows-\(id.uuidString.prefix(8))", isDirectory: true)
                    do {
                        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
                    } catch {
                        throw BlackwineError.persistenceFailed(error.localizedDescription)
                    }
                    var prefix = WinePrefix(id: id, name: "Windows", path: path, runtimeID: runtimeID)
                    prefix.sharedWindows = true
                    current.append(prefix)
                    try store.save(current)
                    _prefixes = current
                    StoreChangeNotifier.post(.prefixes, supportDirectory: storageRoot)
                    return prefix
                }
                current[index].sharedWindows = true
                try store.save(current)
                _prefixes = current
                StoreChangeNotifier.post(.prefixes, supportDirectory: storageRoot)
                return current[index]
            }
            return result
        }
    }

    public func launchPrefix(for app: WindowsApp, runtimeID: String?) throws -> WinePrefix {
        if let id = app.prefixID, let previous = prefix(id: id) {
            if previous.sharedWindows == true { return previous }
            let executablePath = app.executableURL.resolvingSymlinksInPath().path
            let installedPath = previous.driveC.resolvingSymlinksInPath().path
            // An older installed program may depend on its original registry and C: paths.
            if executablePath.hasPrefix(installedPath + "/") { return previous }
        }
        return try sharedWindowsPrefix(runtimeID: runtimeID)
    }

    /// Resolves the prefix that `launchPrefix(for:runtimeID:)` would select without creating
    /// directories or writing `prefixes.json` (used by `--dry-run`).
    public func previewLaunchPrefix(for app: WindowsApp, runtimeID: String?) throws -> WinePrefix {
        let current = try loadStrict()
        if let id = app.prefixID, let previous = current.first(where: { $0.id == id }) {
            if previous.sharedWindows == true { return previous }
            let executablePath = app.executableURL.resolvingSymlinksInPath().path
            let installedPath = previous.driveC.resolvingSymlinksInPath().path
            if executablePath.hasPrefix(installedPath + "/") { return previous }
        }
        if let shared = current.first(where: { $0.sharedWindows == true }) {
            return shared
        }
        let steam = current.first {
            $0.isInitialized() && FileManager.default.fileExists(
                atPath: $0.driveC.appendingPathComponent("Program Files (x86)/Steam/steam.exe").path
            )
        }
        if let existing = steam ?? current.first(where: { $0.name == "Portable" }) {
            return existing
        }
        var virtual = WinePrefix(
            name: "Windows",
            path: storageRoot.appendingPathComponent("Prefixes/windows-uninitialized", isDirectory: true),
            runtimeID: runtimeID
        )
        virtual.sharedWindows = true
        return virtual
    }

    public func trashPrefix(id: UUID) throws {
        let target: WinePrefix? = lock.withLock { _prefixes.first { $0.id == id } }
        guard let prefix = target, prefix.sharedWindows != true else { throw BlackwineError.prefixNotFound }
        if FileManager.default.fileExists(atPath: prefix.path.path) {
            try FileManager.default.trashItem(at: prefix.path, resultingItemURL: nil)
        }
        try lock.withLock {
            let updated: [WinePrefix] = try CoordinatedFileLock.withExclusiveLock(on: store.fileURL) {
                var current = try mergedWithDiskLocked()
                current.removeAll { $0.id == id }
                try store.save(current)
                return current
            }
            _prefixes = updated
            StoreChangeNotifier.post(.prefixes, supportDirectory: storageRoot)
        }
    }

    public static func slug(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let mapped = name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(mapped).split(separator: "-").joined(separator: "-")
        let result = String(collapsed.prefix(40)).lowercased()
        return result.isEmpty ? "app" : result
    }

    /// Mounted, local, browsable, writable macOS volumes under `/Volumes/` (external SSDs/HDDs,
    /// SD cards, and secondary data partitions) that Wine's DiskArbitration `mountmgr` skips
    /// because macOS marks fixed-media external drives with `DAMediaRemovable = false`.
    public static func writableExternalVolumes(fileManager: FileManager = .default) -> [URL] {
        let keys: [URLResourceKey] = [
            .volumeIsLocalKey,
            .volumeIsBrowsableKey,
            .volumeIsReadOnlyKey,
        ]
        guard let mounted = fileManager.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) else {
            return []
        }
        var seen = Set<String>()
        var result: [URL] = []
        for url in mounted {
            let standardized = url.standardizedFileURL
            let path = standardized.path
            guard path.hasPrefix("/Volumes/"), path != "/Volumes", path != "/Volumes/" else { continue }
            guard let rv = try? standardized.resourceValues(forKeys: Set(keys)),
                  rv.volumeIsLocal == true,
                  rv.volumeIsBrowsable == true,
                  rv.volumeIsReadOnly != true else {
                continue
            }
            if seen.insert(path).inserted {
                result.append(standardized)
            }
        }
        return result.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// Ensures every writable mounted external volume under `/Volumes/` has a stable fixed-drive
    /// letter (`D:`–`Y:`) inside `prefix/dosdevices/` so Windows installers and game launchers see
    /// the drive's real free space and treat it as `DRIVE_FIXED`.
    ///
    /// Preserves existing drive letters (including letters reserved for temporarily unplugged
    /// external volumes and `mountmgr`-owned `x::` device links) so installed paths never shift.
    @discardableResult
    public static func syncExternalVolumes(
        in prefix: WinePrefix,
        volumes: [URL]? = nil,
        fileManager: FileManager = .default
    ) -> [Character: URL] {
        let dosdevices = prefix.path.appendingPathComponent("dosdevices", isDirectory: true)
        var isDir: ObjCBool = false
        if !fileManager.fileExists(atPath: dosdevices.path, isDirectory: &isDir) {
            guard prefix.isInitialized() else { return [:] }
            do {
                try fileManager.createDirectory(at: dosdevices, withIntermediateDirectories: true)
            } catch {
                return [:]
            }
        } else if !isDir.boolValue {
            return [:]
        }

        let entries = (try? fileManager.contentsOfDirectory(atPath: dosdevices.path)) ?? []
        var deviceOwnedLetters = Set<Character>()
        for entry in entries where entry.count == 3 && entry.hasSuffix("::") {
            if let ch = entry.lowercased().first, ch >= "a", ch <= "z" {
                deviceOwnedLetters.insert(ch)
            }
        }

        var usedLetters: Set<Character> = ["c", "z"]
        usedLetters.formUnion(deviceOwnedLetters)

        var existingByTarget: [String: Character] = [:]
        var staleExternalLetters: [Character] = []

        for entry in entries.sorted() where entry.count == 2 && entry.hasSuffix(":") {
            guard let letter = entry.lowercased().first, letter >= "a", letter <= "z",
                  letter != "c", letter != "z" else { continue }
            usedLetters.insert(letter)

            let linkURL = dosdevices.appendingPathComponent(entry)
            guard let rawDest = try? fileManager.destinationOfSymbolicLink(atPath: linkURL.path) else { continue }
            let resolvedURL: URL = rawDest.hasPrefix("/")
                ? URL(fileURLWithPath: rawDest).standardizedFileURL
                : dosdevices.appendingPathComponent(rawDest).standardizedFileURL
            let targetPath = resolvedURL.path

            if existingByTarget[targetPath] == nil {
                existingByTarget[targetPath] = letter
            }
            if !deviceOwnedLetters.contains(letter),
               targetPath.hasPrefix("/Volumes/"),
               !fileManager.fileExists(atPath: targetPath) {
                staleExternalLetters.append(letter)
            }
        }

        let targetVolumes = volumes ?? writableExternalVolumes(fileManager: fileManager)
        let candidateLetters = Array("defghijklmnopqrstuvwxy")
        var mapped: [Character: URL] = [:]

        for volume in targetVolumes {
            let standardized = volume.standardizedFileURL
            let targetPath = standardized.path
            guard !targetPath.isEmpty, targetPath != "/" else { continue }

            if let existing = existingByTarget[targetPath] {
                mapped[existing] = standardized
                continue
            }

            let chosenLetter: Character?
            if let free = candidateLetters.first(where: { !usedLetters.contains($0) }) {
                chosenLetter = free
            } else if !staleExternalLetters.isEmpty {
                let recycled = staleExternalLetters.removeFirst()
                let staleLink = dosdevices.appendingPathComponent("\(recycled):")
                try? fileManager.removeItem(at: staleLink)
                chosenLetter = recycled
            } else {
                chosenLetter = nil
            }

            guard let letter = chosenLetter else { break }
            let linkURL = dosdevices.appendingPathComponent("\(letter):")
            do {
                try fileManager.createSymbolicLink(atPath: linkURL.path, withDestinationPath: targetPath)
                usedLetters.insert(letter)
                existingByTarget[targetPath] = letter
                mapped[letter] = standardized
            } catch {
                continue
            }
        }

        return mapped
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
