// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation

/// Supported PC game stores scanned inside BlackWine Windows prefixes.
public enum GameStore: String, Codable, CaseIterable, Identifiable, Sendable {
    case steam
    case epic
    case gog
    case ea
    case ubisoft

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .steam: return "Steam"
        case .epic: return "Epic"
        case .gog: return "GOG"
        case .ea: return "EA"
        case .ubisoft: return "Ubisoft"
        }
    }
}

/// A game automatically discovered from a PC store client inside a Wine prefix.
public struct StoreGame: Identifiable, Hashable, Sendable {
    public let id: String
    public let store: GameStore
    public let storeGameID: String
    public let name: String
    public let prefixID: UUID
    public let installDirectory: URL
    public let launchExecutable: URL
    public let launchArguments: [String]
    public let workingDirectory: URL?
    public let artworkURL: URL?

    public init(
        store: GameStore,
        storeGameID: String,
        name: String,
        prefixID: UUID,
        installDirectory: URL,
        launchExecutable: URL,
        launchArguments: [String] = [],
        workingDirectory: URL? = nil,
        artworkURL: URL? = nil
    ) {
        self.id = "\(store.rawValue):\(prefixID.uuidString.lowercased()):\(storeGameID)"
        self.store = store
        self.storeGameID = storeGameID
        self.name = name
        self.prefixID = prefixID
        self.installDirectory = installDirectory
        self.launchExecutable = launchExecutable
        self.launchArguments = launchArguments
        self.workingDirectory = workingDirectory
        self.artworkURL = artworkURL
    }

