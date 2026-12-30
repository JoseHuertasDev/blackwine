// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

public struct WinePrefixProcess: Equatable, Sendable {
    public let pid: Int32
    public let executablePath: String
    public let commandLine: String
    public let winePrefix: String

    public init(pid: Int32, executablePath: String, commandLine: String, winePrefix: String) {
        self.pid = pid
        self.executablePath = executablePath
        self.commandLine = commandLine
        self.winePrefix = winePrefix
    }

    /// Executable token, preserving the path for matching installed shortcuts.
    var programPath: String {
        let candidate = commandLine.isEmpty ? executablePath : commandLine
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstToken: String
        if trimmed.hasPrefix("\"") {
            let afterQuote = trimmed.dropFirst()
            if let endQuote = afterQuote.firstIndex(of: "\"") {
                firstToken = String(afterQuote[..<endQuote])
            } else {
                firstToken = String(afterQuote)
            }
        } else if let exeRange = trimmed.range(of: ".exe", options: .caseInsensitive),
                  exeRange.upperBound == trimmed.endIndex || trimmed[exeRange.upperBound].isWhitespace {
            firstToken = String(trimmed[..<exeRange.upperBound])
        } else if let space = trimmed.firstIndex(where: \.isWhitespace) {
            firstToken = String(trimmed[..<space])
        } else {
            firstToken = trimmed
        }
        return firstToken
    }

    public var programName: String {
        let firstToken = programPath
        let slash = firstToken.lastIndex(of: "/")
        let bslash = firstToken.lastIndex(of: "\\")
        let sep: String.Index?
        switch (slash, bslash) {
        case let (s?, b?): sep = max(s, b)
        case let (s?, nil): sep = s
        case let (nil, b?): sep = b
        case (nil, nil): sep = nil
        }
        let base = sep.map { String(firstToken[firstToken.index(after: $0)...]) } ?? firstToken
        return base.lowercased()
    }
}

/// Pure-Darwin (`proc_listpids` + `KERN_PROCARGS2`) inspector for Wine processes belonging to a
/// specific `WINEPREFIX`, used for accurate child tracking, window activation, and orphan cleanup.
public enum PrefixProcessInspector {
    static let backgroundServiceNames: Set<String> = [
        "wineserver",
        "wineboot", "wineboot.exe",
        "services", "services.exe",
        "winedevice", "winedevice.exe",
        "plugplay", "plugplay.exe",
        "svchost", "svchost.exe",
        "rpcss", "rpcss.exe",
        "lsass", "lsass.exe",
        "explorer", "explorer.exe",
        "conhost", "conhost.exe",
        "winemenubuilder", "winemenubuilder.exe",
        "rundll32", "rundll32.exe",
        "eabackgroundservice", "eabackgroundservice.exe",
        "ealocalhostsvc", "ealocalhostsvc.exe",
        "eacefsubprocess", "eacefsubprocess.exe",
        "steamservice", "steamservice.exe",
        "steamsysinfo", "steamsysinfo.exe",
        "crashpad_handler", "crashpad_handler.exe",
        "steamerrorreporter", "steamerrorreporter.exe",
        "fexofflinecompiler64", "fexofflinecompiler64.exe",
        "fexofflinecompiler32", "fexofflinecompiler32.exe",
    ]

    public static func normalizePrefixPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    public static func isBackgroundService(_ process: WinePrefixProcess) -> Bool {
        let name = process.programName
        if backgroundServiceNames.contains(name) { return true }
        let lowerCmd = process.commandLine.lowercased()
        if lowerCmd.contains("\\windows\\system32\\") || lowerCmd.contains("\\windows\\syswow64\\") {
            return true
        }
        return false
    }

    public static func processes(inPrefix prefixPath: String) -> [WinePrefixProcess] {
        processSnapshot(inPrefix: prefixPath, requireCompleteList: false) ?? []
    }

