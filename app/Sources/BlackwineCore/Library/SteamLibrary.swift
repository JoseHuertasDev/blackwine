// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A Steam library is scoped to a registered client and its prefix, never the Mac's
/// default steam:// handler. AppInfo and artwork can include titles the user does not own.
public struct SteamLibrary: Sendable {
    public struct Game: Equatable, Sendable {
        public let id: UInt32
        public let name: String
        public let status: Status
        public let artwork: URL?

        public enum Status: Equatable, Sendable {
            case available, installed, downloading(Double?), external(SteamShortcut)
        }

        public var shortcut: SteamShortcut? {
            if case .external(let shortcut) = status { return shortcut }
            return nil
        }

        /// Keep even a matching numeric catalog ID and shortcut in distinct cells.
        public var gridID: UInt64 { shortcut?.gameID ?? UInt64(id) }

        public var action: Action {
            switch status {
            case .available: .install(id)
            case .installed: .play(id)
            case .downloading: .downloads
            case .external(let shortcut): .shortcut(shortcut)
            }
        }
    }

    public enum Action: Hashable, Sendable {
        case install(UInt32), play(UInt32), downloads, showClient, shortcut(SteamShortcut), shutdown

        var arguments: [String] {
            switch self {
            case .install(let id): ["steam://install/\(id)"]
            case .play(let id): ["-silent", "-applaunch", String(id)]
            case .downloads: ["steam://open/downloads"]
            case .showClient: ["steam://open/games"]
            case .shutdown: ["-shutdown"]
            case .shortcut(let shortcut): ["-silent", "--", "steam://rungameid/\(shortcut.gameID)"]
            }
        }
    }

    public struct Snapshot: Sendable, Equatable {
        public let games: [Game]
        public let incomplete: Bool
        public let shortcuts: SteamShortcut.Catalog
        fileprivate let excluded: Set<UInt32>

        /// Never infer ownership from a cache hit. Steam Community is authoritative
        /// for the web list. Locally installed games can also be shared or offline.
        public func library(owned: [UInt32: String]) -> [Game] {
            let local = Dictionary(uniqueKeysWithValues: games.map { ($0.id, $0) })
            var result = games.filter { $0.status != .available && owned[$0.id] == nil }
            for (id, name) in owned where id != 0 {
                let game = local[id]
                result.append(Game(id: id, name: name, status: game?.status ?? .available, artwork: game?.artwork))
            }
            result += shortcuts.entries.map { Game(id: $0.id, name: $0.name, status: .external($0), artwork: nil) }
            return result.sorted(by: SteamLibrary.alphabetical)
        }
    }

    let root: URL
    let drive: URL
    let client: WindowsApp
    let prefix: WinePrefix

