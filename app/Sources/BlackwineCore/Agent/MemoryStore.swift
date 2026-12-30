// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A persistent note/fact/experiment/preference stored locally and shared across
/// AI agents and sessions (Claude Code, Claude Desktop, Codex, Gemini CLI, etc.).
public struct MemoryEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    /// Recommended formats: `global`, `app:<uuid>`, `game:<slug>`, `prefix:<uuid>`, `store:<store>`.
    public var scope: String
    /// Open-ended category such as `fact`, `experiment`, `working_config`, `ruled_out`,
    /// `preference`, `workaround`, or `note`.
    public var kind: String
    public var title: String
    public var body: String
    public var tags: [String]
    public var sessionIDs: [String]
    public var author: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = String(UUID().uuidString.prefix(12)).lowercased(),
        scope: String,
        kind: String,
        title: String,
        body: String,
        tags: [String] = [],
        sessionIDs: [String] = [],
        author: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.scope = scope
        self.kind = kind
        self.title = title
        self.body = body
        self.tags = tags
        self.sessionIDs = sessionIDs
        self.author = author
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public func redacted() -> MemoryEntry {
        func clean(_ text: String) -> String { LogRedactor.redact(text) }
        var copy = self
        copy.scope = clean(scope)
        copy.kind = clean(kind)
        copy.title = clean(title)
        copy.body = clean(body)
        copy.tags = tags.map(clean)
        copy.author = author.map(clean)
        copy.sessionIDs = sessionIDs.map(clean)
        return copy
    }
}

public struct AppMemoryContext: Codable, Equatable, Sendable {
    public var app: WindowsApp
    public var appMemories: [MemoryEntry]
    public var globalMemories: [MemoryEntry]
    public var recentSessions: [SessionRecord]

    public func redacted() -> AppMemoryContext {
        func clean(_ text: String) -> String { LogRedactor.redact(text) }
        func cleanURL(_ url: URL) -> URL {
            let path = clean(url.path)
            // A relative file URL would reintroduce the caller's working directory.
            return URL(fileURLWithPath: path.hasPrefix("/") ? path : "/" + path, isDirectory: url.hasDirectoryPath)
        }
        var output = app
        output.name = clean(app.name)
        output.folder = cleanURL(app.folder)
        output.executableRelativePath = clean(app.executableRelativePath)
        output.workingDirectory = app.workingDirectory.map(cleanURL)
        output.iconPNGPath = app.iconPNGPath.map(cleanURL)
        output.shortcutAppPath = app.shortcutAppPath.map(cleanURL)
        output.arguments = LogRedactor.redactArguments(app.arguments, clean: clean)
        output.environment = LogRedactor.redactEnvironment(app.environment, clean: clean)
        output.notes = clean(app.notes)
        return AppMemoryContext(
            app: output,
            appMemories: appMemories.map { $0.redacted() },
            globalMemories: globalMemories.map { $0.redacted() },
            recentSessions: recentSessions.map { $0.redacted() }
        )
    }
}

/// Cross-process safe local memory store under `<supportDirectory>/Memory/entries.json`.
public struct MemoryStore: Sendable {
    private struct Document: Codable, Sendable {
        var version: Int = 1
        var entries: [MemoryEntry] = []
    }

    public let supportDirectory: URL
    public let fileURL: URL
    private let store: JSONFileStore<Document>

    public init(supportDirectory: URL = AppSettings.supportDirectory) {
        self.supportDirectory = supportDirectory
        self.fileURL = supportDirectory.appendingPathComponent("Memory/entries.json")
        self.store = JSONFileStore(fileURL: fileURL)
    }

    public static func gameScope(for name: String) -> String {
        "game:\(PrefixManager.slug(name))"
    }

    public static func appScope(for id: UUID) -> String {
        "app:\(id.uuidString.lowercased())"
    }

    public func allEntries() -> [MemoryEntry] {
        store.load(default: Document()).entries.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func allEntriesStrict() throws -> [MemoryEntry] {
        try store.loadStrict(default: Document()).entries.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func list(scope: String? = nil, kind: String? = nil, tag: String? = nil) -> [MemoryEntry] {
        filterEntries(allEntries(), scope: scope, kind: kind, tag: tag)
    }

    public func listStrict(scope: String? = nil, kind: String? = nil, tag: String? = nil) throws -> [MemoryEntry] {
        filterEntries(try allEntriesStrict(), scope: scope, kind: kind, tag: tag)
    }

    private func filterEntries(_ entries: [MemoryEntry], scope: String?, kind: String?, tag: String?) -> [MemoryEntry] {
        entries.filter { entry in
            if let scope, !scope.isEmpty, entry.scope.caseInsensitiveCompare(scope) != .orderedSame {
                return false
            }
            if let kind, !kind.isEmpty, entry.kind.caseInsensitiveCompare(kind) != .orderedSame {
                return false
            }
            if let tag, !tag.isEmpty, !entry.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                return false
            }
            return true
        }
    }

    public func search(query: String, scope: String? = nil) -> [MemoryEntry] {
        filterSearch(list(scope: scope), query: query)
    }

    public func searchStrict(query: String, scope: String? = nil) throws -> [MemoryEntry] {
        filterSearch(try listStrict(scope: scope), query: query)
    }

    private func filterSearch(_ entries: [MemoryEntry], query: String) -> [MemoryEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return entries }
        let tokens = trimmed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        return entries.filter { entry in
            let haystack = ([entry.title, entry.body, entry.scope, entry.kind] + entry.tags + entry.sessionIDs)
                .joined(separator: " ")
                .lowercased()
            return tokens.allSatisfy { haystack.contains($0) }
        }
    }

