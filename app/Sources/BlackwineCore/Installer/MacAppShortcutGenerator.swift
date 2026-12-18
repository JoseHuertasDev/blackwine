// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Generates lightweight macOS `.app` launcher bundles in `~/Applications/BlackWine/<Name>.app`
/// so installed Windows apps appear in Finder, Spotlight, Launchpad, and Dock with their real PE icon.
public enum MacAppShortcutGenerator {
    public struct GeneratedShortcut: Equatable, Sendable {
        public var appBundleURL: URL
        public var iconPNGURL: URL?
        public var iconICNSURL: URL?
    }

    public static func generate(
        for app: WindowsApp,
        in directory: URL = AppSettings.shortcutsDirectory,
        iconCacheDirectory: URL = AppSettings.cachesDirectory.appendingPathComponent("icons", isDirectory: true),
        fallbackICNSURL: URL? = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
        blackwineExecutablePath: String? = nil
    ) throws -> GeneratedShortcut {
        let fm = FileManager.default
        let safeBundleName = sanitizeBundleName(app.name)
        let slug = PrefixManager.slug(app.name)
        let bundleURL = directory.appendingPathComponent("\(safeBundleName).app", isDirectory: true)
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

        // Extract icon from the PE executable (pure Swift .rsrc → .icns + cached .png).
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
        let category = app.kind == .game ? "public.app-category.games" : "public.app-category.productivity"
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

        // Write lightweight executable stub that invokes blackwinectl / blackwine --launch <UUID>
        // forwarding any dropped or opened Mac files directly (converted to Z:\... inside blackwine).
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

        let execURL = macOSDir.appendingPathComponent(slug)
        do {
            try Data(launcherScript.utf8).write(to: execURL, options: .atomic)
            try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: execURL.path)
        } catch {
            throw BlackwineError.shortcutFailed("No se pudo crear el ejecutable del lanzador: \(error.localizedDescription)")
        }

        // Touch bundle modification date so Finder refreshes the icon immediately.
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: bundleURL.path)
        return GeneratedShortcut(appBundleURL: bundleURL, iconPNGURL: savedPNG, iconICNSURL: savedICNS)
    }

    public static func remove(at bundleURL: URL) {
        if FileManager.default.fileExists(atPath: bundleURL.path) {
            try? FileManager.default.trashItem(at: bundleURL, resultingItemURL: nil)
        }
    }

    private static func sanitizeBundleName(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\")
        let cleaned = raw.components(separatedBy: forbidden).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Windows App" : cleaned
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