    public init?(client: WindowsApp, prefix: WinePrefix, storageRoot: URL) {
        guard client.isSteamClient, client.steamShortcut == nil, client.prefixID == prefix.id else { return nil }
        let prefixes = storageRoot.resolvingSymlinksInPath().appendingPathComponent("Prefixes")
        let drive = prefix.driveC.resolvingSymlinksInPath()
        let executable = client.executableURL.resolvingSymlinksInPath()
        guard drive.path.hasPrefix(prefixes.path + "/"), drive.lastPathComponent == "drive_c",
              drive.deletingLastPathComponent().path == prefix.path.resolvingSymlinksInPath().path,
              executable.path.hasPrefix(drive.path + "/"),
              executable.lastPathComponent.lowercased() == "steam.exe",
              (try? executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        self.root = executable.deletingLastPathComponent()
        self.drive = drive
        self.client = client
        self.prefix = prefix
    }

    /// A one-shot request to the registered Windows client. The host shortcut
    /// rereads library.json and would silently drop these transient arguments.
    public func command(for action: Action, backend: WineBackend, runtime: WineRuntime, logLevel: LogLevel) throws -> LaunchCommand {
        try command(for: action) { target in
            try backend.launchCommand(for: target, prefix: prefix, runtime: runtime, logLevel: logLevel)
        }
    }

    func command(for action: Action, build: (WindowsApp) throws -> LaunchCommand) throws -> LaunchCommand {
        let exe = client.executableURL.resolvingSymlinksInPath()
        guard action != .install(0), action != .play(0), exe.deletingLastPathComponent().path == root.path,
              exe.lastPathComponent.lowercased() == "steam.exe",
              (try? exe.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw BlackwineError.launchFailed("Invalid Steam request")
        }
        if case .shortcut(let shortcut) = action { try validate(shortcut) }
        var target = client
        target.arguments = action.arguments
        target.workingDirectory = root
        var command = try build(target)
        guard command.environment["WINEPREFIX"] == prefix.path.path else { throw BlackwineError.prefixNotFound }
        // A running client handles the command over Steam IPC. A new client can
        // outlive the command indefinitely. Neither exit means the game is ready.
        command.arguments = ["start", "/unix", target.executableURL.path] + action.arguments
        command.waitsForChildProcesses = false
        return command
    }

    private static func alphabetical(_ lhs: Game, _ rhs: Game) -> Bool {
        let comparison = lhs.name.localizedStandardCompare(rhs.name)
        return comparison == .orderedSame ? lhs.gridID < rhs.gridID : comparison == .orderedAscending
    }

    /// A persistent client must not inherit two new logging pipes per button press.
    /// Only the exit status of Wine's start helper confirms the handoff.
    public static func send(_ command: LaunchCommand) async throws -> LaunchState {
        let session = LaunchSession(command: command)
        try session.start(capturingOutput: false)
        return await session.waitForRootExit()
    }

    private func insideDrive(_ url: URL) -> Bool {
        url.resolvingSymlinksInPath().path.hasPrefix(drive.path + "/")
    }

    func children(_ dir: URL) -> [URL] {
        guard insideDrive(dir) else { return [] }
        return (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                                            options: .skipsHiddenFiles))?.filter {
            (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
        } ?? []
    }

    func data(_ file: URL, limit: Int) -> Data? {
        guard insideDrive(file),
              let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let size = values.fileSize, size > 0, size <= limit,
              let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: size), data.count == size else { return nil }
        return data
    }

    private func text(_ url: URL) -> String? {
        data(url, limit: 4 * 1024 * 1024).map { String(decoding: $0, as: UTF8.self) }
    }

    func manifests(onInstalled: (UInt32, URL) -> Void = { _, _ in }) -> [UInt32: Game] {
        let main = root.appendingPathComponent("steamapps")
        var folders = Set([main])
        if let list = text(main.appendingPathComponent("libraryfolders.vdf")) {
            for path in StoreLibraryScanner.parseSteamLibraryPaths(fromVDF: list) {
                // Never follow Z: or libraries outside the selected laboratory.
                guard path.lowercased().hasPrefix("c:"),
                      let url = StoreLibraryScanner.resolveWindowsPath(path, in: prefix.path), insideDrive(url) else { continue }
                folders.insert(url.appendingPathComponent("steamapps"))
            }
        }
        var result: [UInt32: Game] = [:]
        for folder in folders {
            for file in children(folder) where file.pathExtension == "acf" {
                let stem = file.deletingPathExtension().lastPathComponent
                guard stem.hasPrefix("appmanifest_"), let id = UInt32(stem.dropFirst("appmanifest_".count)),
                      id > 0, id != 228980, let content = text(file) else { continue }
                let fields = StoreLibraryScanner.parseKeyValuePairs(content)
                guard fields["appid"] == String(id), let name = fields["name"], !name.isEmpty,
                      let flags = fields["stateflags"].flatMap(UInt32.init),
                      let dir = fields["installdir"], !dir.isEmpty, dir != ".", dir != "..",
                      !dir.contains("/"), !dir.contains("\\") else { continue }
                let installed = folder.appendingPathComponent("common").appendingPathComponent(dir)
                let status: Game.Status
                if flags & 4 != 0, insideDrive(installed), (try? installed.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    status = .installed
                    onInstalled(id, installed)
                } else if flags & (2 | 256 | 512 | 1024 | 1048576 | 2097152 | 4194304) != 0 {
                    let bytes = fields["bytesdownloaded"].flatMap(UInt64.init) ?? 0
                    let total = fields["bytestodownload"].flatMap(UInt64.init) ?? 0
                    status = .downloading(total > 0 ? min(1, Double(bytes) / Double(total)) : nil)
                } else { continue }
                if result[id]?.status != .installed {
                    result[id] = Game(id: id, name: name, status: status, artwork: nil)
                }
            }
        }
        return result
    }

