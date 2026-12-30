// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// Logical persistent stores shared between `BlackWine.app`, `blackwine-host`,
/// `blackwinectl`, and `blackwine-mcp`.
public enum StoreChangeKind: String, Codable, CaseIterable, Sendable {
    case library
    case prefixes
    case settings
    case sessions
    case memory
}

/// Cross-process change notifications so an open `BlackWine.app` reloads
/// edits made by `blackwinectl` (and vice versa) without requiring the user to close the app.
public enum StoreChangeNotifier {
    public static let notificationName = Notification.Name("io.blackwine.storeDidChange")

    public static func post(_ kind: StoreChangeKind, supportDirectory: URL = AppSettings.supportDirectory) {
        DistributedNotificationCenter.default().postNotificationName(
            notificationName,
            object: supportDirectory.standardizedFileURL.path,
            userInfo: [
                "store": kind.rawValue,
                "pid": NSNumber(value: ProcessInfo.processInfo.processIdentifier),
            ],
            deliverImmediately: true
        )
    }

    public static func observe(
        supportDirectory: URL = AppSettings.supportDirectory,
        ignoreSelf: Bool = true,
        handler: @escaping @Sendable (StoreChangeKind) -> Void
    ) -> NSObjectProtocol {
        let targetPath = supportDirectory.standardizedFileURL.path
        let selfPID = ProcessInfo.processInfo.processIdentifier
        return DistributedNotificationCenter.default().addObserver(
            forName: notificationName,
            object: targetPath,
            queue: nil
        ) { note in
            if ignoreSelf,
               let pid = (note.userInfo?["pid"] as? NSNumber)?.int32Value,
               pid == selfPID {
                return
            }
            guard let raw = note.userInfo?["store"] as? String,
                  let kind = StoreChangeKind(rawValue: raw) else {
                return
            }
            handler(kind)
        }
    }
}

/// Advisory POSIX file lock (`flock`) for coordinating atomic read-modify-write
/// operations across separate processes (`BlackWine.app`, `blackwinectl`, `blackwine-host`).
public enum CoordinatedFileLock {
    public static func lockURL(for fileURL: URL) -> URL {
        let dir = fileURL.deletingLastPathComponent()
        let name = ".\(fileURL.lastPathComponent).lock"
        return dir.appendingPathComponent(name)
    }

    public static func withExclusiveLock<T>(on fileURL: URL, _ body: () throws -> T) throws -> T {
        let lockPath = lockURL(for: fileURL)
        do {
            try FileManager.default.createDirectory(
                at: lockPath.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            throw BlackwineError.persistenceFailed(error.localizedDescription)
        }
        let fd = open(lockPath.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw BlackwineError.persistenceFailed(
                "Could not open lock file \(lockPath.lastPathComponent): \(String(cString: strerror(errno)))"
            )
        }
        defer {
            _ = flock(fd, LOCK_UN)
            close(fd)
        }
        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw BlackwineError.persistenceFailed(
                "Could not lock \(lockPath.lastPathComponent): \(String(cString: strerror(errno)))"
            )
        }
        return try body()
    }
}

/// Locates bundled CLI/MCP binaries, installs a user-space symlink for `blackwinectl`,
/// and builds ready-to-paste client configs for Claude Desktop, Claude Code, Codex, and Cursor.
public enum AgentIntegrationInstaller {
    public struct CLIStatus: Codable, Equatable, Sendable {
        public var bundledCLIPath: String?
        public var bundledMCPPath: String?
        public var bundledMCPBPath: String?
        public var bundledSkillPath: String?
        public var installedSymlinkPath: String
        public var installedAliasPath: String
        /// Both links point to this CLI. A terminal's PATH may differ from the app's.
        public var isInstalledOnPath: Bool
        public var resolvedSymlinkTarget: String?

        public init(
            bundledCLIPath: String?,
            bundledMCPPath: String?,
            bundledMCPBPath: String?,
            bundledSkillPath: String?,
            installedSymlinkPath: String,
            installedAliasPath: String,
            isInstalledOnPath: Bool,
            resolvedSymlinkTarget: String?
        ) {
            self.bundledCLIPath = bundledCLIPath
            self.bundledMCPPath = bundledMCPPath
            self.bundledMCPBPath = bundledMCPBPath
            self.bundledSkillPath = bundledSkillPath
            self.installedSymlinkPath = installedSymlinkPath
            self.installedAliasPath = installedAliasPath
            self.isInstalledOnPath = isInstalledOnPath
            self.resolvedSymlinkTarget = resolvedSymlinkTarget
        }
    }

