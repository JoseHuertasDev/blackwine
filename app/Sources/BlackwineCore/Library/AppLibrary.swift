// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Persists installed and registered Windows applications.
public final class AppLibrary: @unchecked Sendable {
    private struct Document: Codable, Sendable {
        var version: Int = 1
        var apps: [WindowsApp] = []
    }

    private let store: JSONFileStore<Document>
    private let lock = NSLock()
    private var _apps: [WindowsApp]

    public init(fileURL: URL = AppSettings.supportDirectory.appendingPathComponent("library.json")) {
        self.store = JSONFileStore(fileURL: fileURL)
        self._apps = store.load(default: Document()).apps
    }

    public var apps: [WindowsApp] { lock.withLock { _apps } }

    public func app(id: UUID) -> WindowsApp? {
        lock.withLock { _apps.first { $0.id == id } }
    }

    @discardableResult
    public func reload() -> [WindowsApp] {
        lock.withLock {
            _apps = store.load(default: Document()).apps
            return _apps
        }
    }

    /// Reads `library.json` strictly, throwing if the file exists and contains malformed JSON.
    public func loadStrict() throws -> [WindowsApp] {
        try lock.withLock {
            let loaded = try store.loadStrict(default: Document()).apps
            _apps = loaded
            return loaded
        }
    }

    public func add(_ app: WindowsApp) throws {
        try lock.withLock {
            try mutateAcrossProcesses { current in
                current.append(app)
            }
        }
    }

    public func update(_ app: WindowsApp) throws {
        try lock.withLock {
            try mutateAcrossProcesses { current in
                guard let idx = current.firstIndex(where: { $0.id == app.id }) else { return }
                current[idx] = app
            }
        }
    }

    public func remove(id: UUID) throws {
        try lock.withLock {
            try mutateAcrossProcesses { current in
                current.removeAll { $0.id == id }
            }
        }
    }

    // Called under lock. Re-reads disk strictly under a cross-process file lock so concurrent CLI/GUI
    // writes never clobber each other and corrupt JSON is never silently overwritten.
    private func mutateAcrossProcesses(_ mutate: (inout [WindowsApp]) throws -> Void) throws {
        let supportDir = store.fileURL.deletingLastPathComponent()
        let saved: [WindowsApp] = try CoordinatedFileLock.withExclusiveLock(on: store.fileURL) {
            var current = try store.loadStrict(default: Document(apps: _apps)).apps
            try mutate(&current)
            try store.save(Document(apps: current))
            return current
        }
        _apps = saved
        StoreChangeNotifier.post(.library, supportDirectory: supportDir)
    }
}

public extension AppLibrary {
    /// Auto-discovered store games are read-only. Their IDs survive rescans.
    static func visible(saved: [WindowsApp], discovered: [WindowsApp]) -> [WindowsApp] {
        var seen = Set<UUID>()
        return (saved + discovered).filter { seen.insert($0.id).inserted }
    }

    static func canTrashEnvironment(of app: WindowsApp, prefix: WinePrefix, root: URL, entries: [WindowsApp]) -> Bool {
        let folder = prefix.path.resolvingSymlinksInPath()
        guard app.detectedStore == nil, app.prefixID == prefix.id, prefix.name != "Portable", prefix.sharedWindows != true,
              (try? prefix.path.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              folder.deletingLastPathComponent().path == root.resolvingSymlinksInPath().appendingPathComponent("Prefixes").path
        else { return false }
        return !entries.contains {
            $0.id != app.id && ($0.prefixID == prefix.id || $0.steamShortcut?.clientID == app.id ||
                $0.executableURL.resolvingSymlinksInPath().path.hasPrefix(folder.path + "/"))
        }
    }
}
