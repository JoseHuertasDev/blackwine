// SPDX-License-Identifier: GPL-3.0-or-later
// Launch-time argument hygiene and per-application compatibility fixes for blackwine.

import Foundation

/// Launch-time argument hygiene plus narrowly-scoped, signature-matched workarounds for bugs that
/// live inside a specific Windows binary (they reproduce identically on Windows, so they cannot be
/// fixed in Wine/FEX). Each quirk is matched on an embedded product string, never on a file name.
public enum AppCompatibility {
    public struct Adjustment: Equatable, Sendable {
        public var arguments: [String]
        public var notes: [String]
        public var waitsForChildProcesses: Bool = true
    }

    /// Applies argument sanitization and any matching per-binary quirk.
    public static func adjust(arguments: [String], executable: URL) -> Adjustment {
        var args = sanitize(arguments)
        var notes: [String] = []
        var waitsForChildProcesses = true
        if isTellusimBrowser(executable) {
            let reordered = tellusimBrowserArguments(args)
            if reordered != args {
                args = reordered
                notes.append("Compatibilidad: argumentos de Tellusim Browser reordenados (archivo .zip primero)")
            }
        }
        if isEAAppInstaller(executable) {
            waitsForChildProcesses = false
            notes.append("Compatibilidad: instalador de EA app (ignora servicio residente en segundo plano)")
        }
        return Adjustment(arguments: args, notes: notes, waitsForChildProcesses: waitsForChildProcesses)
    }

    /// Strips embedded NULs (e.g. arguments persisted from Wine-written `.lnk` files whose
    /// StringData count includes the terminator). A NUL can never be part of a real argv entry.
    public static func sanitize(_ arguments: [String]) -> [String] {
        arguments.compactMap { arg in
            let clean = WindowsShortcutParser.truncatingAtNUL(arg)
            return (clean.isEmpty && !arg.isEmpty) ? nil : clean
        }
    }

    /// The launcher passes its environment to the game. Match its version resources so
    /// another publisher's launcher.exe keeps its own tray actions and the XInput fallback.
    static func isWhereWindsMeetLauncher(_ executable: URL) -> Bool {
        guard let data = try? Data(contentsOf: executable, options: .alwaysMapped),
              data.count < 64 * 1024 * 1024 else { return false }
        return data.range(of: "Where Winds Meet\0".data(using: .utf16LittleEndian)!) != nil
            && data.range(of: "Netease\0".data(using: .utf16LittleEndian)!) != nil
    }

    // MARK: - Tellusim Browser (GravityMark `bin/Browser.exe`, "Tellusim Browser 1.02")

    private static let tellusimBrowserMarker = Data("Tellusim Browser (build ".utf8)

    public static func isTellusimBrowser(_ executable: URL) -> Bool {
        guard let data = try? Data(contentsOf: executable, options: .alwaysMapped),
              data.count < 64 * 1024 * 1024 else { return false }
        return data.range(of: tellusimBrowserMarker) != nil
    }

    // MARK: - EA app WiX Burn Installer (`EAappInstaller.exe`)

    private static let eaBurnMarker = "WixBundleProviderKey".data(using: .utf16LittleEndian)!
    private static let eaAppTitleMarker = "EA app".data(using: .utf16LittleEndian)!
    private static let eaPublisherMarker = "Electronic Arts".data(using: .utf16LittleEndian)!

    /// Returns `true` when `executable` is EA app's WiX Burn installer, which launches
    /// `EABackgroundService.exe` and leaves it resident after installation completes.
    public static func isEAAppInstaller(_ executable: URL) -> Bool {
        guard let data = try? Data(contentsOf: executable, options: .alwaysMapped),
              data.count < 64 * 1024 * 1024 else { return false }
        return data.range(of: eaBurnMarker) != nil
            && data.range(of: eaAppTitleMarker) != nil
            && data.range(of: eaPublisherMarker) != nil
    }

    /// Tellusim Browser's argv loop is two `if` chains with a missing `else` between them:
    /// `-verbose | -root <dir> | -port <n>` and then `-dialog | else (skip next non-option arg)`.
    /// After `-root browser/` consumes its value, the second chain also swallows the following
    /// positional archive, so the vendor shortcut `-root browser/ ../browser.zip` never opens
    /// `../browser.zip` and every request 404s. Positional archives are order-independent, so
    /// moving them in front of the options yields the exact semantics the shortcut intends.
    public static func tellusimBrowserArguments(_ arguments: [String]) -> [String] {
        let valueOptions: Set<String> = ["root", "r", "port", "p"]
        let flagOptions: Set<String> = ["verbose", "v", "dialog", "d"]
        var positional: [String] = []
        var options: [String] = []
        var i = 0
        while i < arguments.count {
            let arg = arguments[i]
            guard arg.hasPrefix("-") else {
                positional.append(arg)
                i += 1
                continue
            }
            let name = String(arg.drop(while: { $0 == "-" }))
            let hasNext = i + 1 < arguments.count
            if valueOptions.contains(name), hasNext {
                options += [arg, arguments[i + 1]]
                i += 2
            } else if flagOptions.contains(name) {
                options.append(arg)
                i += 1
            } else if hasNext, !arguments[i + 1].hasPrefix("-") {
                // Unknown option: the binary itself treats the next non-option token as its value.
                options += [arg, arguments[i + 1]]
                i += 2
            } else {
                options.append(arg)
                i += 1
            }
        }
        return positional + options
    }
}
