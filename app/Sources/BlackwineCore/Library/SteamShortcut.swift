// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation
import zlib

/// Identity of an existing non-Steam shortcut. Steam owns its target, working
/// directory and launch options. Never rebuild those arguments or run the EXE.
public struct SteamShortcut: Codable, Hashable, Identifiable, Sendable {
    public let clientID: UUID
    public let prefixID: UUID
    public let id: UInt32
    public let name: String
    public let executableName: String
    // Detect reused IDs or a different local Steam user without persisting
    // private paths, account names or launch arguments in the app library.
    private let targetKey: Data

    public var gameID: UInt64 { (UInt64(id) << 32) | 0x02000000 }

    fileprivate init(client: UUID, prefix: UUID, owner: String, entry: SteamShortcutFile.Entry) {
        clientID = client
        prefixID = prefix
        id = entry.id
        name = entry.name
        // The UI only needs a file label. Some third-party writers include
        // extra arguments or a URL in the target field.
        let path = entry.target.split(separator: "\"", maxSplits: 1).first ?? ""
        let file = String(path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last ?? "")
        let suffix = (file as NSString).pathExtension.lowercased()
        executableName = !entry.target.contains("://") && ["exe", "bat", "cmd", "lnk"].contains(suffix) ? file : "Steam"
        let key = [owner, entry.target, entry.directory].joined(separator: "\0")
        targetKey = Data(SHA256.hash(data: Data(key.utf8)))
    }

    public enum Issue: Error, LocalizedError, Equatable, Sendable {
        case multipleUsers, invalidFile, unavailable, extraFiles

        public var errorDescription: String? {
            switch self {
            case .multipleUsers:
                L10n.t(en: "Multiple Steam users have shortcuts here. Open the game in Steam to choose the right account.",
                       es: "Hay accesos de varias cuentas. Abrí el juego desde Steam para elegir la cuenta correcta.")
            case .invalidFile:
                L10n.t(en: "The Steam shortcut list could not be read. Wait for Steam to save it and refresh.",
                       es: "No se pudo leer la lista de accesos. Esperá a que Steam la guarde y actualizá.")
            case .unavailable:
                L10n.t(en: "This Steam shortcut changed or is missing. Refresh the library or choose the shortcut again.",
                       es: "El acceso de Steam cambió o ya no está. Actualizá la biblioteca o volvé a elegir el acceso.")
            case .extraFiles:
                L10n.t(en: "This Steam shortcut cannot open additional files.",
                       es: "Este acceso de Steam no admite archivos adicionales.")
            }
        }
    }

    public struct Catalog: Equatable, Sendable {
        public let entries: [SteamShortcut]
        public let issue: Issue?
        init(_ entries: [SteamShortcut] = [], issue: Issue? = nil) {
            self.entries = entries
            self.issue = issue
        }
    }

    /// Resolve before preparing an app's original prefix. Headless shortcuts,
    /// the host and the CLI must honor the same binding as the main window.
    public func launchHeadless(library: AppLibrary, prefixes: PrefixManager, backend: WineBackend,
                               runtime: WineRuntime, logLevel: LogLevel, extraFiles: [URL]) throws -> Int32 {
        guard extraFiles.isEmpty else { throw Issue.extraFiles }
        guard let client = library.app(id: clientID), let prefix = prefixes.prefix(id: prefixID),
              let source = SteamLibrary(client: client, prefix: prefix, storageRoot: prefixes.storageRoot) else {
            throw Issue.unavailable
        }
        let action = SteamLibrary.Action.shortcut(self)
        let command = try source.command(for: action, backend: backend, runtime: runtime, logLevel: logLevel)
        let target = source.gameTarget(for: action)
        var events = SteamGameEvents(source: source, action: action)
        let session = LaunchSession(command: command)
        try session.start(capturingOutput: false)
        guard case .exited(let code) = session.waitForRootExitSynchronously() else { return 1 }
        guard code == 0, let target else { return code }

        // Finder and the CLI have no AppModel to own the game watch.
        let start = ContinuousClock.now
        var game = SteamGameSession()
        while !Task.isCancelled {
            let sample = target.candidates()
            game.observe(sample, elapsed: start.duration(to: .now),
                         steamReportedExit: sample?.isEmpty == true && events.finished())
            if game.phase == .unconfirmed { return code }
            if game.phase == .ended {
                guard let request = try source.shutdownRequest(backend: backend, runtime: runtime, logLevel: logLevel)
                else { return code }
                let quit = LaunchSession(command: request.command)
                try quit.start(capturingOutput: false)
                return quit.waitForRootExitSynchronously() == .exited(code: 0) ? code : 1
            }
            Thread.sleep(forTimeInterval: game.phase == .opening ? 1 : 3)
        }
        return code
    }
}