    public func get(id: String) throws -> MemoryEntry {
        guard let match = try allEntriesStrict().first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) else {
            throw BlackwineError.notFound("Memory entry not found: \(id)")
        }
        return match
    }

    @discardableResult
    public func add(
        scope: String,
        kind: String,
        title: String,
        body: String,
        tags: [String] = [],
        sessionIDs: [String] = [],
        author: String? = nil
    ) throws -> MemoryEntry {
        let cleanScope = scope.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanKind = kind.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanScope.isEmpty, !cleanKind.isEmpty, !cleanTitle.isEmpty else {
            throw BlackwineError.invalidArgument("Memory entry requires non-empty scope, kind, and title.")
        }
        let now = Date()
        let entry = MemoryEntry(
            scope: cleanScope,
            kind: cleanKind,
            title: cleanTitle,
            body: body,
            tags: Array(Set(tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted(),
            sessionIDs: Array(Set(sessionIDs.filter { !$0.isEmpty })).sorted(),
            author: author,
            createdAt: now,
            updatedAt: now
        )
        _ = try store.updateLocked(default: Document()) { doc in
            doc.entries.append(entry)
        }
        StoreChangeNotifier.post(.memory, supportDirectory: supportDirectory)
        return entry
    }

    @discardableResult
    public func update(
        id: String,
        scope: String? = nil,
        kind: String? = nil,
        title: String? = nil,
        body: String? = nil,
        tags: [String]? = nil,
        addSessionIDs: [String] = [],
        author: String? = nil
    ) throws -> MemoryEntry {
        var result: MemoryEntry?
        _ = try store.updateLocked(default: Document()) { doc in
            guard let idx = doc.entries.firstIndex(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) else {
                throw BlackwineError.notFound("Memory entry not found: \(id)")
            }
            var entry = doc.entries[idx]
            if let scope, !scope.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                entry.scope = scope.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let kind, !kind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                entry.kind = kind.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                entry.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let body { entry.body = body }
            if let tags {
                entry.tags = Array(Set(tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
            }
            if !addSessionIDs.isEmpty {
                entry.sessionIDs = Array(Set(entry.sessionIDs + addSessionIDs.filter { !$0.isEmpty })).sorted()
            }
            if let author { entry.author = author }
            entry.updatedAt = Date()
            doc.entries[idx] = entry
            result = entry
        }
        StoreChangeNotifier.post(.memory, supportDirectory: supportDirectory)
        return result!
    }

    public func delete(id: String) throws {
        _ = try store.updateLocked(default: Document()) { doc in
            let before = doc.entries.count
            doc.entries.removeAll { $0.id.caseInsensitiveCompare(id) == .orderedSame }
            guard doc.entries.count != before else {
                throw BlackwineError.notFound("Memory entry not found: \(id)")
            }
        }
        StoreChangeNotifier.post(.memory, supportDirectory: supportDirectory)
    }

    /// Read-only bundle combining app-scoped memories, game-slug memories, global memories,
    /// and recent sessions for an app so an agent gets complete context in one call.
    public func context(
        for app: WindowsApp,
        sessionStore: SessionStore,
        sessionLimit: Int = 10
    ) -> AppMemoryContext {
        buildContext(for: app, all: allEntries(), sessionStore: sessionStore, sessionLimit: sessionLimit)
    }

    public func contextStrict(
        for app: WindowsApp,
        sessionStore: SessionStore,
        sessionLimit: Int = 10
    ) throws -> AppMemoryContext {
        buildContext(for: app, all: try allEntriesStrict(), sessionStore: sessionStore, sessionLimit: sessionLimit)
    }

    private func buildContext(
        for app: WindowsApp,
        all: [MemoryEntry],
        sessionStore: SessionStore,
        sessionLimit: Int
    ) -> AppMemoryContext {
        let appKey = Self.appScope(for: app.id)
        let gameKey = Self.gameScope(for: app.name)
        let appMemories = all.filter {
            $0.scope.caseInsensitiveCompare(appKey) == .orderedSame
                || $0.scope.caseInsensitiveCompare(gameKey) == .orderedSame
        }
        let globalMemories = all.filter {
            $0.scope.caseInsensitiveCompare("global") == .orderedSame
        }
        let recentSessions = sessionStore.list(appID: app.id, limit: sessionLimit)
        return AppMemoryContext(
            app: app,
            appMemories: appMemories,
            globalMemories: globalMemories,
            recentSessions: recentSessions
        )
    }
}
