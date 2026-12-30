// SPDX-License-Identifier: GPL-3.0-or-later

import BlackwineCore
import Foundation

struct CLIEnvelope<T: Encodable>: Encodable {
    let schemaVersion: Int
    let ok: Bool
    let data: T

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case ok
        case data
    }
}

struct CLIErrorDetail: Encodable {
    let code: String
    let message: String
}

struct CLIErrorEnvelope: Encodable {
    let schemaVersion: Int
    let ok: Bool
    let error: CLIErrorDetail

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case ok
        case error
    }
}

struct CLIContext {
    let supportDirectory: URL
    let settingsStore: JSONFileStore<AppSettings>
    let settings: AppSettings
    let library: AppLibrary
    let prefixManager: PrefixManager
    let sessionStore: SessionStore
    let memoryStore: MemoryStore
    let backend: WineBackend
    let json: Bool

    init(json: Bool) {
        let support = AppSettings.supportDirectory
        let sStore = JSONFileStore<AppSettings>(fileURL: support.appendingPathComponent("settings.json"))
        let loadedSettings = sStore.load(default: AppSettings())
        L10n.setPreference(loadedSettings.language)

        self.supportDirectory = support
        self.settingsStore = sStore
        self.settings = loadedSettings
        self.library = AppLibrary(fileURL: support.appendingPathComponent("library.json"))
        self.prefixManager = PrefixManager(storageRoot: support)
        self.sessionStore = SessionStore(supportDirectory: support)
        self.memoryStore = MemoryStore(supportDirectory: support)
        self.backend = WineBackend(
            customRuntimeRoot: loadedSettings.customRuntimePath,
            fexCacheDirectory: FEXAOTService.defaultCacheDirectory,
            enableFEXAOT: loadedSettings.enableFEXAOT
        )
        self.json = json
    }