extension SteamLibrary {
    /// Only inspect the selected client's shortcuts. No login database, registry,
    /// game directory or user-provided shortcut target is opened.
    public func shortcuts(matching executable: URL? = nil) -> SteamShortcut.Catalog {
        readShortcuts(matching: executable) { _, _ in }
    }

    func shortcutPath(_ link: SteamShortcut) -> String? {
        var path: String?
        let catalog = readShortcuts(matching: nil) { shortcut, target in
            if shortcut == link { path = target }
        }
        return catalog.issue == nil ? path : nil
    }

    private func readShortcuts(matching executable: URL?, visit: (SteamShortcut, String) -> Void) -> SteamShortcut.Catalog {
        let users = root.appendingPathComponent("userdata")
        guard users.resolvingSymlinksInPath().path == users.path else { return .init(issue: .invalidFile) }
        var files: [(String, URL)] = []
        for user in children(users) {
            let token = user.lastPathComponent
            guard let number = UInt32(token), number > 0, String(number) == token else { continue }
            // Rebuild below the canonical root. Directory enumeration can return
            // /private/var/... for the same root Foundation resolved to /var/...
            let url = users.appendingPathComponent(token).appendingPathComponent("config/shortcuts.vdf")
            guard url.resolvingSymlinksInPath().path == url.path else { return .init(issue: .invalidFile) }
            if FileManager.default.fileExists(atPath: url.path) { files.append((token, url)) }
        }
        guard let (owner, file) = files.first else { return .init() }
        guard files.count == 1 else { return .init(issue: .multipleUsers) }
        guard let bytes = data(file, limit: 16 << 20),
              let entries = try? SteamShortcutFile.read(bytes) else { return .init(issue: .invalidFile) }
        // An EXE inside C: may also have been added through Wine's Z: drive.
        // Compare the complete path without opening any shortcut target. Two
        // shortcuts can intentionally use the same file with different options.
        let targets = executable.map {
            Set([windowsPath(for: $0), WineBackend.windowsPath(for: $0)].map(Self.pathKey))
        }
        let shortcuts = entries.compactMap { entry -> SteamShortcut? in
            if let targets, !targets.contains(Self.pathKey(entry.target)) { return nil }
            let shortcut = SteamShortcut(client: client.id, prefix: prefix.id, owner: owner, entry: entry)
            visit(shortcut, entry.target)
            return shortcut
        }
        return .init(shortcuts.sorted {
            let result = $0.name.localizedStandardCompare($1.name)
            return result == .orderedSame ? $0.id < $1.id : result == .orderedAscending
        })
    }

    private static func pathKey(_ path: String) -> String {
        path.replacingOccurrences(of: "/", with: "\\").precomposedStringWithCanonicalMapping.lowercased()
    }

    func validate(_ shortcut: SteamShortcut) throws {
        guard shortcut.clientID == client.id, shortcut.prefixID == prefix.id else { throw SteamShortcut.Issue.unavailable }
        let current = shortcuts()
        if let issue = current.issue { throw issue }
        guard current.entries.contains(shortcut) else { throw SteamShortcut.Issue.unavailable }
    }

    /// Use the selected client’s C: drive or Wine’s host mapping.
    public func windowsPath(for file: URL) -> String {
        let path = file.standardizedFileURL.path
        if path.hasPrefix(drive.path + "/") {
            return "C:" + path.dropFirst(drive.path.count).replacingOccurrences(of: "/", with: "\\")
        }
        return WineBackend.windowsPath(for: file)
    }
}

/// Binary KeyValues with literal, case-insensitive keys. Unknown nested objects
/// (including tags) cannot override fields on the shortcut itself.
enum SteamShortcutFile {
    struct Entry {
        let id: UInt32
        let name: String
        let target: String
        let directory: String
    }

    static func read(_ bytes: Data) throws -> [Entry] {
        try parse(bytes).entries
    }

