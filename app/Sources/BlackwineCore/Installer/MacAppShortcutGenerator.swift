// SPDX-License-Identifier: GPL-3.0-or-later

import CoreServices
import Foundation

/// Generates lightweight macOS `.app` launcher bundles in `~/Applications/BlackWine/<Name>.app`
/// so installed Windows apps appear in Finder, Spotlight, Launchpad, and Dock with their real
/// rounded macOS PE icon both while running and in Dock Recent Apps / pinned tiles.
public enum MacAppShortcutGenerator {
    public static let currentBundleFormatVersion = "2"

    public struct GeneratedShortcut: Equatable, Sendable {
        public var appBundleURL: URL
        public var iconPNGURL: URL?
        public var iconICNSURL: URL?
    }

    public static func belongsToEntry(_ url: URL, id: UUID) -> Bool {
        guard url.pathExtension == "app",
              (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let bytes = try? Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
              let fields = try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any],
              let value = fields["BlackwineAppID"] as? String else { return false }
        return UUID(uuidString: value) == id
    }

    static func destination(for app: WindowsApp, directory: URL) throws -> URL {
        let base = sanitizeBundleName(app.name)
        let standard = directory.appendingPathComponent("\(base).app", isDirectory: true)
        let unique = directory.appendingPathComponent("\(base) - \(app.id.uuidString.prefix(8)).app", isDirectory: true)
        for url in [standard, unique] where belongsToEntry(url, id: app.id) { return url }
        for url in [standard, unique] {
            var info = stat()
            if lstat(url.path, &info) != 0 && errno == ENOENT { return url }
        }
        throw BlackwineError.shortcutFailed(L10n.t(en: "Shortcut name already in use.", es: "Ya existe otro acceso con ese nombre."))
    }

