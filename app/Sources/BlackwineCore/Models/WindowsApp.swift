// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum AppKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case application
    case game

    public var id: String { rawValue }

    public var displayName: String {
        localizedDisplayName()
    }

    public func localizedDisplayName(language: ResolvedLanguage? = nil) -> String {
        switch self {
        case .application: return L10n.t(en: "App", es: "Aplicación", language: language)
        case .game: return L10n.t(en: "Game", es: "Juego", language: language)
        }
    }
}

public enum PerformanceProfile: String, Codable, CaseIterable, Identifiable, Sendable {
    case powerSaver
    case balanced
    case maximum

    public var id: String { rawValue }

    public var displayName: String {
        localizedDisplayName()
    }

    public func localizedDisplayName(language: ResolvedLanguage? = nil) -> String {
        switch self {
        case .powerSaver: return L10n.t(en: "Power Saver", es: "Ahorro", language: language)
        case .balanced: return L10n.t(en: "Balanced", es: "Balanceado", language: language)
        case .maximum: return L10n.t(en: "Maximum", es: "Máximo", language: language)
        }
    }

    public var subtitle: String {
        localizedSubtitle()
    }

    public func localizedSubtitle(language: ResolvedLanguage? = nil) -> String {
        switch self {
        case .powerSaver:
            return L10n.t(en: "Less heat and longer battery life", es: "Menos calor y más batería", language: language)
        case .balanced:
            return L10n.t(en: "Good FPS without draining the battery fast", es: "Buen rendimiento sin liquidar la batería", language: language)
        case .maximum:
            return L10n.t(en: "Max FPS for heavy games", es: "Máximo rendimiento para juegos pesados", language: language)
        }
    }
}

public enum SyncMode: String, Codable, CaseIterable, Sendable {
    case automatic
    case msync
    case off
}

public enum LogLevel: String, Codable, CaseIterable, Sendable {
    case errors
    case standard
    case verbose

    public var wineDebug: String {
        switch self {
        case .errors: return "-all,err+seh,err+module"
        case .standard: return "-all,err+seh,err+module,err+virtual"
        case .verbose: return "fixme-all,+loaddll,+seh"
        }
    }

    public var mullionLogLevel: String {
        switch self {
        case .errors: return "error"
        case .standard: return "warn"
        case .verbose: return "info"
        }
    }
}

public struct GraphicsSettings: Codable, Equatable, Hashable, Sendable {
    public var profile: PerformanceProfile = .maximum
    public var preferMetal4: Bool = true
    public var metalFXUpscaling: Bool = false
    public var frameGeneration: Bool = false
    public var metalHUD: Bool = false
    public var syncMode: SyncMode = .automatic

    public init(
        profile: PerformanceProfile = .maximum,
        preferMetal4: Bool = true,
        metalFXUpscaling: Bool = false,
        frameGeneration: Bool = false,
        metalHUD: Bool = false,
        syncMode: SyncMode = .automatic
    ) {
        self.profile = profile
        self.preferMetal4 = preferMetal4
        self.metalFXUpscaling = metalFXUpscaling
        self.frameGeneration = frameGeneration
        self.metalHUD = metalHUD
        self.syncMode = syncMode
    }
}