    private static func parse(_ bytes: Data) throws -> (entries: [Entry], count: Int, end: Int) {
        var reader = Reader(bytes: bytes)
        guard try reader.byte() == 0, try reader.string().lowercased() == "shortcuts" else { throw invalid }
        var result: [Entry] = []
        var seen = Set<UInt32>()
        var count = 0
        var sequential = true
        while true {
            let tag = try reader.byte()
            if tag == 8 { break }
            guard tag == 0, count < 50_000, let index = UInt32(try reader.string()) else { throw invalid }
            if index != count { sequential = false }
            count += 1
            var record = Record()
            try reader.fields(depth: 0, record: &record)
            // Old entries without a Steam-assigned ID cannot safely be launched.
            guard let id = record.id, id & 0x80000000 != 0 else { continue }
            guard seen.insert(id).inserted else { throw invalid }
            guard !record.hidden, !record.name.isEmpty, !record.target.isEmpty,
                  record.name.utf8.count <= 2048,
                  !record.name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { continue }
            result.append(Entry(id: id, name: record.name, target: record.target, directory: record.directory))
        }
        let end = reader.index - 1
        // Steam for Windows also emits the terminator of the outer KeyValues
        // stream. Some writers stop at the end of the shortcuts object.
        if reader.index < bytes.count, try reader.byte() != 8 { throw invalid }
        guard reader.index == bytes.count else { throw invalid }
        return (result, sequential ? count : -1, end)
    }

    private static let invalid = SteamShortcut.Issue.invalidFile

    private struct Record {
        var id: UInt32?
        var name = ""
        var target = ""
        var directory = ""
        var hidden = false
    }

    private struct Reader {
        let bytes: Data
        var index = 0

        mutating func byte() throws -> UInt8 {
            guard index < bytes.count else { throw invalid }
            defer { index += 1 }
            return bytes[bytes.startIndex + index]
        }

        mutating func word() throws -> UInt32 {
            guard bytes.count - index >= 4 else { throw invalid }
            defer { index += 4 }
            return UInt32(littleEndian: bytes.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: index, as: UInt32.self)
            })
        }

        mutating func string() throws -> String {
            let start = bytes.startIndex + index
            guard let end = bytes[start...].firstIndex(of: 0), end - start <= 1 << 20 else { throw invalid }
            index = end - bytes.startIndex + 1
            return String(decoding: bytes[start..<end], as: UTF8.self)
        }

        mutating func fields(depth: Int, record: inout Record) throws {
            guard depth < 32 else { throw invalid }
            while true {
                let tag = try byte()
                if tag == 8 { return }
                let key = try string().lowercased()
                switch tag {
                case 0:
                    try fields(depth: depth + 1, record: &record)
                case 1:
                    let value = try string()
                    guard depth == 0 else { continue }
                    switch key {
                    case "appname": record.name = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    case "exe": record.target = value.trimmingCharacters(in: CharacterSet(charactersIn: " \""))
                    case "startdir": record.directory = value
                    default: break
                    }
                case 2:
                    let value = try word()
                    guard depth == 0 else { continue }
                    if key == "appid" {
                        guard record.id == nil else { throw invalid }
                        record.id = value
                    }
                    if key == "ishidden" { record.hidden = value != 0 }
                case 3, 4, 6: _ = try word()
                case 7, 10: _ = try word(); _ = try word()
                default: throw invalid
                }
            }
        }
    }
}

extension SteamShortcutFile {
    /// Insert one object before the root terminator. Keep all existing bytes,
    /// including unknown fields, tags, hidden games and the outer terminator.
    static func appending(to original: Data, name: String, path: String, directory: String) throws -> (Data, Entry) {
        let parsed = try parse(original)
        guard (0..<50_000).contains(parsed.count) else { throw invalid }
        let exe = "\"\(path)\""
        let key = Array((exe + name).utf8)
        let id = UInt32(truncatingIfNeeded: crc32(0, key, UInt32(key.count))) | 0x80000000
        var data = Data(original.prefix(parsed.end))
        func string(_ key: String, _ value: String) {
            data.append(contentsOf: "\u{01}\(key)\0\(value)\0".utf8)
        }
        func integer(_ key: String, _ value: UInt32) {
            data.append(contentsOf: "\u{02}\(key)\0".utf8)
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "\0\(parsed.count)\0".utf8)
        integer("appid", id)
        string("AppName", name)
        string("Exe", exe)
        string("StartDir", "\"\(directory)\"")
        for field in ["icon", "ShortcutPath", "LaunchOptions"] { string(field, "") }
        integer("IsHidden", 0)
        integer("AllowDesktopConfig", 1)
        integer("AllowOverlay", 1)
        for field in ["OpenVR", "Devkit", "LastPlayTime"] { integer(field, 0) }
        data.append(contentsOf: "\0tags\0\u{08}\u{08}".utf8)
        data.append(original.dropFirst(parsed.end))
        // Parsing again also rejects a collision with a hidden shortcut ID.
        guard data.count <= 16 << 20, let entry = try read(data).last,
              entry.id == id, entry.target == path, entry.name == name else { throw invalid }
        return (data, entry)
    }
}

extension SteamLibrary {
    public enum RegistrationError: LocalizedError, Equatable {
        case active, owner, target, duplicate, changed

