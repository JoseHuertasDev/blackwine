// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// Factual inspectors for BlackWine's local ecosystem: prefixes (`dosdevices`, shortcuts,
/// registered URL schemes, key DLLs), live Wine processes (with RSS & start time), and caches.
public enum EcosystemInspector {
    public struct DriveMapping: Codable, Equatable, Sendable {
        public var letter: String
        public var targetPath: String
        public var exists: Bool
        public var isDeviceOwned: Bool
        public var freeGB: Double?
    }

    public struct ShortcutInfo: Codable, Equatable, Sendable {
        public var linkPath: String
        public var displayName: String
        public var targetWindowsPath: String
        public var resolvedMacPath: String?
        public var arguments: String?
        public var workingDirectory: String?
    }

    public struct InstalledDLLInfo: Codable, Equatable, Sendable {
        public var name: String
        public var location: String
        public var exists: Bool
        public var sizeBytes: Int64?
        public var modifiedAt: Date?
    }

    public struct PrefixDetails: Codable, Equatable, Sendable {
        public var id: UUID
        public var name: String
        public var path: String
        public var sharedWindows: Bool
        public var initialized: Bool
        public var hasWineMono: Bool
        public var needsRuntimeUpdate: Bool
        public var createdAt: Date
        public var drives: [DriveMapping]
        public var registeredSchemes: [String]
        public var keyDLLs: [InstalledDLLInfo]
        public var shortcuts: [ShortcutInfo]
        public var runningProcessCount: Int
    }

    public struct LiveProcessInfo: Codable, Equatable, Sendable {
        public var pid: Int32
        public var programName: String
        public var executablePath: String
        public var commandLine: String
        public var winePrefix: String
        public var isBackgroundService: Bool
        public var residentBytes: UInt64
        public var startedAt: Date?
    }

    public struct CacheStatus: Codable, Equatable, Sendable {
        public var fexCacheDirectory: String
        public var fexPendingCodeMaps: Int
        public var fexReadyCodeMaps: Int
        public var fexCompiledCaches: Int
        public var fexTotalBytes: Int64
        public var cachesDirectory: String
        public var mullionCacheFiles: Int
        public var mullionCacheBytes: Int64
    }

    private static let inspectedDLLNames: [String] = [
        "libarm64ecfex.dll",
        "libwow64fex.dll",
        "d3d12core.dll",
        "d3d12.dll",
        "d3d11.dll",
        "d3d10core.dll",
        "dxgi.dll",
        "amd_fidelityfx_dx12.dll",
        "amd_fidelityfx_upscaler_dx12.dll",
        "nvapi64.dll",
        "vcruntime140.dll",
        "vcruntime140_1.dll",
        "msvcp140.dll",
        "ucrtbase.dll",
        "xinput1_3.dll",
        "xinput1_4.dll",
        "d3dcompiler_47.dll",
        "vulkan-1.dll",
        "opengl32.dll",
    ]

    public static func inspectPrefix(
        _ prefix: WinePrefix,
        runtime: WineRuntime? = nil,
        includeShortcuts: Bool = true,
        fileManager: FileManager = .default
    ) -> PrefixDetails {
        let initialized = prefix.isInitialized(fileManager: fileManager)
        let hasMono = prefix.hasWineMonoSupport(fileManager: fileManager)
        let needsUpdate = runtime.map { prefix.needsRuntimeUpdate(for: $0, fileManager: fileManager) } ?? false

        let drives = inspectDrives(in: prefix, fileManager: fileManager)
        let schemes = inspectRegisteredSchemes(in: prefix)
        let dlls = inspectKeyDLLs(in: prefix, fileManager: fileManager)
        let shortcuts = includeShortcuts ? inspectShortcuts(in: prefix, fileManager: fileManager) : []
        let processCount = PrefixProcessInspector.processes(inPrefix: prefix.path.path).count

        return PrefixDetails(
            id: prefix.id,
            name: prefix.name,
            path: prefix.path.path,
            sharedWindows: prefix.sharedWindows == true,
            initialized: initialized,
            hasWineMono: hasMono,
            needsRuntimeUpdate: needsUpdate,
            createdAt: prefix.createdAt,
            drives: drives,
            registeredSchemes: schemes,
            keyDLLs: dlls,
            shortcuts: shortcuts,
            runningProcessCount: processCount
        )
    }

