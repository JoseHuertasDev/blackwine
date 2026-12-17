// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum WindowsEntryKind: String, Equatable, Sendable {
    case msiInstaller
    case exeInstaller
    case portableExecutable
    case unsupported
}

public struct WindowsEntryAnalysis: Equatable, Sendable {
    public var url: URL
    public var kind: WindowsEntryKind
    public var suggestedName: String
    public var peInfo: PEInfo?
    public var reason: String

    public var isInstaller: Bool {
        kind == .msiInstaller || kind == .exeInstaller
    }
}

/// Classifies any `.exe` or `.msi` opened from Finder or dropped onto blackwine
/// as either an installer or a portable application without executing it.
public enum WindowsEntryClassifier {
    private static let installerNameTokens = [
        "setup", "install", "installer", "unins", "vcredist", "vc_redist", "dotnet", "redist", "update"
    ]
    private static let installerMarkers: [Data] = [
        Data("NullsoftInst".utf8),
        Data("Inno Setup".utf8),
        Data("InstallShield".utf8),
        Data("WiX Burn".utf8),
        Data("7-Zip SFX".utf8),
        Data("requireAdministrator".utf8),
    ]

    public static func classify(_ url: URL) -> WindowsEntryAnalysis {
        let ext = url.pathExtension.lowercased()
        let name = suggestedName(for: url)
        if ext == "msi" {
            return WindowsEntryAnalysis(
                url: url,
                kind: .msiInstaller,
                suggestedName: name,
                peInfo: nil,
                reason: "Paquete instalador Windows (.msi)"
            )
        }
        guard ext == "exe" else {
            return WindowsEntryAnalysis(
                url: url,
                kind: .unsupported,
                suggestedName: name,
                peInfo: nil,
                reason: "Formato no soportado (.\(ext))"
            )
        }

        let peInfo = try? PEInspector.inspect(url)
        let lowerName = url.deletingPathExtension().lastPathComponent.lowercased()

        if installerNameTokens.contains(where: { lowerName.contains($0) }) {
            return WindowsEntryAnalysis(
                url: url,
                kind: .exeInstaller,
                suggestedName: name,
                peInfo: peInfo,
                reason: "Instalador detectado por nombre"
            )
        }

        // Check PE signature/manifest markers in bounded head+tail slices (fast, never loads huge games).
        if hasInstallerSignature(url) {
            return WindowsEntryAnalysis(
                url: url,
                kind: .exeInstaller,
                suggestedName: name,
                peInfo: peInfo,
                reason: "Instalador detectado por firma/manifest PE"
            )
        }

        return WindowsEntryAnalysis(
            url: url,
            kind: .portableExecutable,
            suggestedName: name,
            peInfo: peInfo,
            reason: "Ejecutable portable de Windows"
        )
    }

    public static func suggestedName(for url: URL) -> String {
        var stem = url.deletingPathExtension().lastPathComponent
        let noiseTokens = [
            "installer", "install", "setup", "x64", "x86", "amd64", "win64", "win32", "arm64", "portable"
        ]
        for token in noiseTokens {
            stem = stem.replacingOccurrences(of: "(?i)(^|[._\\-\\s])\(token)($|[._\\-\\s])", with: " ", options: .regularExpression)
        }
        stem = stem.replacingOccurrences(
            of: "(?i)(?<=[a-z0-9]{2})(installer|install|setup)(?=$|[._\\-\\s0-9])",
            with: " ",
            options: .regularExpression
        )
        let cleaned = stem
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: ".", with: " ")
            .split(separator: " ")
            .filter { part in
                !part.allSatisfy { $0.isNumber || $0 == "v" || $0 == "V" }
            }
            .map { part -> String in
                if part.contains(where: \.isUppercase) { return String(part) }
                return part.prefix(1).uppercased() + part.dropFirst()
            }
            .joined(separator: " ")
        return cleaned.isEmpty ? url.deletingPathExtension().lastPathComponent : cleaned
    }

    private static func hasInstallerSignature(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 512 * 1024)) ?? Data()
        if installerMarkers.contains(where: { head.range(of: $0) != nil }) { return true }
        if let fileSize = try? handle.seekToEnd(), fileSize > 512 * 1024 {
            let tailStart = fileSize > 256 * 1024 ? fileSize - 256 * 1024 : 0
            try? handle.seek(toOffset: tailStart)
            let tail = (try? handle.read(upToCount: 256 * 1024)) ?? Data()
            if installerMarkers.contains(where: { tail.range(of: $0) != nil }) { return true }
        }
        return false
    }
}