    public func scan() throws -> Snapshot {
        let cache = root.appendingPathComponent("appcache")
        let covers = cache.appendingPathComponent("librarycache")
        let installed = manifests()
        var wanted = Set(installed.keys)
        for url in children(covers) {
            let parts = url.lastPathComponent.split(separator: "_", maxSplits: 1)
            guard let token = parts.first, let id = UInt32(token), id > 0,
                  parts.count == 1 || parts.last?.hasPrefix("library_") == true else { continue }
            wanted.insert(id)
        }
        var index = SteamAppIndex()
        var incomplete = false
        let shards = children(cache.appendingPathComponent("appinfo")).filter {
            let name = $0.lastPathComponent
            return name.hasPrefix("appinfo_") && name.hasSuffix(".vdf") && name.count == 14
                && name.dropFirst(8).prefix(2).allSatisfy(\.isHexDigit)
        }
        if !wanted.isEmpty {
            let files = shards.isEmpty ? [cache.appendingPathComponent("appinfo.vdf")] : shards
            for file in files {
                try Task.checkCancellation()
                guard let bytes = data(file, limit: shards.isEmpty ? 512 << 20 : 64 << 20) else {
                    incomplete = true
                    continue
                }
                index.read(bytes, wanted: wanted)
            }
        }
        var games = [Game]()
        var excluded = Set<UInt32>()
        for id in wanted {
            try Task.checkCancellation()
            let metadata = index.entries[id]
            if let metadata, !metadata.isGame { excluded.insert(id); continue }
            guard let name = installed[id]?.name ?? metadata?.name else {
                incomplete = true
                continue
            }
            games.append(Game(id: id, name: name, status: installed[id]?.status ?? .available,
                              artwork: covers.appendingPathComponent(String(id))))
        }
        return Snapshot(games: games.sorted(by: Self.alphabetical), incomplete: incomplete || index.incomplete,
                        shortcuts: shortcuts(), excluded: excluded)
    }

    /// Recheck only the small installation manifests while Steam is downloading.
    public func updatingInstalls(in snapshot: Snapshot) -> Snapshot {
        var changes = manifests().filter { !snapshot.excluded.contains($0.key) }
        var games = snapshot.games.map { game in
            let state = changes.removeValue(forKey: game.id)?.status ?? .available
            return Game(id: game.id, name: game.name, status: state, artwork: game.artwork)
        }
        games.append(contentsOf: changes.values)
        if !changes.isEmpty { games.sort(by: Self.alphabetical) }
        return Snapshot(games: games, incomplete: snapshot.incomplete, shortcuts: snapshot.shortcuts, excluded: snapshot.excluded)
    }

    /// Called lazily for visible cells, off the UI thread. New Steam releases may
    /// place a different content hash before each asset's filename.
    public func cover(for game: Game) -> URL? {
        guard let dir = game.artwork, insideDrive(dir) else { return nil }
        let top = children(dir)
        let nested = top.filter { [32, 40, 64].contains($0.lastPathComponent.count) && $0.lastPathComponent.allSatisfy(\.isHexDigit) }
        let files = (top + nested.flatMap(children)).filter {
            ["jpg", "jpeg", "png", "webp"].contains($0.pathExtension.lowercased())
        }
        for key in ["library_600x900", "library_capsule", "library_header", "header"] {
            if let file = files.first(where: { $0.lastPathComponent.lowercased().hasPrefix(key) }) { return file }
            let flat = dir.deletingLastPathComponent().appendingPathComponent("\(game.id)_\(key).jpg")
            if insideDrive(flat), FileManager.default.fileExists(atPath: flat.path) { return flat }
        }
        return nil
    }
}