    public static func inspectDrives(in prefix: WinePrefix, fileManager: FileManager = .default) -> [DriveMapping] {
        let dosdevices = prefix.path.appendingPathComponent("dosdevices", isDirectory: true)
        guard let entries = try? fileManager.contentsOfDirectory(atPath: dosdevices.path) else {
            return []
        }
        var deviceOwned = Set<Character>()
        for entry in entries where entry.count == 3 && entry.hasSuffix("::") {
            if let ch = entry.lowercased().first { deviceOwned.insert(ch) }
        }
        var result: [DriveMapping] = []
        for entry in entries.sorted() where entry.count == 2 && entry.hasSuffix(":") {
            guard let ch = entry.lowercased().first, ch >= "a", ch <= "z" else { continue }
            let linkURL = dosdevices.appendingPathComponent(entry)
            guard let rawDest = try? fileManager.destinationOfSymbolicLink(atPath: linkURL.path) else { continue }
            let resolved = rawDest.hasPrefix("/")
                ? URL(fileURLWithPath: rawDest).standardizedFileURL
                : dosdevices.appendingPathComponent(rawDest).standardizedFileURL
            let exists = fileManager.fileExists(atPath: resolved.path)
            var freeGB: Double?
            if exists,
               let vals = try? resolved.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
                if let important = vals.volumeAvailableCapacityForImportantUsage {
                    freeGB = Double(important) / 1_000_000_000.0
                } else if let avail = vals.volumeAvailableCapacity {
                    freeGB = Double(avail) / 1_000_000_000.0
                }
            }
            result.append(DriveMapping(
                letter: "\(String(ch).uppercased()):",
                targetPath: resolved.path,
                exists: exists,
                isDeviceOwned: deviceOwned.contains(ch),
                freeGB: freeGB.map { ($0 * 10).rounded() / 10 }
            ))
        }
        return result
    }

    public static func inspectRegisteredSchemes(in prefix: WinePrefix) -> [String] {
        let pattern = #"^\[software\\\\classes\\\\([a-z0-9+.\-]+)\\\\shell\\\\open\\\\command\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .anchorsMatchLines]) else {
            return []
        }
        var schemes = Set<String>()
        for regName in ["system.reg", "user.reg"] {
            let url = prefix.path.appendingPathComponent(regName)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let ns = text as NSString
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let name = ns.substring(with: match.range(at: 1)).lowercased()
                if !name.isEmpty, !["http", "https", "mailto", "ftp", "file"].contains(name) {
                    schemes.insert(name)
                }
            }
        }
        return schemes.sorted()
    }

    public static func inspectKeyDLLs(in prefix: WinePrefix, fileManager: FileManager = .default) -> [InstalledDLLInfo] {
        let system32 = prefix.system32
        var items: [InstalledDLLInfo] = []
        for name in inspectedDLLNames {
            let url = system32.appendingPathComponent(name)
            if let attrs = try? fileManager.attributesOfItem(atPath: url.path) {
                items.append(InstalledDLLInfo(
                    name: name,
                    location: "system32",
                    exists: true,
                    sizeBytes: (attrs[.size] as? NSNumber)?.int64Value,
                    modifiedAt: attrs[.modificationDate] as? Date
                ))
            } else {
                items.append(InstalledDLLInfo(
                    name: name,
                    location: "system32",
                    exists: false,
                    sizeBytes: nil,
                    modifiedAt: nil
                ))
            }
        }
        return items
    }

    public static func inspectShortcuts(in prefix: WinePrefix, fileManager: FileManager = .default) -> [ShortcutInfo] {
        let links = AppInstaller.startMenuShortcuts(in: prefix, fileManager: fileManager)
        var results: [ShortcutInfo] = []
        for linkURL in links.sorted(by: { $0.path < $1.path }) {
            guard let parsed = WindowsShortcutParser.parse(linkURL) else { continue }
            let resolved = WindowsShortcutParser.resolveURL(
                parsed.targetWindowsPath,
                prefix: prefix,
                fileManager: fileManager
            )
            results.append(ShortcutInfo(
                linkPath: linkURL.path,
                displayName: parsed.displayName,
                targetWindowsPath: parsed.targetWindowsPath,
                resolvedMacPath: resolved?.path,
                arguments: parsed.arguments,
                workingDirectory: parsed.workingDirectory
            ))
        }
        return results
    }

    public static func liveProcesses(inPrefixes prefixes: [WinePrefix]) -> [LiveProcessInfo] {
        var all: [LiveProcessInfo] = []
        var seenPIDs = Set<Int32>()
        for prefix in prefixes {
            for proc in PrefixProcessInspector.processes(inPrefix: prefix.path.path) {
                guard seenPIDs.insert(proc.pid).inserted else { continue }
                all.append(enrichProcess(proc))
            }
        }
        return all.sorted { $0.pid < $1.pid }
    }

    public static func liveProcesses(inPrefixPath prefixPath: String) -> [LiveProcessInfo] {
        PrefixProcessInspector.processes(inPrefix: prefixPath)
            .map(enrichProcess)
            .sorted { $0.pid < $1.pid }
    }

    private static func enrichProcess(_ proc: WinePrefixProcess) -> LiveProcessInfo {
        var taskInfo = proc_taskinfo()
        let taskSize = Int32(MemoryLayout<proc_taskinfo>.size)
        let rss: UInt64
        if proc_pidinfo(proc.pid, PROC_PIDTASKINFO, 0, &taskInfo, taskSize) == taskSize {
            rss = taskInfo.pti_resident_size
        } else {
            rss = 0
        }

        var bsdInfo = proc_bsdinfo()
        let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
        let startedAt: Date?
        if proc_pidinfo(proc.pid, PROC_PIDTBSDINFO, 0, &bsdInfo, bsdSize) == bsdSize, bsdInfo.pbi_start_tvsec > 0 {
            let secs = Double(bsdInfo.pbi_start_tvsec) + Double(bsdInfo.pbi_start_tvusec) / 1_000_000.0
            startedAt = Date(timeIntervalSince1970: secs)
        } else {
            startedAt = nil
        }

        return LiveProcessInfo(
            pid: proc.pid,
            programName: proc.programName,
            executablePath: proc.executablePath,
            commandLine: proc.commandLine,
            winePrefix: proc.winePrefix,
            isBackgroundService: PrefixProcessInspector.isBackgroundService(proc),
            residentBytes: rss,
            startedAt: startedAt
        )
    }

    public static func cacheStatus(
        cachesDirectory: URL = AppSettings.cachesDirectory,
        fexCacheDirectory: URL = FEXAOTService.defaultCacheDirectory,
        fileManager: FileManager = .default
    ) -> CacheStatus {
        let fexStats = FEXAOTService(cacheDirectory: fexCacheDirectory).cacheStats()

        // Inspect Mullion/DXMT caches under standard macOS Caches or `~/Library/Caches/blackwine`.
        let homeCaches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first ?? cachesDirectory
        let mullionCandidates = [
            homeCaches.appendingPathComponent("dxmt", isDirectory: true),
            homeCaches.appendingPathComponent("mullion", isDirectory: true),
            cachesDirectory.appendingPathComponent("mullion", isDirectory: true),
            cachesDirectory.appendingPathComponent("dxmt", isDirectory: true),
        ]
        var mullionFiles = 0
        var mullionBytes: Int64 = 0
        for dir in mullionCandidates where fileManager.fileExists(atPath: dir.path) {
            if let enumerator = fileManager.enumerator(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) {
                for case let url as URL in enumerator {
                    guard let rv = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                          rv.isRegularFile == true else { continue }
                    mullionFiles += 1
                    mullionBytes += Int64(rv.fileSize ?? 0)
                }
            }
        }

        return CacheStatus(
            fexCacheDirectory: fexCacheDirectory.path,
            fexPendingCodeMaps: fexStats.pendingCodeMaps,
            fexReadyCodeMaps: fexStats.readyCodeMaps,
            fexCompiledCaches: fexStats.compiledCaches,
            fexTotalBytes: fexStats.totalBytes,
            cachesDirectory: cachesDirectory.path,
            mullionCacheFiles: mullionFiles,
            mullionCacheBytes: mullionBytes
        )
    }
}