    public static func generate(
        for app: WindowsApp,
        in directory: URL = AppSettings.shortcutsDirectory,
        iconCacheDirectory: URL = AppSettings.cachesDirectory.appendingPathComponent("icons", isDirectory: true),
        fallbackICNSURL: URL? = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
        blackwineExecutablePath: String? = nil,
        hostExecutablePath: String? = nil
    ) throws -> GeneratedShortcut {
        let fm = FileManager.default
        let bundleURL = try destination(for: app, directory: directory)
        let slug = PrefixManager.slug(app.name) + "-" + app.id.uuidString.prefix(8).lowercased()
        let contents = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        let macOSDir = contents.appendingPathComponent("MacOS", isDirectory: true)
        let resourcesDir = contents.appendingPathComponent("Resources", isDirectory: true)

        do {
            try fm.createDirectory(at: macOSDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: iconCacheDirectory, withIntermediateDirectories: true)
        } catch {
            throw BlackwineError.shortcutFailed(error.localizedDescription)
        }

        // Extract and shape icon from the PE executable into a macOS squircle (.icns + cached .png).
        let icnsDest = resourcesDir.appendingPathComponent("AppIcon.icns")
        let pngDest = iconCacheDirectory.appendingPathComponent("\(app.id.uuidString).png")
        var savedPNG: URL?
        var savedICNS: URL?

        if let extracted = try? PEIconExtractor.extract(from: app.executableURL) {
            try? extracted.icnsData.write(to: icnsDest, options: .atomic)
            try? extracted.pngData.write(to: pngDest, options: .atomic)
            savedICNS = icnsDest
            savedPNG = pngDest
        } else if let fallbackICNSURL, fm.fileExists(atPath: fallbackICNSURL.path) {
            try? fm.removeItem(at: icnsDest)
            try? fm.copyItem(at: fallbackICNSURL, to: icnsDest)
            savedICNS = icnsDest
        }

        // Write Info.plist
        let category = app.kind == .game ? "public.app-category.games" : "public.app-category.utilities"
        let bundleID = "io.blackwine.shortcut.\(slug)"
        var plist: [String: Any] = [
            "CFBundleName": app.name,
            "CFBundleDisplayName": app.name,
            "CFBundleIdentifier": bundleID,
            "CFBundleExecutable": slug,
            "CFBundleIconFile": "AppIcon",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "LSMinimumSystemVersion": "27.0",
            "LSApplicationCategoryType": category,
            "LSMultipleInstancesProhibited": true,
            "NSHighResolutionCapable": true,
            "BlackwineAppID": app.id.uuidString,
            "BlackwineTargetExecutable": app.executableURL.path,
            "CFBundleDocumentTypes": [
                [
                    "CFBundleTypeName": "Any Document",
                    "CFBundleTypeRole": "Viewer",
                    "LSHandlerRank": "Alternate",
                    "LSItemContentTypes": ["public.data"],
                ]
            ],
        ]
        #if STEAM_LAB
        plist["CFBundleIdentifier"] = "\(SteamLabMode.bundleID).shortcut.\(slug)"
        plist["BlackwineParentAppPath"] = Bundle.main.bundleURL.path
        plist.removeValue(forKey: "CFBundleDocumentTypes")
        #else
        if Bundle.main.bundleIdentifier == "io.blackwine.app" {
            plist["BlackwineParentAppPath"] = Bundle.main.bundleURL.path
        } else if fm.fileExists(atPath: "/Applications/BlackWine.app") {
            plist["BlackwineParentAppPath"] = "/Applications/BlackWine.app"
        }
        #endif
        if app.kind == .game {
            plist["LSSupportsGameMode"] = true
            plist["GCSupportsGameMode"] = true
        }

        let plistURL = contents.appendingPathComponent("Info.plist")
        do {
            let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try plistData.write(to: plistURL, options: .atomic)
        } catch {
            throw BlackwineError.shortcutFailed("No se pudo escribir Info.plist: \(error.localizedDescription)")
        }

        let execURL = macOSDir.appendingPathComponent(slug)
        let resolvedHost = hostExecutablePath ?? resolveHostExecutable()
        if let resolvedHost, fm.isExecutableFile(atPath: resolvedHost) {
            do {
                // Copy raw Mach-O bytes without carrying over com.apple.quarantine from BlackWine.app,
                // then strip the parent app's Developer ID CodeDirectory and ad-hoc sign for this bundle.
                let hostBytes = try Data(contentsOf: URL(fileURLWithPath: resolvedHost))
                try hostBytes.write(to: execURL, options: .atomic)
                try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: execURL.path)
                adHocSignGeneratedBundle(bundleURL: bundleURL, executableURL: execURL)
            } catch {
                throw BlackwineError.shortcutFailed("No se pudo crear el ejecutable del lanzador: \(error.localizedDescription)")
            }
        } else {
            #if STEAM_LAB
            throw BlackwineError.shortcutFailed("Steam Lab requires its own host.")
            #else
            // Fallback shell stub when blackwine-host binary is unavailable (e.g. standalone core tests).
            let preferredExec = blackwineExecutablePath ?? resolveLauncherExecutable()
            let escapedExec = preferredExec.replacingOccurrences(of: "'", with: "'\\''")
            let launcherScript = """
            #!/bin/sh
            set -e
            APP_ID="\(app.id.uuidString)"
            if [ -x '\(escapedExec)' ]; then
              exec '\(escapedExec)' --launch "$APP_ID" "$@"
            fi
            for CANDIDATE in \
              "/Applications/BlackWine.app/Contents/MacOS/blackwinectl" \
              "$HOME/Applications/BlackWine.app/Contents/MacOS/blackwinectl" \
              "/Applications/BlackWine.app/Contents/MacOS/blackwine" \
              "$HOME/Applications/BlackWine.app/Contents/MacOS/blackwine" \
              "/Applications/blackwine.app/Contents/MacOS/blackwinectl" \
              "$HOME/Applications/blackwine.app/Contents/MacOS/blackwinectl" \
              "/Applications/blackwine.app/Contents/MacOS/blackwine" \
              "$HOME/Applications/blackwine.app/Contents/MacOS/blackwine"; do
              if [ -x "$CANDIDATE" ]; then
                exec "$CANDIDATE" --launch "$APP_ID" "$@"
              fi
            done
            exec /usr/bin/open -a BlackWine --args --launch "$APP_ID" "$@"
            """
            do {
                try Data(launcherScript.utf8).write(to: execURL, options: .atomic)
                try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: execURL.path)
            } catch {
                throw BlackwineError.shortcutFailed("No se pudo crear el ejecutable del lanzador: \(error.localizedDescription)")
            }
            #endif
        }

        let markerURL = resourcesDir.appendingPathComponent(".bw-host-version")
        try? Data(currentBundleFormatVersion.utf8).write(to: markerURL, options: .atomic)

        // Touch bundle modification date and refresh LaunchServices so Finder/Dock see the new icon immediately.
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: bundleURL.path)
        #if !STEAM_LAB
        LSRegisterURL(bundleURL as CFURL, true)
        #endif
        return GeneratedShortcut(appBundleURL: bundleURL, iconPNGURL: savedPNG, iconICNSURL: savedICNS)
    }

    /// Ensures an up-to-date native Cocoa host `.app` bundle exists for `app` (upgrading legacy shell-stub
    /// shortcuts and unrounded icons in place, or creating a cache-only bundle when the user disabled shortcuts).
    @discardableResult
    public static func ensureHostBundle(
        for app: WindowsApp,
        cacheDirectory: URL = AppSettings.cachesDirectory.appendingPathComponent("HostApps", isDirectory: true),
        iconCacheDirectory: URL = AppSettings.cachesDirectory.appendingPathComponent("icons", isDirectory: true),
        hostExecutablePath: String? = nil
    ) -> GeneratedShortcut? {
        let fm = FileManager.default
        let targetDirectory: URL
        if let shortcut = app.shortcutAppPath {
            targetDirectory = shortcut.deletingLastPathComponent()
        } else {
            targetDirectory = cacheDirectory
        }
        guard let bundleURL = try? destination(for: app, directory: targetDirectory) else { return nil }
        let icnsURL = bundleURL.appendingPathComponent("Contents/Resources/AppIcon.icns")
        let pngURL = iconCacheDirectory.appendingPathComponent("\(app.id.uuidString).png")
        let markerURL = bundleURL.appendingPathComponent("Contents/Resources/.bw-host-version")
        let resolvedHost = hostExecutablePath ?? resolveHostExecutable()

        if belongsToEntry(bundleURL, id: app.id), let marker = try? String(contentsOf: markerURL, encoding: .utf8),
           marker == currentBundleFormatVersion,
           let execURL = hostLaunchExecutable(for: bundleURL),
           fm.isExecutableFile(atPath: execURL.path) {
            var binaryCurrent = true
            if let resolvedHost,
               let hostAttrs = try? fm.attributesOfItem(atPath: resolvedHost),
               let execAttrs = try? fm.attributesOfItem(atPath: execURL.path),
               let hostSize = hostAttrs[.size] as? NSNumber,
               let execSize = execAttrs[.size] as? NSNumber,
               hostSize != execSize {
                binaryCurrent = false
            } else if resolvedHost != nil, isShellScriptStub(execURL) {
                binaryCurrent = false
            }
            if binaryCurrent {
                return GeneratedShortcut(
                    appBundleURL: bundleURL,
                    iconPNGURL: fm.fileExists(atPath: pngURL.path) ? pngURL : nil,
                    iconICNSURL: fm.fileExists(atPath: icnsURL.path) ? icnsURL : nil
                )
            }
        }

        return try? generate(
            for: app,
            in: targetDirectory,
            iconCacheDirectory: iconCacheDirectory,
            hostExecutablePath: resolvedHost
        )
    }

    public static func hostLaunchExecutable(for bundleURL: URL) -> URL? {
        let plistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let execName = dict["CFBundleExecutable"] as? String,
              !execName.isEmpty else {
            return nil
        }
        let execURL = bundleURL.appendingPathComponent("Contents/MacOS/\(execName)")
        guard FileManager.default.isExecutableFile(atPath: execURL.path),
              !isShellScriptStub(execURL) else {
            return nil
        }
        return execURL
    }

    public static func remove(at bundleURL: URL) {
        if FileManager.default.fileExists(atPath: bundleURL.path) {
            try? FileManager.default.trashItem(at: bundleURL, resultingItemURL: nil)
        }
    }

    private static func isShellScriptStub(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: 2)) ?? Data()
        return header == Data("#!".utf8)
    }

    private static func adHocSignGeneratedBundle(bundleURL: URL, executableURL: URL) {
        let strip = Process()
        strip.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        strip.arguments = ["--remove-signature", executableURL.path]
        strip.standardOutput = FileHandle.nullDevice
        strip.standardError = FileHandle.nullDevice
        try? strip.run()
        strip.waitUntilExit()

        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", bundleURL.path]
        sign.standardOutput = FileHandle.nullDevice
        sign.standardError = FileHandle.nullDevice
        try? sign.run()
        sign.waitUntilExit()
    }

    private static func sanitizeBundleName(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\")
        let cleaned = raw.components(separatedBy: forbidden).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Windows App" : cleaned
    }

    private static func resolveHostExecutable() -> String? {
        let fm = FileManager.default
        if let sibling = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("blackwine-host"),
           fm.isExecutableFile(atPath: sibling.path) {
            return sibling.path
        }
        #if STEAM_LAB
        return nil
        #else
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            "/Applications/BlackWine.app/Contents/MacOS/blackwine-host",
            "\(home)/Applications/BlackWine.app/Contents/MacOS/blackwine-host",
            "/Applications/blackwine.app/Contents/MacOS/blackwine-host",
            "\(home)/Applications/blackwine.app/Contents/MacOS/blackwine-host",
        ]
        return candidates.first { fm.isExecutableFile(atPath: $0) }
        #endif
    }

    private static func resolveLauncherExecutable() -> String {
        let fm = FileManager.default
        if let cli = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("blackwinectl"),
           fm.isExecutableFile(atPath: cli.path) {
            return cli.path
        }
        if let exe = Bundle.main.executableURL,
           exe.lastPathComponent == "blackwine" || exe.lastPathComponent == "blackwinectl",
           fm.isExecutableFile(atPath: exe.path) {
            return exe.path
        }
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            "/Applications/BlackWine.app/Contents/MacOS/blackwinectl",
            "\(home)/Applications/BlackWine.app/Contents/MacOS/blackwinectl",
            "/Applications/BlackWine.app/Contents/MacOS/blackwine",
            "\(home)/Applications/BlackWine.app/Contents/MacOS/blackwine",
            "/Applications/blackwine.app/Contents/MacOS/blackwinectl",
            "\(home)/Applications/blackwine.app/Contents/MacOS/blackwinectl",
            "/Applications/blackwine.app/Contents/MacOS/blackwine",
            "\(home)/Applications/blackwine.app/Contents/MacOS/blackwine",
        ]
        if let found = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) {
            return found
        }
        return Bundle.main.executablePath ?? "/Applications/BlackWine.app/Contents/MacOS/blackwine"
    }
}
