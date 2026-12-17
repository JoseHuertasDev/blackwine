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

    public func add(_ app: WindowsApp) throws {
        try lock.withLock {
            _apps.append(app)
            try store.save(Document(apps: _apps))
        }
    }

    public func update(_ app: WindowsApp) throws {
        try lock.withLock {
            guard let idx = _apps.firstIndex(where: { $0.id == app.id }) else { return }
            _apps[idx] = app
            try store.save(Document(apps: _apps))
        }
    }

    public func remove(id: UUID) throws {
        try lock.withLock {
            _apps.removeAll { $0.id == id }
            try store.save(Document(apps: _apps))
        }
    }
}