        public var errorDescription: String? {
            switch self {
            case .active:
                L10n.t(en: "Quit Steam and its games, then try again. BlackWine won’t close them.",
                       es: "Salí de Steam y de sus juegos y volvé a intentar. BlackWine no los va a cerrar.")
            case .owner:
                L10n.t(en: "This Steam installation needs exactly one local user. Sign in once if needed.",
                       es: "Esta instalación de Steam necesita una sola cuenta local. Si todavía no entraste, iniciá sesión una vez.")
            case .target:
                L10n.t(en: "Check the game name and choose an existing Windows .exe.",
                       es: "Revisá el nombre del juego y elegí un .exe de Windows que exista.")
            case .duplicate:
                L10n.t(en: "This game has shortcuts already. Refresh and select one.",
                       es: "El juego ya tiene accesos. Actualizá y elegí uno.")
            case .changed:
                L10n.t(en: "Steam data changed. Refresh before trying again.",
                       es: "Cambiaron los datos de Steam. Actualizá antes de volver a intentar.")
            }
        }
    }

    /// Explicit, offline operation. Never quit Steam, edit a running client's
    /// cached catalog, or create a user directory on behalf of a new account.
    public func registerShortcut(name: String, executable: URL) throws -> SteamShortcut {
        try registerShortcut(name: name, executable: executable) {
            PrefixProcessInspector.processSnapshot(inPrefix: prefix.path.path)?.isEmpty == true
        }
    }

    private func writableCatalog() throws -> (String, URL) {
        let users = root.appendingPathComponent("userdata")
        let fm = FileManager.default
        guard users.resolvingSymlinksInPath().path == users.path,
              let accounts = try? fm.contentsOfDirectory(atPath: users.path).filter({
                  guard let id = UInt32($0) else { return false }
                  return id > 0 && id != UInt32.max
              }), accounts.count == 1, let owner = accounts.first,
              let id = UInt32(owner), String(id) == owner else { throw RegistrationError.owner }
        let config = users.appendingPathComponent(owner).appendingPathComponent("config")
        guard config.resolvingSymlinksInPath().path == config.path,
              (try? config.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw RegistrationError.owner
        }
        return (owner, config.appendingPathComponent("shortcuts.vdf"))
    }

    private func catalogBytes(_ file: URL) throws -> Data? {
        var info = stat()
        if lstat(file.path, &info) != 0 {
            guard errno == ENOENT else { throw SteamShortcut.Issue.invalidFile }
            return nil
        }
        // URL caches the old size. Read metadata afresh on each side of the idle check.
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              let bytes = data(URL(fileURLWithPath: file.path), limit: 16 << 20) else { throw SteamShortcut.Issue.invalidFile }
        return bytes
    }

    func registerShortcut(name: String, executable: URL, idle: () -> Bool) throws -> SteamShortcut {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = windowsPath(for: executable)
        guard executable.isFileURL, executable.pathExtension.lowercased() == "exe",
              !name.isEmpty, name.utf8.count <= 2048, path.utf8.count < 32_768,
              !executable.path.contains("\\"), !path.contains("\""),
              !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              executable.resolvingSymlinksInPath() != client.executableURL.resolvingSymlinksInPath(),
              (try? executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        else { throw RegistrationError.target }
        guard idle() else { throw RegistrationError.active }
        let (owner, file) = try writableCatalog()
        let fd = open(file.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw RegistrationError.changed }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw RegistrationError.changed }
        let before = try catalogBytes(file)
        let existing = shortcuts(matching: executable)
        if let error = existing.issue { throw error }
        guard existing.entries.isEmpty else { throw RegistrationError.duplicate }
        let empty = Data("\0shortcuts\0\u{08}\u{08}".utf8)
        let (after, entry) = try SteamShortcutFile.appending(to: before ?? empty, name: name, path: path,
            directory: windowsPath(for: executable.deletingLastPathComponent()))
        // Stage before rechecking so Steam cannot start during a long write
        // unnoticed. A directory lock coordinates BlackWine instances only.
        let staged = ".blackwine-\(UUID().uuidString).tmp"
        let output = openat(fd, staged, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { unlinkat(fd, staged, 0) }
        let handle = FileHandle(fileDescriptor: output, closeOnDealloc: true)
        try handle.write(contentsOf: after)
        try handle.synchronize()
        try handle.close()
        guard idle() else { throw RegistrationError.active }
        guard try writableCatalog().1 == file, try catalogBytes(file) == before else { throw RegistrationError.changed }
        let flags = before == nil ? UInt32(RENAME_EXCL) : 0
        guard renameatx_np(fd, staged, fd, file.lastPathComponent, flags) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return SteamShortcut(client: client.id, prefix: prefix.id, owner: owner, entry: entry)
    }
}