    func resolveApp(_ reference: String, includeStores: Bool = true) throws -> WindowsApp {
        let saved = library.apps
        let discovered = includeStores
            ? StoreLibraryScanner.scan(prefixes: prefixManager.allPrefixes).map { $0.asWindowsApp() }
            : []
        let all = AppLibrary.visible(saved: saved, discovered: discovered)

        if let id = UUID(uuidString: reference), let exact = all.first(where: { $0.id == id }) {
            return exact
        }
        let exactName = all.filter { $0.name.caseInsensitiveCompare(reference) == .orderedSame }
        if exactName.count == 1, let only = exactName.first {
            return only
        }
        if exactName.count > 1 {
            let ids = exactName.map { "\($0.name) (\($0.id.uuidString))" }.joined(separator: ", ")
            throw BlackwineError.persistenceFailed("Multiple apps match '\(reference)': \(ids). Pass a UUID.")
        }
        let partial = all.filter {
            $0.name.range(of: reference, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        if partial.count == 1, let only = partial.first {
            return only
        }
        if partial.count > 1 {
            let ids = partial.map { "\($0.name) (\($0.id.uuidString))" }.joined(separator: ", ")
            throw BlackwineError.persistenceFailed("Ambiguous app '\(reference)': \(ids). Pass a UUID.")
        }
        throw BlackwineError.persistenceFailed("App not found: \(reference)")
    }

    func resolvePrefix(_ reference: String?, runtimeID: String? = nil, createSharedIfMissing: Bool = false) throws -> WinePrefix {
        guard let ref = reference?.trimmingCharacters(in: .whitespacesAndNewlines),
              !ref.isEmpty,
              ref.lowercased() != "shared" else {
            if let shared = prefixManager.allPrefixes.first(where: { $0.sharedWindows == true }) {
                return shared
            }
            if createSharedIfMissing {
                return try prefixManager.sharedWindowsPrefix(runtimeID: runtimeID)
            }
            if let first = prefixManager.allPrefixes.first {
                return first
            }
            throw BlackwineError.prefixNotFound
        }
        if let id = UUID(uuidString: ref), let match = prefixManager.prefix(id: id) {
            return match
        }
        let matches = prefixManager.allPrefixes.filter { $0.name.caseInsensitiveCompare(ref) == .orderedSame }
        if matches.count == 1, let only = matches.first {
            return only
        }
        throw BlackwineError.prefixNotFound
    }
}

/// Lightweight, predictable CLI argument parser supporting `--flag`, `--flag value`,
/// `--flag=value`, repeatable options, and `--` passthrough.
struct ParsedArgs {
    let positionals: [String]
    let passthrough: [String]
    private let values: [String: [String]]
    private let flags: Set<String>

    init(
        _ rawArgs: [String],
        valueFlags: Set<String> = [],
        boolFlags: Set<String> = []
    ) {
        var pos: [String] = []
        var pass: [String] = []
        var vals: [String: [String]] = [:]
        var flgs: Set<String> = []

        var i = 0
        while i < rawArgs.count {
            let token = rawArgs[i]
            if token == "--" {
                pass.append(contentsOf: rawArgs[(i + 1)...])
                break
            }
            if token.hasPrefix("--") {
                if let eq = token.firstIndex(of: "=") {
                    let key = String(token[..<eq])
                    let val = String(token[token.index(after: eq)...])
                    vals[key, default: []].append(val)
                    flgs.insert(key)
                    i += 1
                    continue
                }
                if valueFlags.contains(token), i + 1 < rawArgs.count {
                    vals[token, default: []].append(rawArgs[i + 1])
                    flgs.insert(token)
                    i += 2
                    continue
                }
                if boolFlags.contains(token) || !valueFlags.contains(token) {
                    flgs.insert(token)
                    i += 1
                    continue
                }
            }
            pos.append(token)
            i += 1
        }

        self.positionals = pos
        self.passthrough = pass
        self.values = vals
        self.flags = flgs
    }

    func has(_ flag: String) -> Bool { flags.contains(flag) }
    func string(_ flag: String) -> String? { values[flag]?.last }
    func strings(_ flag: String) -> [String] { values[flag] ?? [] }
    func int(_ flag: String) -> Int? { string(flag).flatMap(Int.init) }

    func boolValue(_ flag: String) -> Bool? {
        guard let raw = string(flag)?.lowercased() else { return nil }
        switch raw {
        case "1", "true", "yes", "on": return true
        case "0", "false", "no", "off": return false
        default: return nil
        }
    }
}

enum CLIOutput {
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func emit<T: Encodable>(_ payload: T, json: Bool, human: () -> String) {
        if json {
            let envelope = CLIEnvelope(schemaVersion: 1, ok: true, data: payload)
            if let data = try? makeEncoder().encode(envelope),
               let text = String(data: data, encoding: .utf8) {
                print(text)
            }
        } else {
            let text = human()
            if !text.isEmpty {
                print(text)
            }
        }
    }

    static func fail(_ message: String, code: String = "error", json: Bool) -> Never {
        if json {
            let envelope = CLIErrorEnvelope(
                schemaVersion: 1,
                ok: false,
                error: CLIErrorDetail(code: code, message: message)
            )
            if let data = try? makeEncoder().encode(envelope),
               let text = String(data: data, encoding: .utf8) {
                print(text)
            }
        } else {
            FileHandle.standardError.write(Data("error: \(message)\n".utf8))
        }
        exit(1)
    }

    static func parseEnvAssignments(_ items: [String]) throws -> [String: String] {
        var result: [String: String] = [:]
        for item in items {
            guard let eq = item.firstIndex(of: "=") else {
                throw BlackwineError.persistenceFailed("Expected KEY=VALUE, got: \(item)")
            }
            let key = String(item[..<eq])
            let value = String(item[item.index(after: eq)...])
            result[key] = value
        }
        return result
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_048_576.0
        if mb >= 1024.0 {
            return String(format: "%.2f GB", mb / 1024.0)
        }
        return String(format: "%.1f MB", mb)
    }
}