    public static var defaultInstallDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin", isDirectory: true)
    }

    public static func locateBinary(
        named name: String,
        bundle: Bundle = .main,
        executableURL: URL? = Bundle.main.executableURL,
        fileManager: FileManager = .default
    ) -> URL? {
        var candidates: [URL] = []
        if let exec = executableURL?.resolvingSymlinksInPath() {
            candidates.append(exec.deletingLastPathComponent().appendingPathComponent(name))
        }
        if let bundleExec = bundle.executableURL?.resolvingSymlinksInPath() {
            candidates.append(bundleExec.deletingLastPathComponent().appendingPathComponent(name))
        }
        let home = fileManager.homeDirectoryForCurrentUser
        for appURL in [
            URL(fileURLWithPath: "/Applications/BlackWine.app", isDirectory: true),
            home.appendingPathComponent("Applications/BlackWine.app", isDirectory: true),
        ] {
            candidates.append(appURL.appendingPathComponent("Contents/MacOS/\(name)"))
        }
        return candidates.first { fileManager.isExecutableFile(atPath: $0.path) }
    }

    public static func locateResource(
        relativePath: String,
        bundle: Bundle = .main,
        executableURL: URL? = Bundle.main.executableURL,
        fileManager: FileManager = .default
    ) -> URL? {
        var candidates: [URL] = []
        if let res = bundle.resourceURL {
            candidates.append(res.appendingPathComponent(relativePath))
        }
        if let exec = executableURL?.resolvingSymlinksInPath() {
            candidates.append(
                exec.deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .appendingPathComponent("Resources/\(relativePath)")
            )
        }
        let home = fileManager.homeDirectoryForCurrentUser
        for appURL in [
            URL(fileURLWithPath: "/Applications/BlackWine.app", isDirectory: true),
            home.appendingPathComponent("Applications/BlackWine.app", isDirectory: true),
        ] {
            candidates.append(appURL.appendingPathComponent("Contents/Resources/\(relativePath)"))
        }
        return candidates.first { fileManager.fileExists(atPath: $0.path) }
    }

    private static func cliTarget(_ source: URL?, fileManager: FileManager) -> URL? {
        guard let binary = source ?? locateBinary(named: "blackwinectl", fileManager: fileManager) else { return nil }
        let target = binary.resolvingSymlinksInPath()
        guard fileManager.isExecutableFile(atPath: target.path),
              (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return target
    }

    private enum LinkState { case missing, installed, occupied }

    private static func linkState(at link: URL, target: URL) -> LinkState {
        var info = stat()
        if lstat(link.path, &info) != 0 {
            return errno == ENOENT ? .missing : .occupied
        }
        guard info.st_mode & S_IFMT == S_IFLNK,
              link.resolvingSymlinksInPath().path == target.path else { return .occupied }
        return .installed
    }

    public static func status(
        installDirectory: URL = defaultInstallDirectory,
        sourceBinary: URL? = nil,
        fileManager: FileManager = .default
    ) -> CLIStatus {
        let cli = cliTarget(sourceBinary, fileManager: fileManager)
        let mcp = locateBinary(named: "blackwine-mcp", fileManager: fileManager)
        let mcpb = locateResource(relativePath: "BlackWine.mcpb", fileManager: fileManager)
        let skill = locateResource(relativePath: "skills/blackwine/SKILL.md", fileManager: fileManager)

        let linkURL = installDirectory.appendingPathComponent("blackwinectl")
        let aliasURL = installDirectory.appendingPathComponent("blackwine")
        let dest = (try? fileManager.destinationOfSymbolicLink(atPath: aliasURL.path))
            ?? (try? fileManager.destinationOfSymbolicLink(atPath: linkURL.path))
        let installed = cli.map { target in
            [aliasURL, linkURL].allSatisfy { linkState(at: $0, target: target) == .installed }
        } ?? false
        return CLIStatus(
            bundledCLIPath: cli?.path,
            bundledMCPPath: mcp?.path,
            bundledMCPBPath: mcpb?.path,
            bundledSkillPath: skill?.path,
            installedSymlinkPath: linkURL.path,
            installedAliasPath: aliasURL.path,
            isInstalledOnPath: installed,
            resolvedSymlinkTarget: dest
        )
    }

    @discardableResult
    public static func installCLISymlink(
        installDirectory: URL = defaultInstallDirectory,
        sourceBinary: URL? = nil,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard let target = cliTarget(sourceBinary, fileManager: fileManager) else {
            throw BlackwineError.executableNotFound(path: sourceBinary?.path ?? "blackwinectl")
        }
        try fileManager.createDirectory(at: installDirectory, withIntermediateDirectories: true)
        let alias = installDirectory.appendingPathComponent("blackwine")
        let links = [alias, installDirectory.appendingPathComponent("blackwinectl")]
        // Check both names before creating either. Even a dangling link may belong to the user.
        let missing = try links.filter { link in
            switch linkState(at: link, target: target) {
            case .missing: return true
            case .installed: return false
            case .occupied:
                throw BlackwineError.installFailed(L10n.t(
                    en: "Another item already uses \(link.path). Check it in Finder before trying again.",
                    es: "Ya existe otro elemento en \(link.path). Revisalo en Finder antes de volver a intentarlo."
                ))
            }
        }
        // Create only. If another installer races us, never unlink an entry to roll back.
        for link in missing {
            do {
                try fileManager.createSymbolicLink(at: link, withDestinationURL: target)
            } catch {
                guard linkState(at: link, target: target) == .installed else { throw error }
            }
        }
        return alias
    }

    public static func mcpClientConfigJSON(mcpBinaryPath: String? = nil) -> String {
        let binary = mcpBinaryPath
            ?? locateBinary(named: "blackwine-mcp")?.path
            ?? "/Applications/BlackWine.app/Contents/MacOS/blackwine-mcp"
        let payload: [String: Any] = [
            "mcpServers": [
                "blackwine": [
                    "command": binary,
                    "args": [] as [String],
                ]
            ]
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: payload,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}
