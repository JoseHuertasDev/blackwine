// SPDX-License-Identifier: GPL-3.0-or-later

@testable import BlackwineCore
import Foundation
import Testing

@Suite("External drive mapping and multi-drive installer detection")
struct ExternalDriveTests {
    private static func makeMinimalGUIPE() -> Data {
        var pe = Data(count: 512)
        pe[0] = 0x4d; pe[1] = 0x5a; pe[0x3c] = 0x80
        pe[0x80] = 0x50; pe[0x81] = 0x45
        pe[0x84] = 0x64; pe[0x85] = 0x86 // x64
        pe[0x94] = 0xf0; pe[0x96] = 0x22
        pe[0x98] = 0x0b; pe[0x99] = 0x02; pe[0xdc] = 2 // GUI subsystem
        return pe
    }

    private static func makeShortcut(relativeTarget: String, workingDir: String, arguments: String = "") -> Data {
        var link = Data(count: 76)
        link[0] = 76
        link[4..<20] = Data([1, 20, 2, 0, 0, 0, 0, 0, 192, 0, 0, 0, 0, 0, 0, 70])
        link[20] = arguments.isEmpty ? 0x18 : 0x38 // RelativePath + WorkingDir (+ Arguments)
        var fields = [relativeTarget, workingDir]
        if !arguments.isEmpty { fields.append(arguments) }
        for field in fields {
            let bytes = Array(field.utf8)
            link.append(contentsOf: [UInt8(bytes.count & 0xff), UInt8((bytes.count >> 8) & 0xff)])
            link.append(contentsOf: bytes)
        }
        return link
    }

    @Test func syncExternalVolumesAssignsStableLettersAndRespectsMountmgr() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("bw-ext-\(UUID())", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let prefixURL = root.appendingPathComponent("pfx", isDirectory: true)
        let dosdevices = prefixURL.appendingPathComponent("dosdevices", isDirectory: true)
        try fm.createDirectory(at: dosdevices, withIntermediateDirectories: true)
        try fm.createDirectory(at: prefixURL.appendingPathComponent("drive_c", isDirectory: true), withIntermediateDirectories: true)
        try Data("WINE REGISTRY".utf8).write(to: prefixURL.appendingPathComponent("system.reg"))

        // Standard c:, z:, plus a mountmgr-owned DMG on d:/d::
        try fm.createSymbolicLink(atPath: dosdevices.appendingPathComponent("c:").path, withDestinationPath: "../drive_c")
        try fm.createSymbolicLink(atPath: dosdevices.appendingPathComponent("z:").path, withDestinationPath: "/")
        try fm.createSymbolicLink(atPath: dosdevices.appendingPathComponent("d:").path, withDestinationPath: "/Volumes/InstallerDMG")
        try fm.createSymbolicLink(atPath: dosdevices.appendingPathComponent("d::").path, withDestinationPath: "/dev/rdisk9s1")

        let gamesVol = root.appendingPathComponent("Volumes/Games", isDirectory: true)
        let extraVol = root.appendingPathComponent("Volumes/Extra", isDirectory: true)
        try fm.createDirectory(at: gamesVol, withIntermediateDirectories: true)
        try fm.createDirectory(at: extraVol, withIntermediateDirectories: true)

        let prefix = WinePrefix(name: "Windows", path: prefixURL)
        let first = PrefixManager.syncExternalVolumes(in: prefix, volumes: [gamesVol, extraVol])
        #expect(first["e"] == gamesVol.standardizedFileURL)
        #expect(first["f"] == extraVol.standardizedFileURL)
        #expect(try fm.destinationOfSymbolicLink(atPath: dosdevices.appendingPathComponent("e:").path) == gamesVol.standardizedFileURL.path)
        #expect(try fm.destinationOfSymbolicLink(atPath: dosdevices.appendingPathComponent("f:").path) == extraVol.standardizedFileURL.path)

        // Removing the DMG on d: and re-syncing must preserve Games on e: and Extra on f:
        try fm.removeItem(at: dosdevices.appendingPathComponent("d:"))
        try fm.removeItem(at: dosdevices.appendingPathComponent("d::"))
        let second = PrefixManager.syncExternalVolumes(in: prefix, volumes: [gamesVol, extraVol])
        #expect(second["e"] == gamesVol.standardizedFileURL)
        #expect(second["f"] == extraVol.standardizedFileURL)
    }

