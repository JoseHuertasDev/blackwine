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
        let saved = try library.loadStrict()
        let prefixes = try prefixManager.loadStrict()
        let storeGames = includeStores ? StoreLibraryScanner.scan(prefixes: prefixes) : []
        let discovered = storeGames.map { $0.asWindowsApp() }
        let all = AppLibrary.visible(saved: saved, discovered: discovered)

        if let id = UUID(uuidString: reference), let exact = all.first(where: { $0.id == id }) {
            return exact
        }
        // Also resolve raw store game IDs returned by `stores scan` (e.g. `steam:<prefix-uuid>:<appid>`).
        if includeStores,
           let storeMatch = storeGames.first(where: { $0.id.caseInsensitiveCompare(reference) == .orderedSame }),
           let resolved = all.first(where: { $0.id == storeMatch.stableUUID }) {
            return resolved
        }
        let exactName = all.filter { $0.name.caseInsensitiveCompare(reference) == .orderedSame }
        if exactName.count == 1, let only = exactName.first {
            return only
        }
        if exactName.count > 1 {
            let ids = exactName.map { "\($0.name) (\($0.id.uuidString))" }.joined(separator: ", ")
            throw BlackwineError.invalidArgument("Multiple apps match '\(reference)': \(ids). Pass a UUID.")
        }
        let partial = all.filter {
            $0.name.range(of: reference, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        if partial.count == 1, let only = partial.first {
            return only
        }
        if partial.count > 1 {
            let ids = partial.map { "\($0.name) (\($0.id.uuidString))" }.joined(separator: ", ")
            throw BlackwineError.invalidArgument("Ambiguous app '\(reference)': \(ids). Pass a UUID.")
        }
        throw BlackwineError.notFound("App not found: \(reference)")
    }

    func resolvePrefix(_ reference: String?, runtimeID: String? = nil, createSharedIfMissing: Bool = false) throws -> WinePrefix {
        let prefixes = try prefixManager.loadStrict()
        guard let ref = reference?.trimmingCharacters(in: .whitespacesAndNewlines),
              !ref.isEmpty,
              ref.lowercased() != "shared" else {
            if let shared = prefixes.first(where: { $0.sharedWindows == true }) {
                return shared
            }
            if createSharedIfMissing {
                return try prefixManager.sharedWindowsPrefix(runtimeID: runtimeID)
            }
            if reference == nil, let first = prefixes.first {
                return first
            }
            throw BlackwineError.notFound("No shared Windows prefix found. Use 'prefixes list' to select a prefix by ID.")
        }
        if let id = UUID(uuidString: ref), let match = prefixes.first(where: { $0.id == id }) {
            return match
        }
        let matches = prefixes.filter { $0.name.caseInsensitiveCompare(ref) == .orderedSame }
        if matches.count == 1, let only = matches.first {
            return only
        }
        if matches.count > 1 {
            throw BlackwineError.invalidArgument("Multiple prefixes match '\(ref)'. Pass a UUID.")
        }
        throw BlackwineError.notFound("Prefix not found: \(ref)")
    }
}

/// Strict CLI argument parser supporting `--flag`, `--flag value`, `--flag=value`,
/// repeatable options, and `--` passthrough. Unknown flags before `--` always fail loudly.
struct ParsedArgs {
    let positionals: [String]
    let passthrough: [String]
    private let values: [String: [String]]
    private let flags: Set<String>

    static func parse(
        _ rawArgs: [String],
        valueFlags: Set<String> = [],
        boolFlags: Set<String> = []
    ) throws -> ParsedArgs {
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
                    guard valueFlags.contains(key) else {
                        throw BlackwineError.invalidArgument("Unknown or non-value option: \(key)")
                    }
                    vals[key, default: []].append(val)
                    flgs.insert(key)
                    i += 1
                    continue
                }
                if valueFlags.contains(token) {
                    guard i + 1 < rawArgs.count else {
                        throw BlackwineError.invalidArgument("Missing value for option: \(token)")
                    }
                    vals[token, default: []].append(rawArgs[i + 1])
                    flgs.insert(token)
                    i += 2
                    continue
                }
                if boolFlags.contains(token) {
                    flgs.insert(token)
                    i += 1
                    continue
                }
                throw BlackwineError.invalidArgument("Unknown option: \(token)")
            }
            if token.hasPrefix("-") && token.count > 1 {
                if boolFlags.contains(token) {
                    flgs.insert(token)
                    i += 1
                    continue
                }
                throw BlackwineError.invalidArgument("Unknown option: \(token)")
            }
            pos.append(token)
            i += 1
        }

        return ParsedArgs(positionals: pos, passthrough: pass, values: vals, flags: flgs)
    }

    func has(_ flag: String) -> Bool { flags.contains(flag) }
    func string(_ flag: String) -> String? { values[flag]?.last }
    func strings(_ flag: String) -> [String] { values[flag] ?? [] }

    func strictPositiveInt(_ flag: String) throws -> Int? {
        guard let raw = string(flag) else { return nil }
        guard let val = Int(raw), val > 0 else {
            throw BlackwineError.invalidArgument("Invalid positive integer '\(raw)' for \(flag).")
        }
        return val
    }

    func strictBool(_ flag: String) throws -> Bool? {
        guard let raw = string(flag) else { return nil }
        switch raw.lowercased() {
        case "1", "true", "yes", "on": return true
        case "0", "false", "no", "off": return false
        default:
            throw BlackwineError.invalidArgument("Invalid boolean value '\(raw)' for \(flag) (expected true or false).")
        }
    }

    func strictEnum<E: RawRepresentable & CaseIterable>(_ flag: String, as type: E.Type) throws -> E? where E.RawValue == String {
        guard let raw = string(flag) else { return nil }
        guard let value = E(rawValue: raw) else {
            let allowed = E.allCases.map(\.rawValue).joined(separator: ", ")
            throw BlackwineError.invalidArgument("Invalid value '\(raw)' for \(flag). Allowed: \(allowed).")
        }
        return value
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

    static func errorCode(for error: Error, defaultCode: String = "error") -> String {
        if let bw = error as? BlackwineError {
            switch bw {
            case .notFound, .executableNotFound, .prefixNotFound:
                return "not_found"
            case .invalidArgument, .invalidEnvironmentKey, .blockedEnvironmentKey,
                 .notAWindowsExecutable, .unsupportedExecutableArchitecture:
                return "invalid_argument"
            case .persistenceFailed:
                return "persistence_error"
            case .runtimeUnavailable, .runtimeNotArm64, .entitlementsBlocked:
                return "runtime_error"
            case .alreadyRunning:
                return "already_running"
            default:
                return defaultCode
            }
        }
        return defaultCode
    }

    static func fail(_ error: Error, defaultCode: String = "error", json: Bool) -> Never {
        fail(error.localizedDescription, code: errorCode(for: error, defaultCode: defaultCode), json: json)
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
                throw BlackwineError.invalidArgument("Expected KEY=VALUE, got: \(item)")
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
