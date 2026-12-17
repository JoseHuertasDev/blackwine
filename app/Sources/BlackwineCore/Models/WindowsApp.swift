// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum AppKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case application
    case game

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .application: return "Aplicación"
        case .game: return "Juego"
        }
    }
}

public enum PerformanceProfile: String, Codable, CaseIterable, Identifiable, Sendable {
    case powerSaver
    case balanced
    case maximum

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .powerSaver: return "Ahorro"
        case .balanced: return "Balanceado"
        case .maximum: return "Máximo"
        }
    }

    public var subtitle: String {
        switch self {
        case .powerSaver: return "Menor consumo y temperatura"
        case .balanced: return "Fluido y estable por defecto"
        case .maximum: return "Metal 4 + MetalFX y prioridad máxima"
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
        case .errors: return "-all,err+all"
        case .standard: return "fixme-all"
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
    /// Cached PNG icon extracted from the PE executable for display in blackwine.
    public var iconPNGPath: URL?
    /// Generated lightweight launcher in `~/Applications/blackwine/<Name>.app`.
    public var shortcutAppPath: URL?
    public var notes: String
    public var dateAdded: Date
    public var lastOpened: Date?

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

    public init(
        customRuntimePath: URL? = nil,
        defaultProfile: PerformanceProfile = .maximum,
        enableFEXAOT: Bool = true,
        logLevel: LogLevel = .standard,
        createMacShortcutsByDefault: Bool = true
    ) {
        self.customRuntimePath = customRuntimePath
        self.defaultProfile = defaultProfile
        self.enableFEXAOT = enableFEXAOT
        self.logLevel = logLevel
        self.createMacShortcutsByDefault = createMacShortcutsByDefault
    }

    public static var supportDirectory: URL {
        if let custom = ProcessInfo.processInfo.environment["BLACKWINE_DATA_DIR"], custom.hasPrefix("/") {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("blackwine", isDirectory: true)
    }

    public static var cachesDirectory: URL {
        (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory()))
            .appendingPathComponent("blackwine", isDirectory: true)
    }

    public static var shortcutsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/blackwine", isDirectory: true)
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
}
