// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct AppUpdateRelease: Codable, Equatable, Sendable {
    public var version: String
    public var build: String
    public var url: URL
    public var sha256: String
    public var size: Int64
    public var notes: String
    public var minimumSystemVersion: String

    public init(
        version: String,
        build: String,
        url: URL,
        sha256: String,
        size: Int64,
        notes: String,
        minimumSystemVersion: String = "27.0"
    ) {
        self.version = version
        self.build = build
        self.url = url
        self.sha256 = sha256
        self.size = size
        self.notes = notes
        self.minimumSystemVersion = minimumSystemVersion
    }
}

public enum AppUpdateCheckResult: Equatable, Sendable {
    case upToDate(String)
    case available(AppUpdateRelease)
    case needsNewerMacOS(AppUpdateRelease)
}

public enum AppUpdater {
    public static let expectedBundleIdentifier = "io.blackwine.app"

    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        let lhs = parseVersion(candidate)
        let rhs = parseVersion(current)

        let count = max(lhs.numbers.count, rhs.numbers.count)
        for index in 0..<count {
            let l = index < lhs.numbers.count ? lhs.numbers[index] : 0
            let r = index < rhs.numbers.count ? rhs.numbers[index] : 0
            if l != r {
                return l > r
            }
        }

        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            return false
        case (nil, _?):
            // Stable release is newer than a prerelease of the same version.
            return true
        case (_?, nil):
            return false
        case let (lPre?, rPre?):
            return comparePrerelease(lPre, rPre) > 0
        }
    }

    public static func evaluate(
        release: AppUpdateRelease,
        currentVersion: String,
        systemVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> AppUpdateCheckResult {
        guard isNewer(release.version, than: currentVersion) else {
            return .upToDate(currentVersion)
        }
        if !release.minimumSystemVersion.isEmpty &&
            !RuntimeDownloader.isHostMacOSAtLeast(release.minimumSystemVersion, hostVersion: systemVersion) {
            return .needsNewerMacOS(release)
        }
        return .available(release)
    }

    public static func check(
        currentVersion: String,
        feedURL: URL,
        systemVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) async throws -> AppUpdateCheckResult {
        guard RuntimeDownloader.isTrustedURL(feedURL) else {
            throw UpdateError.untrustedURL(feedURL.absoluteString)
        }
        let (data, response) = try await URLSession.shared.data(from: feedURL)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.invalidResponse("Non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw UpdateError.httpError(http.statusCode)
        }
        let release: AppUpdateRelease
        do {
            release = try JSONDecoder().decode(AppUpdateRelease.self, from: data)
        } catch {
            throw UpdateError.invalidResponse(error.localizedDescription)
        }
        return evaluate(release: release, currentVersion: currentVersion, systemVersion: systemVersion)
    }

    public static func prepareUpdate(
        zipURL: URL,
        release: AppUpdateRelease,
        currentVersion: String
    ) throws -> URL {
        guard isNewer(release.version, than: currentVersion) else {
            throw UpdateError.invalidPackage(
                L10n.t(
                    en: "Update version \(release.version) is not newer than \(currentVersion).",
                    es: "La versión \(release.version) no es más nueva que \(currentVersion)."
                )
            )
        }

        let actualHash = try RuntimeDownloader.sha256(of: zipURL)
        let expectedHash = release.sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard actualHash.lowercased() == expectedHash else {
            throw UpdateError.checksumMismatch(expected: expectedHash, actual: actualHash)
        }

        let fm = FileManager.default
        let unpackDir = fm.temporaryDirectory.appendingPathComponent("blackwine-update-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: unpackDir, withIntermediateDirectories: true)
        } catch {
            throw UpdateError.fileSystemError(error.localizedDescription)
        }

        do {
            try RuntimeDownloader.runProcess(
                executable: "/usr/bin/ditto",
                arguments: ["-x", "-k", zipURL.path, unpackDir.path]
            ) { errText in
                UpdateError.extractionFailed(errText)
            }

            guard let appBundle = locateAppBundle(in: unpackDir, fileManager: fm) else {
                throw UpdateError.invalidPackage(
                    L10n.t(
                        en: "BlackWine.app was not found in the archive.",
                        es: "No se encontró BlackWine.app dentro del archivo."
                    )
                )
            }

            let plistURL = appBundle.appendingPathComponent("Contents/Info.plist")
            guard let plistData = try? Data(contentsOf: plistURL),
                  let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] else {
                throw UpdateError.invalidPackage(
                    L10n.t(
                        en: "Missing or unreadable Contents/Info.plist.",
                        es: "Falta Contents/Info.plist o no se pudo leer."
                    )
                )
            }

            guard let bundleID = plist["CFBundleIdentifier"] as? String,
                  bundleID == expectedBundleIdentifier else {
                throw UpdateError.invalidPackage(
                    L10n.t(
                        en: "Bundle identifier mismatch (expected \(expectedBundleIdentifier)).",
                        es: "El identificador del paquete no coincide (se esperaba \(expectedBundleIdentifier))."
                    )
                )
            }

            guard let bundleVersion = plist["CFBundleShortVersionString"] as? String,
                  !bundleVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw UpdateError.invalidPackage(
                    L10n.t(
                        en: "Missing CFBundleShortVersionString in update bundle.",
                        es: "Falta CFBundleShortVersionString en el paquete de actualización."
                    )
                )
            }

            let normalizedBundleVer = normalizeVersionString(bundleVersion)
            let normalizedReleaseVer = normalizeVersionString(release.version)
            guard normalizedBundleVer == normalizedReleaseVer,
                  isNewer(bundleVersion, than: currentVersion) else {
                throw UpdateError.invalidPackage(
                    L10n.t(
                        en: "Bundle version \(bundleVersion) does not match expected newer release \(release.version).",
                        es: "La versión del bundle (\(bundleVersion)) no coincide con la versión esperada (\(release.version))."
                    )
                )
            }

            return appBundle
        } catch {
            try? fm.removeItem(at: unpackDir)
            throw error
        }
    }

    private static func locateAppBundle(in root: URL, fileManager: FileManager) -> URL? {
        let direct = root.appendingPathComponent("BlackWine.app", isDirectory: true)
        if fileManager.fileExists(atPath: direct.path) {
            return direct
        }
        guard let children = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        for child in children {
            let nested = child.appendingPathComponent("BlackWine.app", isDirectory: true)
            if fileManager.fileExists(atPath: nested.path) {
                return nested
            }
        }
        return nil
    }

    private static func normalizeVersionString(_ version: String) -> String {
        var trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        if let plus = trimmed.firstIndex(of: "+") {
            trimmed = String(trimmed[..<plus])
        }
        return trimmed
    }

    private static func parseVersion(_ raw: String) -> (numbers: [Int], prerelease: String?) {
        let clean = normalizeVersionString(raw)
        let parts = clean.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let core = String(parts[0])
        let prerelease = parts.count > 1 && !parts[1].isEmpty ? String(parts[1]) : nil
        let numbers = core.split(separator: ".").map { Int($0) ?? 0 }
        return (numbers, prerelease)
    }

    private static func comparePrerelease(_ lhs: String, _ rhs: String) -> Int {
        let lParts = lhs.split(separator: ".").map(String.init)
        let rParts = rhs.split(separator: ".").map(String.init)
        let count = max(lParts.count, rParts.count)
        for i in 0..<count {
            if i >= lParts.count { return -1 }
            if i >= rParts.count { return 1 }
            let l = lParts[i]
            let r = rParts[i]
            if let li = Int(l), let ri = Int(r) {
                if li != ri { return li < ri ? -1 : 1 }
            } else if l != r {
                return l < r ? -1 : 1
            }
        }
        return 0
    }
}
