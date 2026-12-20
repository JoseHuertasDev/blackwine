// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import Darwin

public extension WindowsApp {
    /// A Steam game shortcut can also point to steam.exe.
    var isSteamClient: Bool {
        let file = executableRelativePath.split { $0 == "/" || $0 == "\\" }.last
        guard file?.lowercased() == "steam.exe", detectedStore == nil else { return false }
        return !arguments.contains {
            let value = $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            return value.hasPrefix("-applaunch") || value.hasPrefix("steam:")
                || ["-silent", "-shutdown", "-install", "-uninstall"].contains(value)
        }
    }
}

public enum SteamOpening: Equatable, Sendable {
    case preparing, waiting, delayed, unconfirmed

    public static func phase(after elapsed: Duration) -> Self {
        if elapsed >= .seconds(60) { return .unconfirmed }
        return elapsed >= .seconds(15) ? .delayed : .waiting
    }
}

/// A transient WebHelper popup should not immediately complete startup.
public struct SteamWindowCheck: Sendable {
    private var previous: CGWindowID?

    public init() {}

    public mutating func observe(_ id: CGWindowID?, elapsed: Duration) -> SteamOpening? {
        defer { previous = id }
        if let id, previous == id { return nil }
        return SteamOpening.phase(after: elapsed)
    }
}

/// Match a visible Wine window by executable and prefix. No titles or pixels needed.
public enum SteamWindow {
    static func match(_ window: [String: Any], prefix: String, executable: String = "steamwebhelper.exe",
                      inspect: (Int32) -> WinePrefixProcess?) -> CGWindowID? {
        guard let pid = window[kCGWindowOwnerPID as String] as? Int32, pid > 0,
              let id = window[kCGWindowNumber as String] as? CGWindowID, id != 0,
              window[kCGWindowLayer as String] as? Int == 0,
              (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
              let bounds = window[kCGWindowBounds as String] as? [String: Any],
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
              frame.width >= 250, frame.height >= 150,
              let process = inspect(pid), process.programName == executable.lowercased(),
              PrefixProcessInspector.normalizePrefixPath(process.winePrefix) ==
                PrefixProcessInspector.normalizePrefixPath(prefix) else { return nil }
        return id
    }

    private static func inspectWine(_ pid: Int32) -> WinePrefixProcess? {
        var name = [CChar](repeating: 0, count: 256)
        let length = proc_name(pid, &name, UInt32(name.count))
        guard length > 0 else { return nil }
        let image = String(decoding: name.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self).lowercased()
        guard image.hasPrefix("wine") || image.hasPrefix("steamwebhelper") else { return nil }
        return PrefixProcessInspector.inspectProcess(pid: pid)
    }

    public static func visibleID(inPrefix prefix: String, executable: String = "steamwebhelper.exe") -> CGWindowID? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for window in windows {
            if let id = match(window, prefix: prefix, executable: executable, inspect: inspectWine) {
                return id
            }
        }
        return nil
    }
}

#if STEAM_LAB
public enum SteamLabMode: String, Sendable {
    case compatible, direct, angle

    public static let key = "BLACKWINE_STEAM_LAB_MODE"
    public static let bundleID = "io.blackwine.steam-lab"

    public func apply(to command: inout LaunchCommand, app: WindowsApp, extraFiles: [URL]) {
        #if !BLACKWINE_QA
        command.environment[Self.key] = app.isSteamClient && extraFiles.isEmpty
            ? rawValue : Self.compatible.rawValue
        #endif
    }
}
#endif
