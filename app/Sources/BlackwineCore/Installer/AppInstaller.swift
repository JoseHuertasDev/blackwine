// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct ExecutableCandidate: Hashable, Sendable {
    public var relativePath: String
    public var score: Int
    public var machine: PEMachine?
    public var subsystem: PESubsystem?
    public var fromStartMenuShortcut: Bool
    public var shortcutName: String?
    /// Exact name of the `.lnk` file created on the Windows Desktop (e.g. `Steam` from `Desktop/Steam.lnk`), if any.
    public var desktopShortcutName: String? = nil
    public var shortcutArguments: [String] = []
    /// Working directory from the Start Menu `.lnk`, relative to `drive_c` (e.g. `Program Files/GravityMark/bin`).
    public var shortcutWorkingDirectory: String? = nil
    /// Resolved macOS URL when the executable lives outside `drive_c` (e.g. on an external drive mapped via `dosdevices/`).
    public var executableURL: URL? = nil
    /// Resolved macOS working directory URL when the shortcut's working directory lives outside `drive_c`.
    public var shortcutWorkingDirectoryURL: URL? = nil

    public func resolvedExecutableURL(in prefix: WinePrefix) -> URL {
        executableURL ?? prefix.driveC.appendingPathComponent(relativePath)
    }

    public func resolvedWorkingDirectoryURL(in prefix: WinePrefix) -> URL? {
        if let shortcutWorkingDirectoryURL { return shortcutWorkingDirectoryURL }
        return shortcutWorkingDirectory.map { prefix.driveC.appendingPathComponent($0, isDirectory: true) }
    }
}

/// Discovers installed Windows executables by combining `drive_c` diffing with newly created
/// Start Menu `.lnk` shortcuts, favoring GUI executables (`7zFM.exe`, `notepad++.exe`) over CLI/uninstallers.
public enum AppInstaller {
    private static let skippedTopFolders: Set<String> = ["windows"]
    private static let ignoredNameFragments = [
        "unins", "uninstall", "setup", "installer", "vc_redist", "vcredist", "dxsetup", "dxwebsetup",
        "crashreport", "crashpad", "updater", "gup", "redist", "dotnet", "unrealcefsubprocess"
    ]

    public struct PrefixSnapshot: Sendable {
        public var executables: Set<String>
        public var startMenuLinks: Set<URL>
    }

    public static func snapshot(of prefix: WinePrefix, fileManager: FileManager = .default) -> PrefixSnapshot {
        PrefixSnapshot(
            executables: executables(in: prefix, fileManager: fileManager),
            startMenuLinks: startMenuShortcuts(in: prefix, fileManager: fileManager)
        )
    }

