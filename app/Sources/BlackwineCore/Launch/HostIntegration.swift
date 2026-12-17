// SPDX-License-Identifier: GPL-3.0-or-later
// macOS host integration for URLs opened by Windows apps through Wine's winebrowser.

import Foundation

/// Wine's `winebrowser` (behind `ShellExecute("http://…")`) tries `xdg-open` on the Unix PATH before
/// `/usr/bin/open`. blackwine puts its own `xdg-open` first on PATH for every app it launches so URLs
/// opened by Windows apps go through one place on the Mac side.
///
/// It rewrites `http://localhost…` to `http://127.0.0.1…`: browsers attach every cookie set for
/// `localhost` by unrelated dev servers (cookies ignore ports) to the app's local UI. That overflows
/// small embedded HTTP servers. Tellusim Browser (GravityMark's launcher) reads at most ~2 KB per
/// request, so requests stop parsing, the page stays black, and the server eventually crashes.
/// `127.0.0.1` is the same loopback socket but a different cookie host, so no stray cookies reach it.
public enum HostIntegration {
    public static let urlOpenerScript = """
    #!/bin/sh
    # blackwine: opens URLs/files requested by Windows apps (Wine winebrowser) with macOS `open`.
    # http://localhost → http://127.0.0.1 so the Mac browser does not attach cookies that other
    # localhost servers set (cookies ignore ports); they overflow small embedded HTTP servers.
    target="$1"
    [ -n "$target" ] || exit 1
    case "$target" in
      http://localhost|http://localhost[:/?#]*) target="http://127.0.0.1${target#http://localhost}" ;;
      HTTP://LOCALHOST|HTTP://LOCALHOST[:/?#]*) target="http://127.0.0.1${target#HTTP://LOCALHOST}" ;;
    esac
    exec /usr/bin/open "$target"

    """

    public static var defaultHelpersDirectory: URL {
        AppSettings.supportDirectory.appendingPathComponent("bin", isDirectory: true)
    }

    /// Writes (or refreshes) the `xdg-open` shim and returns its directory, or `nil` on failure.
    @discardableResult
    public static func ensureURLOpener(in directory: URL = defaultHelpersDirectory) -> URL? {
        let fm = FileManager.default
        let script = directory.appendingPathComponent("xdg-open")
        let data = Data(urlOpenerScript.utf8)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            if (try? Data(contentsOf: script)) != data {
                try data.write(to: script, options: .atomic)
            }
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            return directory
        } catch {
            return nil
        }
    }

    /// Windows launcher/store custom URL schemes registered natively in `blackwine.app`'s Info.plist
    /// so macOS browsers can hand deep-links / OAuth callbacks back to the matching Wine prefix.
    public static let supportedExternalURLSchemes: Set<String> = [
        "ea", "link2ea", "origin", "origin2", "luna2ea"
    ]

    /// `true` when `url` uses a non-file, non-HTTP(S) scheme handled by a Windows app inside a prefix.
    public static func isExternalWindowsURL(_ url: URL) -> Bool {
        guard !url.isFileURL, let scheme = url.scheme?.lowercased(), !scheme.isEmpty else {
            return false
        }
        return scheme != "http" && scheme != "https" && scheme != "blackwine"
    }

    /// `PATH` with blackwine's helper directory first (no duplicates).
    public static func path(prepending helpers: URL, to current: String?) -> String {
        let base = (current?.isEmpty == false) ? current! : "/usr/bin:/bin:/usr/sbin:/sbin"
        let rest = base.split(separator: ":").map(String.init).filter { $0 != helpers.path }
        return ([helpers.path] + rest).joined(separator: ":")
    }
}
