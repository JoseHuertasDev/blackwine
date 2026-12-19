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