    public static func executables(in prefix: WinePrefix, limit: Int = 60_000, fileManager: FileManager = .default) -> Set<String> {
        let root = prefix.driveC.standardizedFileURL.resolvingSymlinksInPath()
        let base = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard let walker = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        var found: Set<String> = []
        var seen = 0
        for case let url as URL in walker {
            seen += 1
            if seen > limit { break }
            let relative = String(url.standardizedFileURL.path.dropFirst(base.count))
            let parts = relative.split(separator: "/")
            if parts.count == 1, skippedTopFolders.contains(parts[0].lowercased()) {
                walker.skipDescendants()
                continue
            }
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
                walker.skipDescendants()
                continue
            }
            if url.pathExtension.lowercased() == "exe" {
                found.insert(relative)
            }
        }
        return found
    }

    public static func startMenuShortcuts(in prefix: WinePrefix, fileManager: FileManager = .default) -> Set<URL> {
        let roots = [
            prefix.driveC.appendingPathComponent("ProgramData/Microsoft/Windows/Start Menu"),
            prefix.driveC.appendingPathComponent("users"),
        ]
        var links: Set<URL> = []
        for root in roots where fileManager.fileExists(atPath: root.path) {
            guard let walker = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let url as URL in walker {
                if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
                    walker.skipDescendants()
                    continue
                }
                if url.pathExtension.lowercased() == "lnk" {
                    links.insert(url.standardizedFileURL)
                }
            }
        }
        return links
    }

    /// Ranks newly installed executables, preferring GUI targets pointed to by new Start Menu `.lnk` files.
    public static func detectInstalledCandidates(
        before: PrefixSnapshot,
        after: PrefixSnapshot,
        prefix: WinePrefix,
        fileManager: FileManager = .default
    ) -> [ExecutableCandidate] {
        let addedExes = after.executables.subtracting(before.executables)
        let addedLinks = after.startMenuLinks.subtracting(before.startMenuLinks)

        // lowercased relative drive_c path (or `<drive>:/...` for external drives) → shortcut metadata
        struct ShortcutMeta {
            var name: String
            var desktopName: String?
            var args: [String]
            var workingDirectory: String?
            var workingDirectoryURL: URL?
            var executableURL: URL?
            var isDesktop: Bool
            var isAuxiliary: Bool
        }
        let auxiliaryKeywords = [
            "recovery", "repair", "updater", "uninstall", "safe mode", "safemode", "diagnostic", "error reporter"
        ]
        let sortedLinks = addedLinks.sorted { $0.path < $1.path }
        var shortcutTargets: [String: ShortcutMeta] = [:]
        var resolvedLinks: [(url: URL, rel: String, meta: ShortcutMeta)] = []

        for linkURL in sortedLinks {
            guard let parsed = WindowsShortcutParser.parse(linkURL) else { continue }
            let rel: String
            let externalURL: URL?
            if let inDriveC = WindowsShortcutParser.resolveInPrefix(parsed.targetWindowsPath, prefix: prefix) {
                rel = inDriveC
                externalURL = nil
            } else if let resolvedURL = WindowsShortcutParser.resolveURL(
                parsed.targetWindowsPath, prefix: prefix, fileManager: fileManager
            ) {
                rel = parsed.targetWindowsPath.trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "\\", with: "/")
                externalURL = resolvedURL
            } else {
                continue
            }
            let lower = rel.lowercased()
            guard lower.hasSuffix(".exe") else { continue }
            let isDesktop = isDesktopShortcut(linkURL)
            let stem = linkURL.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = isDesktop ? (stem.isEmpty ? parsed.displayName : stem) : parsed.displayName
            let lowerStem = stem.lowercased()
            let lowerDisplay = displayName.lowercased()
            let isAuxiliary = auxiliaryKeywords.contains { lowerStem.contains($0) || lowerDisplay.contains($0) }
            let wdRel = shortcutWorkingDirectory(parsed, prefix: prefix)
            let wdURL: URL? = (wdRel == nil)
                ? parsed.workingDirectory.flatMap {
                    WindowsShortcutParser.resolveURL($0, prefix: prefix, fileManager: fileManager)
                }
                : nil
            let meta = ShortcutMeta(
                name: displayName,
                desktopName: isDesktop ? displayName : nil,
                args: parseShortcutArguments(parsed.arguments),
                workingDirectory: wdRel,
                workingDirectoryURL: wdURL,
                executableURL: externalURL,
                isDesktop: isDesktop,
                isAuxiliary: isAuxiliary
            )
            resolvedLinks.append((linkURL, rel, meta))

            if var existing = shortcutTargets[lower] {
                let candidateBeatsExisting =
                    (meta.isDesktop && !existing.isDesktop)
                    || (meta.isDesktop == existing.isDesktop && !meta.isAuxiliary && existing.isAuxiliary)
                if candidateBeatsExisting {
                    // Keep the winning shortcut's own arguments intact so e.g. `EA.lnk` (no args)
                    // never inherits `-recovery` from `App Recovery.lnk`.
                    var updated = meta
                    if updated.args.isEmpty,
                       !existing.isAuxiliary,
                       updated.name.caseInsensitiveCompare(existing.name) == .orderedSame {
                        updated.args = existing.args
                    }
                    if updated.workingDirectory == nil, !updated.isAuxiliary {
                        updated.workingDirectory = existing.workingDirectory
                    }
                    if updated.workingDirectoryURL == nil, !updated.isAuxiliary {
                        updated.workingDirectoryURL = existing.workingDirectoryURL
                    }
                    shortcutTargets[lower] = updated
                } else if meta.isDesktop == existing.isDesktop,
                          !meta.isAuxiliary,
                          existing.name.caseInsensitiveCompare(meta.name) == .orderedSame {
                    if existing.args.isEmpty, !meta.args.isEmpty {
                        existing.args = meta.args
                    }
                    if existing.workingDirectory == nil, let wd = meta.workingDirectory {
                        existing.workingDirectory = wd
                    }
                    if existing.workingDirectoryURL == nil, let wdURL = meta.workingDirectoryURL {
                        existing.workingDirectoryURL = wdURL
                    }
                    shortcutTargets[lower] = existing
                }
            } else {
                shortcutTargets[lower] = meta
            }
        }

        var candidates: [ExecutableCandidate] = []
        var visitedLower = Set<String>()

        func evaluate(
            relativePath: String,
            shortcutName: String?,
            desktopShortcutName: String?,
            shortcutArguments: [String],
            shortcutWorkingDirectory: String? = nil,
            shortcutWorkingDirectoryURL: URL? = nil,
            executableURL: URL? = nil
        ) {
            let key = relativePath.lowercased()
            guard visitedLower.insert(key).inserted else { return }
            let url = executableURL ?? prefix.driveC.appendingPathComponent(relativePath)
            guard fileManager.fileExists(atPath: url.path) else { return }
            let info = try? PEInspector.inspect(url)
            guard let info, !info.isDLL, info.machine.isSupportedByBlackwine else { return }
            let s = score(
                relativePath: relativePath,
                info: info,
                fromShortcut: shortcutName != nil,
                shortcutName: shortcutName
            )
            candidates.append(ExecutableCandidate(
                relativePath: relativePath,
                score: s,
                machine: info.machine,
                subsystem: info.subsystem,
                fromStartMenuShortcut: shortcutName != nil,
                shortcutName: shortcutName,
                desktopShortcutName: desktopShortcutName,
                shortcutArguments: shortcutArguments,
                shortcutWorkingDirectory: shortcutWorkingDirectory,
                executableURL: executableURL,
                shortcutWorkingDirectoryURL: shortcutWorkingDirectoryURL
            ))
        }

        // First evaluate targets referenced by newly created Desktop / Start Menu .lnk shortcuts.
        for entry in resolvedLinks {
            let lower = entry.rel.lowercased()
            if let meta = shortcutTargets[lower] {
                evaluate(
                    relativePath: entry.rel,
                    shortcutName: meta.name,
                    desktopShortcutName: meta.desktopName,
                    shortcutArguments: meta.args,
                    shortcutWorkingDirectory: meta.workingDirectory,
                    shortcutWorkingDirectoryURL: meta.workingDirectoryURL,
                    executableURL: meta.executableURL
                )
            }
        }

        // Then evaluate all newly created executables under drive_c.
        for rel in addedExes {
            let meta = shortcutTargets[rel.lowercased()]
            evaluate(
                relativePath: rel,
                shortcutName: meta?.name,
                desktopShortcutName: meta?.desktopName,
                shortcutArguments: meta?.args ?? [],
                shortcutWorkingDirectory: meta?.workingDirectory
            )
        }

        return candidates.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.relativePath < rhs.relativePath
        }
    }

    /// When a user chose a specific EXE, never scan its parent or substitute a
    /// different file, even if another one has the same name and a higher score.
    public static func existingGamePaths(at url: URL) -> [String] {
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) else { return [] }
        if directory.boolValue { return scanFolder(url).map(\.relativePath) }
        guard url.pathExtension.lowercased() == "exe",
              let info = try? PEInspector.inspect(url), !info.isDLL, info.machine.isSupportedByBlackwine else { return [] }
        return [url.lastPathComponent]
    }

    /// Scans a standalone folder (for portable apps or already-extracted folders) and ranks its main `.exe`.
    public static func scanFolder(_ folder: URL, maxDepth: Int = 5, fileManager: FileManager = .default) -> [ExecutableCandidate] {
        let base = folder.standardizedFileURL.resolvingSymlinksInPath()
        let basePath = base.path.hasSuffix("/") ? base.path : base.path + "/"
        guard let walker = fileManager.enumerator(
            at: base,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        var results: [ExecutableCandidate] = []
        for case let url as URL in walker {
            if Task.isCancelled { break }
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
            guard resolved.path.hasPrefix(basePath) else { walker.skipDescendants(); continue }
            let rel = String(resolved.path.dropFirst(basePath.count))
            let depth = rel.split(separator: "/").count - 1
            if depth >= maxDepth { walker.skipDescendants() }
            guard url.pathExtension.lowercased() == "exe" else { continue }
            guard let info = try? PEInspector.inspect(url), !info.isDLL, info.machine.isSupportedByBlackwine else { continue }
            results.append(ExecutableCandidate(
                relativePath: rel,
                score: score(relativePath: rel, info: info, fromShortcut: false, shortcutName: nil),
                machine: info.machine,
                subsystem: info.subsystem,
                fromStartMenuShortcut: false,
                shortcutName: nil,
                shortcutArguments: []
            ))
        }
        return results.sorted { $0.score != $1.score ? $0.score > $1.score : $0.relativePath < $1.relativePath }
    }

    /// Returns `true` when `linkURL` resides inside a Windows `Desktop` folder (e.g. `users/Public/Desktop/Steam.lnk`).
    public static func isDesktopShortcut(_ linkURL: URL) -> Bool {
        linkURL.pathComponents.contains { $0.caseInsensitiveCompare("Desktop") == .orderedSame }
    }

    /// Resolves a shortcut's `C:\...` working directory into a `drive_c`-relative path (no trailing slash).
    public static func shortcutWorkingDirectory(_ shortcut: WindowsShortcut, prefix: WinePrefix) -> String? {
        guard let wd = shortcut.workingDirectory,
              let rel = WindowsShortcutParser.resolveInPrefix(wd, prefix: prefix) else { return nil }
        var trimmed = rel
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        return trimmed
    }

    public static func parseShortcutArguments(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        let trimmed = WindowsShortcutParser.truncatingAtNUL(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var args: [String] = []
        var current = ""
        var inQuotes = false
        for ch in trimmed {
            if ch == "\"" {
                inQuotes.toggle()
            } else if ch.isWhitespace && !inQuotes {
                if !current.isEmpty {
                    args.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { args.append(current) }
        return args
    }

    public static func setupCommand(
        installer: URL,
        prefix: WinePrefix,
        runtime: WineRuntime,
        backend: WineBackend,
        appName: String? = nil
    ) throws -> LaunchCommand {
        let resolvedName = appName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveName = (resolvedName?.isEmpty == false)
            ? resolvedName!
            : WindowsEntryClassifier.suggestedName(for: installer)
        if installer.pathExtension.lowercased() == "msi" {
            return try backend.wineToolCommand(
                ["msiexec", "/i", WineBackend.windowsPath(for: installer)],
                prefix: prefix,
                runtime: runtime,
                appName: effectiveName,
                iconICNSURL: Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
            )
        }
        let tempApp = WindowsApp(
            name: effectiveName,
            kind: .application,
            folder: installer.deletingLastPathComponent(),
            executableRelativePath: installer.lastPathComponent,
            prefixID: prefix.id
        )
        return try backend.launchCommand(for: tempApp, prefix: prefix, runtime: runtime)
    }

    static let knownGameLaunchers: Set<String> = [
        "steam.exe", "epicgameslauncher.exe", "galaxyclient.exe", "battle.net.exe",
        "ealauncher.exe", "eadesktop.exe", "ubisoftconnect.exe", "upc.exe", "playnite.desktopapp.exe",
        "playnite.fullscreenapp.exe", "heroic.exe", "itch.exe"
    ]

    /// Heuristic to classify whether an installed executable is likely a DirectX/Vulkan game or game launcher vs desktop app.
    public static func detectKind(executableURL: URL) -> AppKind {
        let exeName = executableURL.lastPathComponent.lowercased()
        if knownGameLaunchers.contains(exeName) {
            return .game
        }
        let folder = executableURL.deletingLastPathComponent()
        let siblingDLLs = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .map { $0.lastPathComponent.lowercased() }
        let gameHints = ["steam_api", "unityplayer.dll", "d3d12.dll", "nvngx_dlss", "amd_fidelityfx", "xinput1_3.dll", "eos_sdk"]
        if siblingDLLs.contains(where: { dll in gameHints.contains(where: { dll.contains($0) }) }) {
            return .game
        }
        return .application
    }

    private static func score(relativePath: String, info: PEInfo, fromShortcut: Bool, shortcutName: String?) -> Int {
        let filename = (relativePath as NSString).lastPathComponent.lowercased()
        let lowerPath = relativePath.lowercased()
        if ignoredNameFragments.contains(where: { filename.contains($0) })
            || lowerPath.contains("redist")
            || lowerPath.contains("package cache") {
            return -100
        }
        if let shortcutName, ignoredNameFragments.contains(where: { shortcutName.lowercased().contains($0) }) {
            return -80
        }
        let depth = relativePath.split(separator: "/").count - 1
        var value = 50 - depth * 4
        if fromShortcut { value += 60 }
        if info.subsystem == .gui { value += 35 } else if info.subsystem == .console { value -= 20 }
        if info.machine == .arm64 || info.machine == .arm64ec { value += 10 }
        if info.machine == .x64 { value += 5 }
        if filename.contains("fm.exe") || filename.contains("gui") { value += 8 }
        return value
    }
}