    @Test func shortcutParserResolvesExternalDrivesAndRejectsTraversal() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("bw-lnk-\(UUID())", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let prefixURL = root.appendingPathComponent("pfx", isDirectory: true)
        let dosdevices = prefixURL.appendingPathComponent("dosdevices", isDirectory: true)
        let externalDrive = root.appendingPathComponent("ExternalGames", isDirectory: true)
        let gameDir = externalDrive.appendingPathComponent("Where Winds Meet/Win32", isDirectory: true)
        try fm.createDirectory(at: dosdevices, withIntermediateDirectories: true)
        try fm.createDirectory(at: prefixURL.appendingPathComponent("drive_c", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: gameDir, withIntermediateDirectories: true)
        let launcher = gameDir.appendingPathComponent("launcher.exe")
        try Self.makeMinimalGUIPE().write(to: launcher)

        try fm.createSymbolicLink(atPath: dosdevices.appendingPathComponent("c:").path, withDestinationPath: "../drive_c")
        try fm.createSymbolicLink(atPath: dosdevices.appendingPathComponent("g:").path, withDestinationPath: externalDrive.path)

        let prefix = WinePrefix(name: "Windows", path: prefixURL)
        let resolved = WindowsShortcutParser.resolveURL(#"G:\Where Winds Meet\Win32\launcher.exe"#, prefix: prefix)
        #expect(resolved?.standardizedFileURL == launcher.standardizedFileURL)
        #expect(WindowsShortcutParser.resolveURL(#"G:\..\etc\passwd"#, prefix: prefix) == nil)
        #expect(WindowsShortcutParser.resolveURL(#"X:\MissingDrive\app.exe"#, prefix: prefix) == nil)
    }

    @Test func installerDetectsAndRegistersAppInstalledToExternalDrive() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("bw-ext-install-\(UUID())", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let prefixURL = root.appendingPathComponent("pfx", isDirectory: true)
        let dosdevices = prefixURL.appendingPathComponent("dosdevices", isDirectory: true)
        let externalDrive = root.appendingPathComponent("ExternalSSD", isDirectory: true)
        let desktopDir = prefixURL.appendingPathComponent("drive_c/users/Public/Desktop", isDirectory: true)
        try fm.createDirectory(at: dosdevices, withIntermediateDirectories: true)
        try fm.createDirectory(at: externalDrive, withIntermediateDirectories: true)
        try fm.createDirectory(at: desktopDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: dosdevices.appendingPathComponent("c:").path, withDestinationPath: "../drive_c")
        try fm.createSymbolicLink(atPath: dosdevices.appendingPathComponent("d:").path, withDestinationPath: externalDrive.path)

        let prefix = WinePrefix(name: "Windows", path: prefixURL)
        let library = AppLibrary(fileURL: root.appendingPathComponent("library.json"))
        let gameDir = externalDrive.appendingPathComponent("Where Winds Meet/Win32/deploy", isDirectory: true)
        let launcherURL = gameDir.appendingPathComponent("launcher.exe")

        let entry = try await AppInstaller.runInstallation(
            prefix: prefix,
            installer: root.appendingPathComponent("wwm_setup.exe"),
            name: "Where Winds Meet",
            preferShortcutName: true,
            graphics: .init(),
            language: .es,
            setup: {
                try fm.createDirectory(at: gameDir, withIntermediateDirectories: true)
                try Self.makeMinimalGUIPE().write(to: launcherURL)
                let lnk = Self.makeShortcut(
                    relativeTarget: "launcher.exe",
                    workingDir: #"D:\Where Winds Meet\Win32\deploy"#
                )
                try lnk.write(to: desktopDir.appendingPathComponent("Where Winds Meet.lnk"))
                return .exited(code: 0)
            },
            tick: {},
            processes: { [] },
            progress: { _ in },
            prepareIcon: { _ in },
            register: { try library.add($0) }
        )

        #expect(!entry.clientRunning)
        #expect(entry.app.name == "Where Winds Meet")
        #expect(entry.app.executableRelativePath == "launcher.exe")
        #expect(entry.app.folder.standardizedFileURL == gameDir.standardizedFileURL)
        #expect(entry.app.workingDirectory?.standardizedFileURL == gameDir.standardizedFileURL)
        #expect(entry.app.executableURL.standardizedFileURL == launcherURL.standardizedFileURL)
    }

    @Test func installationMonitorRecognizesAutoLaunchedClientOnExternalDrive() throws {
        var monitor = InstallationMonitor()
        let steam = WinePrefixProcess(pid: 10, executablePath: "/wine", commandLine: #"D:\Games\Steam\steam.exe -silent"#, winePrefix: "/pfx")
        let helper = WinePrefixProcess(pid: 11, executablePath: "/wine", commandLine: #"D:\Games\Steam\bin\cef\steamwebhelper.exe"#, winePrefix: "/pfx")
        for _ in 0..<4 { #expect(monitor.observe([steam, helper]) == nil) }
        let observed = monitor.observe([steam, helper])
        let phase = try #require(observed)
        let candidate = ExecutableCandidate(
            relativePath: "D:/Games/Steam/steam.exe",
            score: 120,
            machine: .x64,
            subsystem: .gui,
            fromStartMenuShortcut: true,
            shortcutName: "Steam",
            executableURL: URL(fileURLWithPath: "/Volumes/Games/Steam/steam.exe")
        )
        let result = try #require(try phase.resolve([candidate]))
        #expect(result.clientRunning)
        #expect(result.candidate == candidate)
    }
}
