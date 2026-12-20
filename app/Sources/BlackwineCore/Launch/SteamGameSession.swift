// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// Keep paths in memory for one request only. A shortcut ID (or a Steam status)
/// does not by itself identify a process that BlackWine may ask to quit.
public struct SteamGameTarget: Sendable {
    let prefix: String
    let executable: String?
    let installedFolder: String?

    public struct ProcessIdentity: Equatable, Sendable {
        public let pid: Int32
        public let name: String
        let path: String
        let birth: UInt64
    }

    fileprivate func key(_ input: String) -> String? {
        var path = input.replacingOccurrences(of: "\\", with: "/").precomposedStringWithCanonicalMapping.lowercased()
        if path.hasPrefix("z:/") { path.removeFirst(2) }
        let drive = prefix.lowercased() + "/drive_c/"
        if path.hasPrefix(drive) { path = "c:/" + path.dropFirst(drive.count) }
        guard path.hasPrefix("c:/") || path.hasPrefix("/"), !path.contains("//"),
              !path.contains("\""), !path.contains("/../"), !path.contains("/./") else { return nil }
        return path
    }

    func matches(_ process: WinePrefixProcess) -> Bool {
        guard process.pid > 1, PrefixProcessInspector.normalizePrefixPath(process.winePrefix) == prefix,
              ["wine", "wine64", "wine-preloader", "wine64-preloader"].contains((process.executablePath as NSString).lastPathComponent),
              !PrefixProcessInspector.isBackgroundService(process),
              let path = key(process.programPath), path.hasSuffix(".exe"),
              !process.programName.hasPrefix("steam"), !process.programName.hasPrefix("gameoverlay"),
              !process.programName.hasPrefix("crashreport"), !process.programName.hasPrefix("unins") else { return false }
        if let installedFolder, let folder = key(installedFolder) {
            return path.hasPrefix(folder + "/")
        }
        guard let executable, let target = key(executable), target.hasSuffix(".exe") else { return false }
        if path == target { return true }
        // Unreal commonly replaces a small top-level bootstrapper with the game.
        // Never widen a shortcut to any EXE in the same directory.
        let folder = (target as NSString).deletingLastPathComponent
        guard folder != "/", folder != "c:", path.hasPrefix(folder + "/") else { return false }
        let parts = path.dropFirst(folder.count + 1).split(separator: "/")
        return parts.count == 4 && parts[1] == "binaries" && parts[2] == "win64"
            && parts[3] == parts[0] + "-win64-shipping.exe"
            && parts[0] == ((target as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    static func birth(_ pid: Int32) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    public func candidates() -> [ProcessIdentity]? {
        guard let snapshot = PrefixProcessInspector.processSnapshot(inPrefix: prefix) else { return nil }
        var identities: [ProcessIdentity] = []
        for process in snapshot where matches(process) {
            guard let birth = Self.birth(process.pid) else { return nil }
            identities.append(ProcessIdentity(pid: process.pid, name: process.programName,
                                              path: process.programPath, birth: birth))
        }
        return preferredCandidates(identities)
    }

    /// Some launchers wait for their shipping binary instead of exiting.
    /// Only collapse the exact launcher + verified child pair, never two copies.
    func preferredCandidates(_ identities: [ProcessIdentity]) -> [ProcessIdentity] {
        guard let executable, let launcher = key(executable), identities.count == 2,
              identities.filter({ key($0.path) == launcher }).count == 1 else { return identities }
        return identities.filter { key($0.path) != launcher }
    }

    public func stillMatches(_ identity: ProcessIdentity) -> Bool {
        guard let process = PrefixProcessInspector.inspectProcess(pid: identity.pid),
              matches(process), process.programPath == identity.path else { return false }
        return Self.birth(process.pid) == identity.birth
    }
}

extension SteamLibrary {
    /// Only address the registered Windows client. A second game can have
    /// started in Steam itself, outside BlackWine's list of pending plays.
    func idleClient(in processes: [WinePrefixProcess]) -> WinePrefixProcess? {
        let path = PrefixProcessInspector.normalizePrefixPath(prefix.path.path)
        let target = SteamGameTarget(prefix: path, executable: nil, installedFolder: nil)
        guard let exe = target.key(client.executableURL.path) else { return nil }
        let bin = exe.dropLast("steam.exe".count) + "bin/"
        var found: WinePrefixProcess?
        for process in processes {
            guard PrefixProcessInspector.normalizePrefixPath(process.winePrefix) == path else { return nil }
            if PrefixProcessInspector.backgroundServiceNames.contains(process.programName) { continue }
            // Wine's start /wait wrapper stays alive until Steam exits.
            if process.programPath.lowercased() == "start.exe" { continue }
            guard let program = target.key(process.programPath) else { return nil }
            if program == "c:/windows/system32/start.exe" { continue }
            if process.programName == "steamwebhelper.exe", program.hasPrefix(bin) { continue }
            guard program == exe, found == nil,
                  ["wine", "wine64", "wine-preloader", "wine64-preloader"].contains(
                    (process.executablePath as NSString).lastPathComponent
                  ) else { return nil }
            found = process
        }
        return found
    }

    func shutdownRequest(backend: WineBackend, runtime: WineRuntime, logLevel: LogLevel) throws
        -> (command: LaunchCommand, pid: Int32, birth: UInt64)? {
        let command = try command(for: .shutdown, backend: backend, runtime: runtime, logLevel: logLevel)
        guard let processes = PrefixProcessInspector.processSnapshot(inPrefix: prefix.path.path) else {
            throw BlackwineError.launchFailed(L10n.t(en: "Could not check running games.", es: "No se pudieron comprobar los juegos activos."))
        }
        guard processes.contains(where: { $0.programName == "steam.exe" }) else { return nil }
        guard let steam = idleClient(in: processes), let birth = SteamGameTarget.birth(steam.pid) else {
            throw BlackwineError.launchFailed(L10n.t(
                en: "Another process is active. Check Steam before quitting.",
                es: "Hay otro proceso activo. Revisá Steam antes de cerrar."
            ))
        }
        return (command, steam.pid, birth)
    }

    /// A successful 'start' only confirms delivery. Hold the launch gate
    /// until the original client exits, including any Steam Cloud sync.
    public func shutdownIfIdle(backend: WineBackend, runtime: WineRuntime, logLevel: LogLevel) async throws {
        guard let request = try shutdownRequest(backend: backend, runtime: runtime, logLevel: logLevel) else { return }
        let result = try await Self.send(request.command)
        guard result == .exited(code: 0) else { throw BlackwineError.launchFailed(result.summary) }
        for _ in 0..<60 {
            if SteamGameTarget.birth(request.pid) != request.birth { return }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw BlackwineError.launchFailed(L10n.t(
            en: "Steam is still running. Check for pending downloads or cloud sync.",
            es: "Steam sigue abierto. Revisá si hay descargas o sincronizaciones pendientes."
        ))
    }

    public func gameTarget(for action: Action) -> SteamGameTarget? {
        let path = PrefixProcessInspector.normalizePrefixPath(prefix.path.path)
        switch action {
        case .shortcut(let link):
            guard let executable = shortcutPath(link) else { return nil }
            return SteamGameTarget(prefix: path, executable: executable, installedFolder: nil)
        case .play(let id):
            var folders = Set<String>()
            _ = manifests { item, url in
                if item == id { folders.insert(windowsPath(for: url)) }
            }
            guard folders.count == 1 else { return nil }
            return SteamGameTarget(prefix: path, executable: nil, installedFolder: folders.first)
        default: return nil
        }
    }
}

public struct SteamGameSession: Sendable {
    public typealias Identity = SteamGameTarget.ProcessIdentity
    public enum Phase: Equatable, Sendable {
        case opening, running(Identity), ambiguous, stopping, unconfirmed, ended
    }

    public private(set) var phase: Phase = .opening
    private var previous: Identity?
    private var missingSince: Duration?
    private var stoppingSince: Duration?
    private var seen = false

    public init() {}

    public mutating func requestedQuit(at elapsed: Duration) {
        guard case .running = phase else { return }
        phase = .stopping
        stoppingSince = elapsed
    }

    public mutating func observe(_ processes: [Identity]?, elapsed: Duration, steamReportedExit: Bool = false) {
        guard phase != .ended else { return }
        defer { previous = processes?.count == 1 ? processes?.first : nil }
        guard let processes else {
            missingSince = nil
            phase = elapsed >= .seconds(90) ? .unconfirmed : .opening
            return
        }
        if !processes.isEmpty {
            missingSince = nil
            guard processes.count == 1, let current = processes.first else {
                seen = true
                phase = .ambiguous
                return
            }
            if current == previous {
                seen = true
                if let stoppingSince, elapsed - stoppingSince < .seconds(15) {
                    phase = .stopping
                } else {
                    phase = .running(current)
                }
            } else {
                stoppingSince = nil
                phase = elapsed >= .seconds(90) && !seen ? .unconfirmed : .opening
            }
        } else if seen || steamReportedExit {
            if missingSince == nil { missingSince = elapsed }
            phase = elapsed - (missingSince ?? elapsed) >= .seconds(10)
                ? .ended : (stoppingSince == nil ? .opening : .stopping)
        } else {
            phase = elapsed >= .seconds(90) ? .unconfirmed : .opening
        }
    }
}