public struct WindowsApp: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: AppKind
    public var folder: URL
    public var executableRelativePath: String
    public var prefixID: UUID?
    public var arguments: [String]
    /// Process working directory (from the installer's `.lnk`). `nil` → the executable's folder.
    public var workingDirectory: URL?
    public var environment: [String: String]
    public var graphics: GraphicsSettings
    /// Cached PNG icon extracted from the PE executable for display in BlackWine.
    public var iconPNGPath: URL?
    /// Generated lightweight launcher in `~/Applications/BlackWine/<Name>.app`.
    public var shortcutAppPath: URL?
    public var notes: String
    public var dateAdded: Date
    public var lastOpened: Date?
    /// Optional per-entry route. Older library documents decode as direct launch.
    public var steamShortcut: SteamShortcut?

    public init(
        id: UUID = UUID(),
        name: String,
        kind: AppKind = .application,
        folder: URL,
        executableRelativePath: String,
        prefixID: UUID? = nil,
        arguments: [String] = [],
        workingDirectory: URL? = nil,
        environment: [String: String] = [:],
        graphics: GraphicsSettings = GraphicsSettings(),
        iconPNGPath: URL? = nil,
        shortcutAppPath: URL? = nil,
        notes: String = "",
        dateAdded: Date = Date(),
        lastOpened: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.folder = folder
        self.executableRelativePath = executableRelativePath
        self.prefixID = prefixID
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.graphics = graphics
        self.iconPNGPath = iconPNGPath
        self.shortcutAppPath = shortcutAppPath
        self.notes = notes
        self.dateAdded = dateAdded
        self.lastOpened = lastOpened
    }

    public var executableURL: URL {
        folder.appendingPathComponent(executableRelativePath).standardizedFileURL
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var customRuntimePath: URL?
    public var defaultProfile: PerformanceProfile = .maximum
    public var enableFEXAOT: Bool = true
    public var logLevel: LogLevel = .standard
    public var createMacShortcutsByDefault: Bool = true
    public var language: AppLanguage = .system
    public var acceptedTermsVersion: Int = 0
    public var completedOnboarding: Bool = false
    public var completedSessionsCount: Int = 0
    public var lastSupportPromptAt: Date? = nil
    public var runtimePackageID: String? = nil
    public var mcpAllowWrites: Bool = false
    public var mcpRedactLogs: Bool = true

    public init(
        customRuntimePath: URL? = nil,
        defaultProfile: PerformanceProfile = .maximum,
        enableFEXAOT: Bool = true,
        logLevel: LogLevel = .standard,
        createMacShortcutsByDefault: Bool = true,
        language: AppLanguage = .system,
        acceptedTermsVersion: Int = 0,
        completedOnboarding: Bool = false,
        completedSessionsCount: Int = 0,
        lastSupportPromptAt: Date? = nil,
        runtimePackageID: String? = nil,
        mcpAllowWrites: Bool = false,
        mcpRedactLogs: Bool = true
    ) {
        self.customRuntimePath = customRuntimePath
        self.defaultProfile = defaultProfile
        self.enableFEXAOT = enableFEXAOT
        self.logLevel = logLevel
        self.createMacShortcutsByDefault = createMacShortcutsByDefault
        self.language = language
        self.acceptedTermsVersion = acceptedTermsVersion
        self.completedOnboarding = completedOnboarding
        self.completedSessionsCount = completedSessionsCount
        self.lastSupportPromptAt = lastSupportPromptAt
        self.runtimePackageID = runtimePackageID
        self.mcpAllowWrites = mcpAllowWrites
        self.mcpRedactLogs = mcpRedactLogs
    }

    private enum CodingKeys: String, CodingKey {
        case customRuntimePath
        case defaultProfile
        case enableFEXAOT
        case logLevel
        case createMacShortcutsByDefault
        case language
        case acceptedTermsVersion
        case completedOnboarding
        case completedSessionsCount
        case lastSupportPromptAt
        case runtimePackageID
        case mcpAllowWrites
        case mcpRedactLogs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.customRuntimePath = try container.decodeIfPresent(URL.self, forKey: .customRuntimePath)
        self.defaultProfile = try container.decodeIfPresent(PerformanceProfile.self, forKey: .defaultProfile) ?? .maximum
        self.enableFEXAOT = try container.decodeIfPresent(Bool.self, forKey: .enableFEXAOT) ?? true
        self.logLevel = try container.decodeIfPresent(LogLevel.self, forKey: .logLevel) ?? .standard
        self.createMacShortcutsByDefault = try container.decodeIfPresent(Bool.self, forKey: .createMacShortcutsByDefault) ?? true
        self.language = try container.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .system
        self.acceptedTermsVersion = try container.decodeIfPresent(Int.self, forKey: .acceptedTermsVersion) ?? 0
        self.completedOnboarding = try container.decodeIfPresent(Bool.self, forKey: .completedOnboarding) ?? false
        self.completedSessionsCount = try container.decodeIfPresent(Int.self, forKey: .completedSessionsCount) ?? 0
        self.lastSupportPromptAt = try container.decodeIfPresent(Date.self, forKey: .lastSupportPromptAt)
        self.runtimePackageID = try container.decodeIfPresent(String.self, forKey: .runtimePackageID)
        self.mcpAllowWrites = try container.decodeIfPresent(Bool.self, forKey: .mcpAllowWrites) ?? false
        self.mcpRedactLogs = try container.decodeIfPresent(Bool.self, forKey: .mcpRedactLogs) ?? true
    }

    public static var supportDirectory: URL {
        #if STEAM_LAB
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(SteamLabMode.bundleID, isDirectory: true)
        #else
        if let custom = ProcessInfo.processInfo.environment["BLACKWINE_DATA_DIR"], custom.hasPrefix("/") {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("blackwine", isDirectory: true)
        #endif
    }

    public static var cachesDirectory: URL {
        #if STEAM_LAB
        supportDirectory.appendingPathComponent("Caches", isDirectory: true)
        #else
        if let custom = ProcessInfo.processInfo.environment["BLACKWINE_CACHE_DIR"], custom.hasPrefix("/") {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory()))
            .appendingPathComponent("blackwine", isDirectory: true)
        #endif
    }

    public static var shortcutsDirectory: URL {
        #if STEAM_LAB
        supportDirectory.appendingPathComponent("Shortcuts", isDirectory: true)
        #else
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/BlackWine", isDirectory: true)
        #endif
    }
}

public struct JSONFileStore<Value: Codable & Sendable>: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load(default fallback: Value) -> Value {
        guard let data = try? Data(contentsOf: fileURL) else { return fallback }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(Value.self, from: data)) ?? fallback
    }

    /// Reads and decodes `fileURL` strictly. Returns `fallback` only when the file does not exist;
    /// throws `BlackwineError.persistenceFailed` if the file exists but cannot be read or decoded,
    /// so corrupt JSON is never mistaken for an empty store or silently overwritten.
    public func loadStrict(default fallback: Value) throws -> Value {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return fallback }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(Value.self, from: data)
        } catch {
            throw BlackwineError.persistenceFailed(
                "Malformed or unreadable \(fileURL.lastPathComponent): \(error.localizedDescription)"
            )
        }
    }

    public func save(_ value: Value) throws {
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(value)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw BlackwineError.persistenceFailed(error.localizedDescription)
        }
    }

    public func updateLocked(default fallback: Value, _ mutate: (inout Value) throws -> Void) throws -> Value {
        try CoordinatedFileLock.withExclusiveLock(on: fileURL) {
            var current = try loadStrict(default: fallback)
            try mutate(&current)
            try save(current)
            return current
        }
    }
}
