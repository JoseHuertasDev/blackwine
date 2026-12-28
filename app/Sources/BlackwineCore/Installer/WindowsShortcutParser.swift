// SPDX-License-Identifier: GPL-3.0-or-later
// Pure-Swift Windows Shell Link (.lnk / MS-SHLLINK) parser for Start Menu discovery.

import Darwin
import Foundation

public struct WindowsShortcut: Equatable, Sendable {
    public var shortcutURL: URL
    public var displayName: String
    /// Windows path (e.g. `C:\Program Files\7-Zip\7zFM.exe`) or relative path.
    public var targetWindowsPath: String
    public var arguments: String?
    /// Windows working directory stored in the link (`StringData.WORKING_DIR`), e.g. `C:\Program Files\GravityMark\bin\`.
    public var workingDirectory: String? = nil
}

/// Parses binary Windows `.lnk` files (MS-SHLLINK) to discover the exact GUI executable
/// registered by installers in the Start Menu (e.g. `7zFM.exe` over `7z.exe`, `notepad++.exe`).
public enum WindowsShortcutParser {
    private static let linkCLSID: [UInt8] = [
        0x01, 0x14, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00,
        0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46
    ]

    public static func parse(_ url: URL) -> WindowsShortcut? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return parse(data: data, shortcutURL: url)
    }

    public static func parse(data: Data, shortcutURL: URL) -> WindowsShortcut? {
        let b = [UInt8](data)
        guard b.count >= 76 else { return nil }
        guard readUInt32(b, 0) == 0x4C else { return nil } // HeaderSize == 76
        guard Array(b[4..<20]) == linkCLSID else { return nil }

        let flags = readUInt32(b, 20)
        let hasLinkTargetIDList = (flags & 0x01) != 0
        let hasLinkInfo = (flags & 0x02) != 0
        let hasName = (flags & 0x04) != 0
        let hasRelativePath = (flags & 0x08) != 0
        let hasWorkingDir = (flags & 0x10) != 0
        let hasArguments = (flags & 0x20) != 0
        let isUnicode = (flags & 0x80) != 0

        var cursor = 76
        if hasLinkTargetIDList {
            guard cursor + 2 <= b.count else { return nil }
            let idListSize = Int(readUInt16(b, cursor))
            cursor += 2 + idListSize
        }

        var localBasePath: String?
        if hasLinkInfo {
            guard cursor + 4 <= b.count else { return nil }
            let infoSize = Int(readUInt32(b, cursor))
            guard infoSize >= 28, cursor + infoSize <= b.count else { return nil }
            let infoHeaderSize = Int(readUInt32(b, cursor + 4))
            let infoFlags = readUInt32(b, cursor + 8)
            if (infoFlags & 0x01) != 0 { // VolumeIDAndLocalBasePath
                if infoHeaderSize >= 0x24, cursor + 36 <= b.count {
                    let unicodeOff = Int(readUInt32(b, cursor + 28))
                    if unicodeOff > 0, cursor + unicodeOff < cursor + infoSize {
                        localBasePath = readUTF16Z(b, start: cursor + unicodeOff, end: cursor + infoSize)
                    }
                }
                if localBasePath == nil {
                    let ansiOff = Int(readUInt32(b, cursor + 16))
                    if ansiOff > 0, cursor + ansiOff < cursor + infoSize {
                        localBasePath = readCString(b, start: cursor + ansiOff, end: cursor + infoSize)
                    }
                }
            }
            cursor += infoSize
        }

        func readStringData() -> String? {
            guard cursor + 2 <= b.count else { return nil }
            let count = Int(readUInt16(b, cursor))
            cursor += 2
            let byteCount = isUnicode ? count * 2 : count
            guard cursor + byteCount <= b.count else { return nil }
            let slice = Data(b[cursor..<(cursor + byteCount)])
            cursor += byteCount
            let decoded: String?
            if isUnicode {
                decoded = String(data: slice, encoding: .utf16LittleEndian)
            } else {
                decoded = String(data: slice, encoding: .windowsCP1252) ?? String(data: slice, encoding: .ascii)
            }
            // MS-SHLLINK says CountCharacters excludes the terminator, but Wine's IShellLink
            // (used by msiexec CreateShortcuts) writes `lstrlenW(str) + 1`, so the NUL ends up
            // inside the counted data. Truncate at the first NUL so it never leaks into argv.
            return decoded.map(Self.truncatingAtNUL)
        }

        let nameStr = hasName ? readStringData() : nil
        let relPath = hasRelativePath ? readStringData() : nil
        let workingDir = hasWorkingDir ? readStringData() : nil
        let args = hasArguments ? readStringData() : nil

        let target: String?
        if let local = localBasePath, !local.isEmpty {
            target = local
        } else if let rel = relPath, !rel.isEmpty {
            if let wd = workingDir, !wd.isEmpty, !rel.contains(":") {
                target = wd.hasSuffix("\\") ? wd + rel : wd + "\\" + rel
            } else {
                target = rel
            }
        } else {
            target = nil
        }

        guard let target, !target.isEmpty else { return nil }
        let stem = shortcutURL.deletingPathExtension().lastPathComponent
        let display = (nameStr?.isEmpty == false ? nameStr! : stem)
        return WindowsShortcut(
            shortcutURL: shortcutURL,
            displayName: display,
            targetWindowsPath: target,
            arguments: args,
            workingDirectory: (workingDir?.isEmpty == false) ? workingDir : nil
        )
    }

    /// Returns the prefix of `string` before its first NUL character (or `string` unchanged).
    public static func truncatingAtNUL(_ string: String) -> String {
        guard let nul = string.firstIndex(of: "\0") else { return string }
        return String(string[..<nul])
    }

    /// Maps a Windows path like `C:\Program Files\7-Zip\7zFM.exe` into `drive_c/...`,
    /// following Wine `user.WINEREPARSE` symlink/junction placeholders (e.g. `EA Desktop?`).
    public static func resolveInPrefix(_ windowsPath: String, prefix: WinePrefix) -> String? {
        let normalized = windowsPath.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        let lower = normalized.lowercased()
        guard lower.hasPrefix("c:/") else { return nil }
        let rel = String(normalized.dropFirst(3))
        return resolveReparseComponents(rel, in: prefix.driveC, remainingHops: 16) ?? rel
    }

    /// Maps any Windows drive path (e.g. `C:\...`, `D:\Games\App.exe`, `Z:\Volumes\Games\...`)
    /// to its macOS filesystem URL using `prefix/dosdevices/<drive>:`.
    public static func resolveURL(
        _ windowsPath: String,
        prefix: WinePrefix,
        fileManager: FileManager = .default
    ) -> URL? {
        let normalized = windowsPath.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        guard normalized.count >= 3 else { return nil }
        let chars = Array(normalized)
        guard chars[1] == ":", chars[2] == "/" else { return nil }
        let driveChar = Character(String(chars[0]).lowercased())
        guard driveChar >= "a", driveChar <= "z" else { return nil }

        let rel = String(normalized.dropFirst(3))
        if rel.split(separator: "/").contains("..") { return nil }

        if driveChar == "c" {
            let resolvedRel = resolveReparseComponents(rel, in: prefix.driveC, remainingHops: 16) ?? rel
            return prefix.driveC.appendingPathComponent(resolvedRel).standardizedFileURL
        }

        let dosdevices = prefix.path.appendingPathComponent("dosdevices", isDirectory: true)
        let linkURL = dosdevices.appendingPathComponent("\(driveChar):")
        let driveRoot: URL
        if let rawDest = try? fileManager.destinationOfSymbolicLink(atPath: linkURL.path) {
            driveRoot = rawDest.hasPrefix("/")
                ? URL(fileURLWithPath: rawDest, isDirectory: true).standardizedFileURL
                : dosdevices.appendingPathComponent(rawDest, isDirectory: true).standardizedFileURL
        } else if driveChar == "z" {
            driveRoot = URL(fileURLWithPath: "/", isDirectory: true)
        } else {
            return nil
        }

        let resolvedRel = resolveReparseComponents(rel, in: driveRoot, remainingHops: 16) ?? rel
        return resolvedRel.isEmpty
            ? driveRoot.standardizedFileURL
            : driveRoot.appendingPathComponent(resolvedRel).standardizedFileURL
    }

    private static func resolveReparseComponents(_ relativePath: String, in driveC: URL, remainingHops: Int) -> String? {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty else { return "" }

        let fm = FileManager.default
        var currentRel: [String] = []
        var currentURL = driveC

        for (index, part) in parts.enumerated() {
            let directURL = currentURL.appendingPathComponent(part)
            let directRel = currentRel + [part]
            let reparseName = part + "?"
            let reparseURL = currentURL.appendingPathComponent(reparseName)

            // Prefer explicit `<name>?` reparse entry when `<name>` itself doesn't exist.
            let candidateURL: URL?
            if fm.fileExists(atPath: directURL.path) {
                if readWineReparseTarget(at: directURL) != nil {
                    candidateURL = directURL
                } else {
                    currentRel = directRel
                    currentURL = directURL
                    continue
                }
            } else if fm.fileExists(atPath: reparseURL.path) {
                candidateURL = reparseURL
            } else if let matched = try? fm.contentsOfDirectory(atPath: currentURL.path).first(where: {
                $0.caseInsensitiveCompare(part) == .orderedSame || $0.caseInsensitiveCompare(reparseName) == .orderedSame
            }) {
                let matchedURL = currentURL.appendingPathComponent(matched)
                if matched.hasSuffix("?") || readWineReparseTarget(at: matchedURL) != nil {
                    candidateURL = matchedURL
                } else {
                    currentRel = currentRel + [matched]
                    currentURL = matchedURL
                    continue
                }
            } else {
                // Path doesn't exist on disk; return best-effort relative path with resolved prefix segments.
                return (currentRel + Array(parts[index...])).joined(separator: "/")
            }

            if let targetURL = candidateURL,
               let reparse = readWineReparseTarget(at: targetURL),
               remainingHops > 0 {
                let tail = Array(parts[(index + 1)...]).joined(separator: "/")
                let targetNormalized = reparse.target.replacingOccurrences(of: "\\", with: "/")
                let redirectedRel: String
                if reparse.isRelative {
                    let parentRel = currentRel.joined(separator: "/")
                    let combined = [parentRel, targetNormalized, tail].filter { !$0.isEmpty }.joined(separator: "/")
                    redirectedRel = normalizeRelativeComponents(combined)
                } else {
                    var absTarget = targetNormalized
                    for prefixMarker in ["\\??\\", "//?/", "\\\\?\\"] {
                        let normMarker = prefixMarker.replacingOccurrences(of: "\\", with: "/")
                        if absTarget.lowercased().hasPrefix(normMarker) {
                            absTarget = String(absTarget.dropFirst(normMarker.count))
                        }
                    }
                    guard absTarget.lowercased().hasPrefix("c:/") else { return nil }
                    let base = String(absTarget.dropFirst(3))
                    redirectedRel = normalizeRelativeComponents([base, tail].filter { !$0.isEmpty }.joined(separator: "/"))
                }
                return resolveReparseComponents(redirectedRel, in: driveC, remainingHops: remainingHops - 1) ?? redirectedRel
            }

            currentRel = directRel
            currentURL = directURL
        }
        return currentRel.joined(separator: "/")
    }

    private static func normalizeRelativeComponents(_ path: String) -> String {
        var stack: [String] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".": continue
            case "..": if !stack.isEmpty { stack.removeLast() }
            default: stack.append(String(component))
            }
        }
        return stack.joined(separator: "/")
    }

    /// Parses Wine's `user.WINEREPARSE` NTFS reparse buffer (`IO_REPARSE_TAG_SYMLINK` / `MOUNT_POINT`).
    private static func readWineReparseTarget(at url: URL) -> (target: String, isRelative: Bool)? {
        let size = getxattr(url.path, "user.WINEREPARSE", nil, 0, 0, XATTR_NOFOLLOW)
        guard size >= 16, size <= 32_768 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        let readCount = getxattr(url.path, "user.WINEREPARSE", &buf, size, 0, XATTR_NOFOLLOW)
        guard readCount >= 16 else { return nil }

        let tag = readUInt32(buf, 0)
        let subOffset: Int
        let subLen: Int
        let bufferStart: Int
        let isRelative: Bool

        switch tag {
        case 0xA000000C: // IO_REPARSE_TAG_SYMLINK
            guard readCount >= 20 else { return nil }
            subOffset = Int(readUInt16(buf, 8))
            subLen = Int(readUInt16(buf, 10))
            let flags = readUInt32(buf, 16)
            isRelative = (flags & 0x1) != 0
            bufferStart = 20
        case 0xA0000003: // IO_REPARSE_TAG_MOUNT_POINT
            subOffset = Int(readUInt16(buf, 8))
            subLen = Int(readUInt16(buf, 10))
            isRelative = false
            bufferStart = 16
        default:
            return nil
        }

        let start = bufferStart + subOffset
        let end = start + subLen
        guard subLen > 0, end <= readCount,
              let decoded = String(data: Data(buf[start..<end]), encoding: .utf16LittleEndian),
              !decoded.isEmpty else {
            return nil
        }
        return (decoded, isRelative)
    }

    private static func readCString(_ b: [UInt8], start: Int, end: Int) -> String? {
        guard start < end else { return nil }
        var i = start
        while i < end && b[i] != 0 { i += 1 }
        return String(data: Data(b[start..<i]), encoding: .windowsCP1252)
    }

    private static func readUTF16Z(_ b: [UInt8], start: Int, end: Int) -> String? {
        guard start + 1 < end else { return nil }
        var i = start
        while i + 1 < end && !(b[i] == 0 && b[i + 1] == 0) { i += 2 }
        return String(data: Data(b[start..<i]), encoding: .utf16LittleEndian)
    }

    private static func readUInt16(_ b: [UInt8], _ o: Int) -> UInt16 {
        UInt16(b[o]) | UInt16(b[o + 1]) << 8
    }

    private static func readUInt32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24
    }
}