    /// Deterministic UUID derived from `id` so selection, logs, and launch state stay stable across refreshes.
    public var stableUUID: UUID {
        let digest = SHA256.hash(data: Data(id.utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // version 5 style
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC 4122 variant
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    /// Converts this discovered store game into a `WindowsApp` launchable by `WineBackend`.
    public func asWindowsApp(graphics: GraphicsSettings = GraphicsSettings()) -> WindowsApp {
        let execFolder = launchExecutable.deletingLastPathComponent()
        let execName = launchExecutable.lastPathComponent
        return WindowsApp(
            id: stableUUID,
            name: name,
            kind: .game,
            folder: execFolder,
            executableRelativePath: execName,
            prefixID: prefixID,
            arguments: launchArguments,
            workingDirectory: workingDirectory ?? execFolder,
            graphics: graphics,
            iconPNGPath: artworkURL,
            notes: "store:\(store.rawValue):\(storeGameID)"
        )
    }
}

public extension WindowsApp {
    /// Returns the originating PC store when this entry was auto-discovered by `StoreLibraryScanner`.
    var detectedStore: GameStore? {
        guard notes.hasPrefix("store:") else { return nil }
        let parts = notes.split(separator: ":", maxSplits: 2)
        guard parts.count >= 2 else { return nil }
        return GameStore(rawValue: String(parts[1]))
    }
}

/// Scans BlackWine prefixes for installed games from Steam, Epic Games, GOG, EA App, and Ubisoft Connect.
public enum StoreLibraryScanner {
    private static let ignoredSteamAppIDs: Set<String> = [
        "228980", // Steamworks Common Redistributables
    ]

    private static let ignoredSteamNamePrefixes: [String] = [
        "proton ",
        "steam linux runtime",
        "steamworks common redistributables",
    ]

    private static let ignoredExecutablePrefixes: [String] = [
        "unins",
        "vcredist",
        "vc_redist",
        "dxsetup",
        "dotNetFx".lowercased(),
        "crash",
        "cleanup",
        "touchup",
        "easyanticheat",
        "battleye",
        "activationui",
    ]

    /// Scans all provided prefixes for installed store games, sorted alphabetically and deduplicated.
    public static func scan(prefixes: [WinePrefix]) -> [StoreGame] {
        var results: [StoreGame] = []
        var seen = Set<String>()
        for prefix in prefixes {
            for game in scan(prefixRoot: prefix.path, prefixID: prefix.id) {
                if seen.insert(game.id).inserted {
                    results.append(game)
                }
            }
        }
        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Scans a single Wine prefix root for installed store games.
    public static func scan(prefixRoot: URL, prefixID: UUID) -> [StoreGame] {
        var games: [StoreGame] = []
        games.append(contentsOf: scanSteam(prefixRoot: prefixRoot, prefixID: prefixID))
        games.append(contentsOf: scanEpic(prefixRoot: prefixRoot, prefixID: prefixID))
        games.append(contentsOf: scanGOG(prefixRoot: prefixRoot, prefixID: prefixID))
        games.append(contentsOf: scanEA(prefixRoot: prefixRoot, prefixID: prefixID))
        games.append(contentsOf: scanUbisoft(prefixRoot: prefixRoot, prefixID: prefixID))
        return games
    }

    // MARK: - Steam

    public static func scanSteam(prefixRoot: URL, prefixID: UUID) -> [StoreGame] {
        let fm = FileManager.default
        let driveC = prefixRoot.appendingPathComponent("drive_c", isDirectory: true)
        let steamCandidates = [
            driveC.appendingPathComponent("Program Files (x86)/Steam", isDirectory: true),
            driveC.appendingPathComponent("Program Files/Steam", isDirectory: true),
        ]
        guard let steamRoot = steamCandidates.first(where: { fm.fileExists(atPath: $0.appendingPathComponent("steam.exe").path) }) else {
            return []
        }
        let steamExe = steamRoot.appendingPathComponent("steam.exe")
        let defaultSteamApps = steamRoot.appendingPathComponent("steamapps", isDirectory: true)
        var libraryDirs: [URL] = [defaultSteamApps]

        let libraryVDF = defaultSteamApps.appendingPathComponent("libraryfolders.vdf")
        if let text = try? String(contentsOf: libraryVDF, encoding: .utf8) {
            for winPath in parseSteamLibraryPaths(fromVDF: text) {
                if let resolved = resolveWindowsPath(winPath, in: prefixRoot) {
                    let steamApps = resolved.appendingPathComponent("steamapps", isDirectory: true)
                    if !libraryDirs.contains(where: { $0.standardizedFileURL == steamApps.standardizedFileURL }) {
                        libraryDirs.append(steamApps)
                    }
                }
            }
        }

        let libraryCache = steamRoot.appendingPathComponent("appcache/librarycache", isDirectory: true)
        var games: [StoreGame] = []
        var seenAppIDs = Set<String>()

        for steamApps in libraryDirs {
            guard let items = try? fm.contentsOfDirectory(at: steamApps, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
                continue
            }
            for manifestURL in items where manifestURL.lastPathComponent.hasPrefix("appmanifest_") && manifestURL.pathExtension.lowercased() == "acf" {
                guard let content = try? String(contentsOf: manifestURL, encoding: .utf8) else { continue }
                let fields = parseKeyValuePairs(content)
                guard let appID = fields["appid"], !appID.isEmpty,
                      !ignoredSteamAppIDs.contains(appID),
                      seenAppIDs.insert(appID).inserted,
                      let name = fields["name"], !name.isEmpty,
                      let installDirName = fields["installdir"], !installDirName.isEmpty
                else { continue }

                let lowerName = name.lowercased()
                if ignoredSteamNamePrefixes.contains(where: { lowerName.hasPrefix($0) }) {
                    continue
                }

                // StateFlags bit 4 == StateFullyInstalled
                if let flagsStr = fields["stateflags"], let flags = Int(flagsStr), (flags & 4) == 0 {
                    continue
                }

                let installDir = steamApps.appendingPathComponent("common/\(installDirName)", isDirectory: true)
                guard fm.fileExists(atPath: installDir.path) else { continue }

                let artwork = findSteamArtwork(appID: appID, cacheRoot: libraryCache)
                games.append(StoreGame(
                    store: .steam,
                    storeGameID: appID,
                    name: name,
                    prefixID: prefixID,
                    installDirectory: installDir,
                    launchExecutable: steamExe,
                    launchArguments: ["-silent", "-applaunch", appID],
                    workingDirectory: steamRoot,
                    artworkURL: artwork
                ))
            }
        }
        return games
    }

    private static func findSteamArtwork(appID: String, cacheRoot: URL) -> URL? {
        let fm = FileManager.default
        let candidates = [
            cacheRoot.appendingPathComponent("\(appID)_library_600x900.jpg"),
            cacheRoot.appendingPathComponent("\(appID)/library_600x900.jpg"),
            cacheRoot.appendingPathComponent("\(appID)_icon.jpg"),
            cacheRoot.appendingPathComponent("\(appID)_header.jpg"),
            cacheRoot.appendingPathComponent("\(appID)/header.jpg"),
        ]
        return candidates.first { fm.fileExists(atPath: $0.path) }
    }

    // MARK: - Epic Games Store

    public static func scanEpic(prefixRoot: URL, prefixID: UUID) -> [StoreGame] {
        let fm = FileManager.default
        let manifestsDir = prefixRoot.appendingPathComponent("drive_c/ProgramData/Epic/EpicGamesLauncher/Data/Manifests", isDirectory: true)
        guard let items = try? fm.contentsOfDirectory(at: manifestsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }

        let launcherCandidates = [
            prefixRoot.appendingPathComponent("drive_c/Program Files (x86)/Epic Games/Launcher/Portal/Binaries/Win64/EpicGamesLauncher.exe"),
            prefixRoot.appendingPathComponent("drive_c/Program Files (x86)/Epic Games/Launcher/Portal/Binaries/Win32/EpicGamesLauncher.exe"),
            prefixRoot.appendingPathComponent("drive_c/Program Files/Epic Games/Launcher/Portal/Binaries/Win64/EpicGamesLauncher.exe"),
        ]
        let epicLauncher = launcherCandidates.first { fm.fileExists(atPath: $0.path) }

        var games: [StoreGame] = []
        for url in items where url.pathExtension.lowercased() == "item" {
            guard let data = try? Data(contentsOf: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }

            if (json["bIsIncompleteInstall"] as? Bool) == true { continue }
            guard let displayName = json["DisplayName"] as? String, !displayName.isEmpty,
                  let appName = json["AppName"] as? String, !appName.isEmpty,
                  let installLocationRaw = json["InstallLocation"] as? String, !installLocationRaw.isEmpty,
                  let installDir = resolveWindowsPath(installLocationRaw, in: prefixRoot),
                  fm.fileExists(atPath: installDir.path)
            else { continue }

            let namespace = (json["CatalogNamespace"] as? String) ?? ""
            let itemID = (json["CatalogItemId"] as? String) ?? ""
            let launchRel = (json["LaunchExecutable"] as? String)?.replacingOccurrences(of: "\\", with: "/")
            let directExe = launchRel.map { installDir.appendingPathComponent($0) }

            let launchExe: URL
            let launchArgs: [String]
            let workDir: URL
            if let epicLauncher, !namespace.isEmpty, !itemID.isEmpty {
                launchExe = epicLauncher
                launchArgs = ["com.epicgames.launcher://apps/\(namespace)%3A\(itemID)%3A\(appName)?action=launch&silent=true"]
                workDir = epicLauncher.deletingLastPathComponent()
            } else if let directExe, fm.fileExists(atPath: directExe.path) {
                launchExe = directExe
                launchArgs = []
                workDir = installDir
            } else {
                continue
            }

            games.append(StoreGame(
                store: .epic,
                storeGameID: appName,
                name: displayName,
                prefixID: prefixID,
                installDirectory: installDir,
                launchExecutable: launchExe,
                launchArguments: launchArgs,
                workingDirectory: workDir,
                artworkURL: nil
            ))
        }
        return games
    }

    // MARK: - GOG Galaxy

    public static func scanGOG(prefixRoot: URL, prefixID: UUID) -> [StoreGame] {
        let fm = FileManager.default
        let driveC = prefixRoot.appendingPathComponent("drive_c", isDirectory: true)
        let roots = [
            driveC.appendingPathComponent("GOG Games", isDirectory: true),
            driveC.appendingPathComponent("Program Files (x86)/GOG Galaxy/Games", isDirectory: true),
            driveC.appendingPathComponent("Program Files/GOG Galaxy/Games", isDirectory: true),
        ]

        var games: [StoreGame] = []
        var seenIDs = Set<String>()

        for root in roots {
            guard let subdirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
                continue
            }
            for dir in subdirs {
                guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
                for file in files where file.lastPathComponent.hasPrefix("goggame-") && file.pathExtension.lowercased() == "info" {
                    guard let data = try? Data(contentsOf: file),
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let gameID = json["gameId"] as? String, !gameID.isEmpty,
                          seenIDs.insert(gameID).inserted,
                          let name = json["name"] as? String, !name.isEmpty,
                          let playTasks = json["playTasks"] as? [[String: Any]]
                    else { continue }

                    let primary = playTasks.first(where: { ($0["isPrimary"] as? Bool) == true && ($0["type"] as? String) == "FileTask" })
                        ?? playTasks.first(where: { ($0["type"] as? String) == "FileTask" })
                    guard let task = primary,
                          let rawPath = task["path"] as? String, !rawPath.isEmpty
                    else { continue }

                    let relPath = rawPath.replacingOccurrences(of: "\\", with: "/")
                    let exeURL = dir.appendingPathComponent(relPath)
                    guard fm.fileExists(atPath: exeURL.path) else { continue }

                    let argsString = (task["arguments"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let args = argsString.isEmpty ? [] : argsString.split(separator: " ").map(String.init)
                    let workDir: URL
                    if let wdRaw = task["workingDir"] as? String, !wdRaw.isEmpty {
                        workDir = dir.appendingPathComponent(wdRaw.replacingOccurrences(of: "\\", with: "/"), isDirectory: true)
                    } else {
                        workDir = exeURL.deletingLastPathComponent()
                    }

                    games.append(StoreGame(
                        store: .gog,
                        storeGameID: gameID,
                        name: name,
                        prefixID: prefixID,
                        installDirectory: dir,
                        launchExecutable: exeURL,
                        launchArguments: args,
                        workingDirectory: workDir,
                        artworkURL: nil
                    ))
                }
            }
        }
        return games
    }

    // MARK: - EA App / Origin

    public static func scanEA(prefixRoot: URL, prefixID: UUID) -> [StoreGame] {
        let fm = FileManager.default
        let driveC = prefixRoot.appendingPathComponent("drive_c", isDirectory: true)
        let roots = [
            driveC.appendingPathComponent("Program Files/EA Games", isDirectory: true),
            driveC.appendingPathComponent("Program Files (x86)/Origin Games", isDirectory: true),
        ]

        var games: [StoreGame] = []
        for root in roots {
            guard let subdirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
                continue
            }
            for dir in subdirs {
                let xmlURL = dir.appendingPathComponent("__Installer/installerdata.xml")
                guard let xmlText = try? String(contentsOf: xmlURL, encoding: .utf8) else { continue }
                let title = firstXMLTagValue(in: xmlText, tag: "gameTitle", preferredAttr: "locale=\"en_US\"")
                    ?? firstXMLTagValue(in: xmlText, tag: "gameTitle", preferredAttr: nil)
                    ?? dir.lastPathComponent
                guard let rawFilePath = firstXMLTagValue(in: xmlText, tag: "filePath", preferredAttr: nil) else { continue }
                let cleaned = rawFilePath
                    .replacingOccurrences(of: "[HKEY_LOCAL_MACHINE\\", with: "")
                    .replacingOccurrences(of: "]", with: "")
                    .replacingOccurrences(of: "\\", with: "/")
                let exeURL = dir.appendingPathComponent(cleaned)
                guard fm.fileExists(atPath: exeURL.path) else { continue }

                games.append(StoreGame(
                    store: .ea,
                    storeGameID: dir.lastPathComponent,
                    name: title,
                    prefixID: prefixID,
                    installDirectory: dir,
                    launchExecutable: exeURL,
                    launchArguments: [],
                    workingDirectory: exeURL.deletingLastPathComponent(),
                    artworkURL: nil
                ))
            }
        }
        return games
    }

    // MARK: - Ubisoft Connect

    public static func scanUbisoft(prefixRoot: URL, prefixID: UUID) -> [StoreGame] {
        let fm = FileManager.default
        let root = prefixRoot.appendingPathComponent("drive_c/Program Files (x86)/Ubisoft/Ubisoft Game Launcher/games", isDirectory: true)
        guard let subdirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return []
        }

        var games: [StoreGame] = []
        for dir in subdirs {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue,
                  let exeURL = findMainExecutable(in: dir)
            else { continue }

            games.append(StoreGame(
                store: .ubisoft,
                storeGameID: dir.lastPathComponent,
                name: dir.lastPathComponent,
                prefixID: prefixID,
                installDirectory: dir,
                launchExecutable: exeURL,
                launchArguments: [],
                workingDirectory: exeURL.deletingLastPathComponent(),
                artworkURL: nil
            ))
        }
        return games
    }

    // MARK: - Helpers

    /// Parses simple quoted Valve KeyValues (`"key" "value"`) from `.acf` / `.vdf` files (lowercased keys).
    static func parseKeyValuePairs(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        let pattern = #"\"([^\"]+)\"\s+\"([^\"]*)\""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return result }
        let nsText = text as NSString
        for match in regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
            let key = nsText.substring(with: match.range(at: 1)).lowercased()
            let value = nsText.substring(with: match.range(at: 2)).replacingOccurrences(of: "\\\\", with: "\\")
            if result[key] == nil {
                result[key] = value
            }
        }
        return result
    }

    /// Extracts all `"path" "..."` entries from Steam's `libraryfolders.vdf`.
    static func parseSteamLibraryPaths(fromVDF text: String) -> [String] {
        let pattern = #"\"path\"\s+\"([^\"]+)\""#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let nsText = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)).map {
            nsText.substring(with: $0.range(at: 1)).replacingOccurrences(of: "\\\\", with: "\\")
        }
    }

    /// Maps a Windows path (e.g. `C:\Games\Foo`) to a macOS URL via the prefix's `dosdevices/<drive>:` symlink.
    public static func resolveWindowsPath(_ winPath: String, in prefixRoot: URL) -> URL? {
        let normalized = winPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.count >= 3 else { return nil }
        let idx1 = normalized.index(after: normalized.startIndex)
        guard normalized[idx1] == ":" else { return nil }
        let drive = String(normalized.prefix(1)).lowercased()
        let restStart = normalized.index(normalized.startIndex, offsetBy: 2)
        let rest = normalized[restStart...].replacingOccurrences(of: "\\", with: "/").trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        let linkURL = prefixRoot.appendingPathComponent("dosdevices/\(drive):")
        let driveRoot: URL
        if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path) {
            if dest.hasPrefix("/") {
                driveRoot = URL(fileURLWithPath: dest, isDirectory: true)
            } else {
                driveRoot = linkURL.deletingLastPathComponent().appendingPathComponent(dest, isDirectory: true).standardizedFileURL
            }
        } else if drive == "c" {
            driveRoot = prefixRoot.appendingPathComponent("drive_c", isDirectory: true)
        } else {
            return nil
        }
        return rest.isEmpty ? driveRoot : driveRoot.appendingPathComponent(rest, isDirectory: true)
    }

    private static func firstXMLTagValue(in text: String, tag: String, preferredAttr: String?) -> String? {
        let attrPattern = preferredAttr.map { "[^>]*\(NSRegularExpression.escapedPattern(for: $0))[^>]*" } ?? "[^>]*"
        let pattern = "<\(tag)\(attrPattern)>([^<]+)</\(tag)>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let nsText = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: nsText.length)) else { return nil }
        return nsText.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func findMainExecutable(in directory: URL) -> URL? {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else {
            return nil
        }
        let candidates = items.filter { url in
            guard url.pathExtension.lowercased() == "exe" else { return false }
            let lower = url.lastPathComponent.lowercased()
            return !ignoredExecutablePrefixes.contains { lower.hasPrefix($0) }
        }
        return candidates.max { a, b in
            let sa = (try? a.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let sb = (try? b.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return sa < sb
        }
    }
}