    static func processSnapshot(inPrefix prefixPath: String, requireCompleteList: Bool = true) -> [WinePrefixProcess]? {
        let target = normalizePrefixPath(prefixPath)
        guard !target.isEmpty else { return [] }
        let selfPID = getpid()

        var capacity = 2048
        var pids = [Int32](repeating: 0, count: capacity)
        var bytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, Int32(capacity * MemoryLayout<Int32>.stride))
        if bytes <= 0 { return nil }
        if Int(bytes) >= capacity * MemoryLayout<Int32>.stride {
            capacity = 8192
            pids = [Int32](repeating: 0, count: capacity)
            bytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, Int32(capacity * MemoryLayout<Int32>.stride))
            if bytes <= 0 { return nil }
            if requireCompleteList && Int(bytes) >= capacity * MemoryLayout<Int32>.stride { return nil }
        }
        let count = Int(bytes) / MemoryLayout<Int32>.stride

        var result: [WinePrefixProcess] = []
        for i in 0..<count {
            let pid = pids[i]
            guard pid > 0, pid != selfPID else { continue }
            guard let info = inspectProcess(pid: pid) else { continue }
            if normalizePrefixPath(info.winePrefix) == target {
                result.append(info)
            }
        }
        return result
    }

    public static func isIdle(inPrefix path: String) -> Bool {
        !path.isEmpty && processSnapshot(inPrefix: path)?.isEmpty == true
    }

    public static func hasInteractiveProcess(inPrefix prefixPath: String) -> Bool {
        processes(inPrefix: prefixPath).contains { !isBackgroundService($0) }
    }

    private static let genericWrapperNames: Set<String> = [
        "cmd", "cmd.exe",
        "start", "start.exe",
        "wine", "wine.exe", "wine64", "wine64.exe",
        "powershell", "powershell.exe",
        "msiexec", "msiexec.exe",
        "wscript", "wscript.exe",
        "cscript", "cscript.exe",
    ]

    public static func parentPID(of pid: Int32) -> Int32? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let res = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard res == size else { return nil }
        return Int32(info.pbi_ppid)
    }

    /// Returns PIDs of all processes in `prefixPath` that are `rootPID` or descend from it.
    public static func processTreePIDs(rootedAt rootPID: Int32, inPrefix prefixPath: String) -> Set<Int32> {
        guard rootPID > 0 else { return [] }
        return processTreePIDs(rootedAt: rootPID, among: processes(inPrefix: prefixPath))
    }

    private static func processTreePIDs(rootedAt rootPID: Int32, among procs: [WinePrefixProcess]) -> Set<Int32> {
        var matching: Set<Int32> = []
        var parentCache: [Int32: Int32] = [:]

        func resolveParent(_ pid: Int32) -> Int32? {
            if let cached = parentCache[pid] { return cached > 0 ? cached : nil }
            let ppid = parentPID(of: pid) ?? 0
            parentCache[pid] = ppid
            return ppid > 0 ? ppid : nil
        }

        for proc in procs {
            if proc.pid == rootPID {
                matching.insert(proc.pid)
                continue
            }
            var current = proc.pid
            var depth = 0
            while depth < 24, let ppid = resolveParent(current), ppid > 1 {
                if ppid == rootPID {
                    matching.insert(proc.pid)
                    break
                }
                if ppid == current { break }
                current = ppid
                depth += 1
            }
        }
        return matching
    }

    /// Use the complete Windows path for single-instance handoffs. A shared prefix can
    /// contain several unrelated launcher.exe processes, with identical file names.
    static func matchesExecutable(_ proc: WinePrefixProcess, executable: URL, inPrefix path: String) -> Bool {
        let prefix = normalizePrefixPath(path)
        guard proc.pid > 1, normalizePrefixPath(proc.winePrefix) == prefix,
              !isBackgroundService(proc), !genericWrapperNames.contains(proc.programName),
              proc.programName.hasSuffix(".exe") else { return false }
        let target = SteamGameTarget(prefix: prefix, executable: executable.path, installedFolder: nil)
        guard let expected = target.key(executable.standardizedFileURL.path) else { return false }
        return target.key(proc.programPath) == expected
    }

    /// Keep one snapshot for the entire traversal. Wine services can be descendants of
    /// the first start.exe in a prefix but belong to every application using it.
    public static func appProcesses(
        executable: URL, rootPID: Int32?, inPrefix path: String, tracking previous: Set<Int32> = []
    ) -> [WinePrefixProcess] {
        let procs = processes(inPrefix: path)
        var roots = Set(procs.filter { matchesExecutable($0, executable: executable, inPrefix: path) }.map(\.pid))
        if let rootPID, rootPID > 1 { roots.insert(rootPID) }
        roots.formUnion(previous.intersection(procs.map(\.pid)))
        var owned = Set<Int32>()
        for root in roots where !owned.contains(root) {
            owned.formUnion(processTreePIDs(rootedAt: root, among: procs))
        }
        return procs.filter { owned.contains($0.pid) && (!isBackgroundService($0) || $0.programName == "start.exe") }
    }

    public static func hasOtherInteractiveProcess(inPrefix path: String, excludingPIDs: Set<Int32>) -> Bool {
        guard let procs = processSnapshot(inPrefix: path) else { return true }
        return procs.contains { !isBackgroundService($0) && !excludingPIDs.contains($0.pid) }
    }

    /// Sends `SIGTERM` to a targeted set of PIDs scoped to `prefixPath`, waits up to `grace` seconds,
    /// and escalates to `SIGKILL` for survivors still belonging to `prefixPath`.
    @discardableResult
    public static func terminateProcesses(
        pids: Set<Int32>,
        inPrefix prefixPath: String,
        grace: TimeInterval = 1.5
    ) -> Int {
        guard !pids.isEmpty else { return 0 }
        let initial = processes(inPrefix: prefixPath).filter { pids.contains($0.pid) }
        guard !initial.isEmpty else { return 0 }

        for proc in initial {
            _ = kill(proc.pid, SIGTERM)
        }

        let deadline = Date().addingTimeInterval(max(0.1, grace))
        while Date() < deadline {
            let remaining = processes(inPrefix: prefixPath).filter { pids.contains($0.pid) }
            if remaining.isEmpty {
                return initial.count
            }
            Thread.sleep(forTimeInterval: 0.05)
        }

        let survivors = processes(inPrefix: prefixPath).filter { pids.contains($0.pid) }
        for proc in survivors {
            _ = kill(proc.pid, SIGKILL)
        }
        if !survivors.isEmpty {
            let killDeadline = Date().addingTimeInterval(0.5)
            while Date() < killDeadline &&
                    processes(inPrefix: prefixPath).contains(where: { pids.contains($0.pid) }) {
                Thread.sleep(forTimeInterval: 0.04)
            }
        }
        return initial.count
    }

    /// Sends `SIGTERM` to every remaining process in `prefixPath`, waits up to `grace` seconds,
    /// and escalates to `SIGKILL` for any stragglers (e.g., processes orphaned after a `wineserver` crash).
    @discardableResult
    public static func terminateRemainingProcesses(inPrefix prefixPath: String, grace: TimeInterval = 1.0) -> Int {
        let initial = processes(inPrefix: prefixPath)
        guard !initial.isEmpty else { return 0 }

        for proc in initial {
            _ = kill(proc.pid, SIGTERM)
        }

        let deadline = Date().addingTimeInterval(max(0.1, grace))
        while Date() < deadline {
            if processes(inPrefix: prefixPath).isEmpty {
                return initial.count
            }
            Thread.sleep(forTimeInterval: 0.05)
        }

        let survivors = processes(inPrefix: prefixPath)
        for proc in survivors {
            _ = kill(proc.pid, SIGKILL)
        }
        if !survivors.isEmpty {
            let killDeadline = Date().addingTimeInterval(0.5)
            while Date() < killDeadline && !processes(inPrefix: prefixPath).isEmpty {
                Thread.sleep(forTimeInterval: 0.04)
            }
        }
        return initial.count
    }

    /// Parses Darwin's `KERN_PROCARGS2` buffer layout:
    /// `[Int32 argc][exec_path\0][NUL padding][argv[0]\0 ... argv[argc-1]\0][envp[0]\0 ...]`
    static func parseProcArgs2(_ buffer: [UInt8], pid: Int32) -> WinePrefixProcess? {
        guard buffer.count > MemoryLayout<Int32>.size else { return nil }
        let argc: Int32 = buffer.withUnsafeBytes { raw in
            raw.load(as: Int32.self)
        }
        guard argc >= 0, argc < 65_536 else { return nil }

        var offset = MemoryLayout<Int32>.size
        guard let execEnd = buffer[offset...].firstIndex(of: 0) else { return nil }
        let execPath = String(decoding: buffer[offset..<execEnd], as: UTF8.self)
        offset = execEnd

        // Skip NUL padding between exec_path and argv[0].
        while offset < buffer.count && buffer[offset] == 0 {
            offset += 1
        }

        var argv0 = ""
        for argIndex in 0..<Int(argc) {
            guard offset < buffer.count else { break }
            let end = buffer[offset...].firstIndex(of: 0) ?? buffer.count
            if argIndex == 0 {
                argv0 = String(decoding: buffer[offset..<end], as: UTF8.self)
            }
            offset = end + 1
        }

        // Now parse envp entries (strictly outside argv so argv strings can never spoof WINEPREFIX=).
        var winePrefix: String?
        while offset < buffer.count {
            if buffer[offset] == 0 {
                offset += 1
                continue
            }
            let end = buffer[offset...].firstIndex(of: 0) ?? buffer.count
            let entry = String(decoding: buffer[offset..<end], as: UTF8.self)
            offset = end + 1
            if entry.hasPrefix("WINEPREFIX=") {
                winePrefix = String(entry.dropFirst("WINEPREFIX=".count))
                break
            }
        }

        guard let winePrefix, !winePrefix.isEmpty else { return nil }
        return WinePrefixProcess(
            pid: pid,
            executablePath: execPath,
            commandLine: argv0,
            winePrefix: winePrefix
        )
    }

    static func inspectProcess(pid: Int32) -> WinePrefixProcess? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: size_t = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
            return nil
        }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else {
            return nil
        }
        if size < buffer.count {
            buffer.removeSubrange(size..<buffer.count)
        }
        return parseProcArgs2(buffer, pid: pid)
    }
}
