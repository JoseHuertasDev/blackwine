// SPDX-License-Identifier: GPL-3.0-or-later

@testable import BlackwineCore
import Foundation
import Testing

@Suite("External games launched by Steam")
struct SteamShortcutTests {
    private func number(_ key: String, _ value: UInt32) -> Data {
        var data = Data(("\u{02}" + key + "\0").utf8)
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        return data
    }

    private func string(_ key: String, _ value: String) -> Data {
        Data(("\u{01}" + key + "\0" + value + "\0").utf8)
    }

    private func record(id: UInt32 = 0x80000001, name: String = "Same title",
                        target: String = #"Z:\External Folder\Demo.exe"#, hidden: UInt32 = 0) -> Data {
        var row = number("AppID", id)
        row += string("AppName", name)
        row += string("exe", "\"\(target)\"")
        row += string("StartDir", #"Z:\External Folder"#)
        row += string("LaunchOptions", "-do-not-forward --arg with spaces")
        row += number("IsHidden", hidden)
        row += Data("\0tags\0".utf8) + string("0", "Favorites")
        row += string("AppName", "Nested") + number("appid", 9) + Data([8, 8])
        return row
    }

    private func vdf(_ records: [Data], outerEnd: Bool = true) -> Data {
        var file = Data("\0shortcuts\0".utf8)
        for (i, item) in records.enumerated() { file += Data("\0\(i)\0".utf8) + item }
        file.append(8)
        if outerEnd { file.append(8) }
        return file
    }

    private func fixture(_ records: [Data], _ body: (SteamLibrary, URL, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let prefix = WinePrefix(name: "Selected", path: root.appendingPathComponent("Prefixes/Selected"))
        let folder = prefix.driveC.appendingPathComponent("Program Files (x86)/Steam")
        let file = folder.appendingPathComponent("userdata/123/config/shortcuts.vdf")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try vdf(records).write(to: file)
        let app = WindowsApp(name: "Store", folder: folder, executableRelativePath: "Steam.exe", prefixID: prefix.id)
        try Data().write(to: app.executableURL)
        let source = try #require(SteamLibrary(client: app, prefix: prefix, storageRoot: root))
        #expect(source.shortcuts().issue == nil)
        try body(source, file, root)
    }

    @Test func trackingUsesTheValidatedTargetWithoutPersistingThePath() throws {
        try fixture([record()]) { source, file, _ in
            let shortcut = try #require(source.shortcuts().entries.first)
            let target = try #require(source.gameTarget(for: .shortcut(shortcut)))
            #expect(target.executable == #"Z:\External Folder\Demo.exe"#)
            let encoded = String(decoding: try JSONEncoder().encode(shortcut), as: UTF8.self)
            #expect(!encoded.contains("External Folder"))
            try vdf([record(target: #"Z:\Other\Demo.exe"#)]).write(to: file)
            #expect(source.gameTarget(for: .shortcut(shortcut)) == nil)
        }
    }

    @Test func matchesOnlyFullPathAndPreservesDifferentLaunchOptions() throws {
        try fixture([record(), record(id: 0x80000002, target: #"Z:\external folder\DEMO.exe"#),
                     record(id: 0x80000003, target: #"Z:\Other\Demo.exe"#)]) { source, _, _ in
            let hits = source.shortcuts(matching: URL(fileURLWithPath: "/External Folder/Demo.exe"))
            #expect(hits.entries.map(\.id) == [0x80000001, 0x80000002])
            #expect(source.shortcuts(matching: URL(fileURLWithPath: "/Missing/Demo.exe")).entries.isEmpty)
        }
    }

    @Test func readsBothTerminatorsAndRejectsPartialOrAmbiguousData() throws {
        let short = vdf([record()], outerEnd: false)
        for file in [short, short + Data([8])] {
            let parsed = try SteamShortcutFile.read(file)
            #expect(parsed.count == 1)
            #expect(parsed.first?.id == 0x80000001)
            #expect(parsed.first?.name == "Same title")
        }
        for n in 0..<short.count {
            #expect(throws: SteamShortcut.Issue.invalidFile) { try SteamShortcutFile.read(short.prefix(n)) }
        }
        for bad in [short + Data([9]), short + Data([8, 8]), vdf([record(), record(name: "Conflict")])] {
            #expect(throws: SteamShortcut.Issue.invalidFile) { try SteamShortcutFile.read(bad) }
        }
        let filtered = try SteamShortcutFile.read(vdf([record(hidden: 1), record(id: 15), record(id: 0)]))
        #expect(filtered.isEmpty)
    }

    @Test func keepsSeparateRoutesForEqualNamesAndCatalogNumbers() throws {
        try fixture([record(), record(id: 0x90000002, target: #"C:\Store\Demo.exe"#)]) { source, _, _ in
            let snapshot = try source.scan()
            let games = snapshot.library(owned: [0x80000001: "Same title"])
            #expect(games.count == 3)
            #expect(Set(games.map(\.gridID)).count == 3)
            #expect(games.filter { $0.shortcut != nil }.count == 2)
            #expect(games.first?.action == .install(0x80000001))
            #expect(snapshot.games.isEmpty)
            #expect(source.updatingInstalls(in: snapshot).library(owned: [:]).map(\.gridID)
                    == snapshot.shortcuts.entries.map(\.gameID))
        }
    }

    @Test func routesThroughTheClientWithTheStoredUnsignedIDAndNoTargetArguments() throws {
        try fixture([record()]) { source, file, _ in
            let before = try Data(contentsOf: file)
            let shortcut = try #require(source.shortcuts().entries.first)
            #expect(shortcut.executableName == "Demo.exe")
            #expect(shortcut.gameID == 9223372041183297536)
            let command = try source.command(for: .shortcut(shortcut)) { target in
                #expect(target.executableURL == source.client.executableURL)
                #expect(target.arguments == ["-silent", "--", "steam://rungameid/9223372041183297536"])
                return LaunchCommand(executable: URL(fileURLWithPath: "/fixture/wine"),
                                     arguments: ["-applaunch", "wrong"], environment: ["WINEPREFIX": source.prefix.path.path])
            }
            #expect(command.arguments == ["start", "/unix", source.client.executableURL.path,
                                          "-silent", "--", "steam://rungameid/9223372041183297536"])
            #expect(try Data(contentsOf: file) == before)
            #expect(!command.waitsForChildProcesses)
        }
    }

    @Test func neverFallsBackIfSteamReplacesRemovesOrChangesTheEntry() throws {
        try fixture([record()]) { source, file, _ in
            let shortcut = try #require(source.shortcuts().entries.first)
            for changed in [vdf([]), vdf([record(id: 0x80000002)]), vdf([record(target: #"D:\Moved\Demo.exe"#)]), Data([0])] {
                try changed.write(to: file)
                #expect(throws: SteamShortcut.Issue.self) {
                    try source.command(for: .shortcut(shortcut)) { _ in
                        Issue.record("A stale shortcut reached the launcher")
                        throw SteamShortcut.Issue.unavailable
                    }
                }
            }
        }
    }

    @Test func preventsCrossClientAndCrossAccountLaunches() throws {
        try fixture([record()]) { source, file, root in
            let shortcut = try #require(source.shortcuts().entries.first)
            var otherClient = source.client
            otherClient.id = UUID()
            let other = try #require(SteamLibrary(client: otherClient, prefix: source.prefix, storageRoot: root))
            #expect(throws: SteamShortcut.Issue.unavailable) { try other.validate(shortcut) }
            let second = source.root.appendingPathComponent("userdata/456/config/shortcuts.vdf")
            try FileManager.default.createDirectory(at: second.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: file, to: second)
            #expect(source.shortcuts().issue == .multipleUsers)
            #expect(throws: SteamShortcut.Issue.multipleUsers) { try source.validate(shortcut) }
            try FileManager.default.removeItem(at: file)
            #expect(throws: SteamShortcut.Issue.unavailable) { try source.validate(shortcut) }
            #expect(source.shortcuts().entries.count == 1)
        }
    }

    @Test func refusesLinksOutsideTheSteamInstallation() throws {
        try fixture([record()]) { source, file, root in
            let outside = root.appendingPathComponent("other.vdf")
            try FileManager.default.moveItem(at: file, to: outside)
            try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
            #expect(source.shortcuts().entries.isEmpty)
            #expect(source.shortcuts().issue == .invalidFile)
        }
    }

    @Test func convertsBothLocalAndExternalPaths() throws {
        try fixture([]) { source, file, _ in
            let original = try Data(contentsOf: file)
            #expect(source.windowsPath(for: source.drive.appendingPathComponent("My Games/Title.exe")) == #"C:\My Games\Title.exe"#)
            #expect(source.windowsPath(for: URL(fileURLWithPath: "/Volumes/Games/Title.exe")) == #"Z:\Volumes\Games\Title.exe"#)
            #expect(try Data(contentsOf: file) == original)
        }
    }

    @Test func perGamePreferencePersistsCanBeUndoneAndDoesNotPermitDirectLaunch() throws {
        try fixture([record()]) { source, _, root in
            let store = root.appendingPathComponent("library.json")
            let library = AppLibrary(fileURL: store)
            var game = WindowsApp(name: "Game", kind: .game, folder: root, executableRelativePath: "Game.exe",
                                  dateAdded: Date(timeIntervalSince1970: 1_700_000_000))
            let original = game
            try library.add(game)
            #expect(AppLibrary(fileURL: store).app(id: game.id)?.steamShortcut == nil)
            let link = try #require(source.shortcuts().entries.first)
            game.steamShortcut = link
            try library.update(game)
            let saved = try #require(AppLibrary(fileURL: store).app(id: game.id))
            #expect(saved == game)
            let persisted = try String(contentsOf: store, encoding: .utf8)
            #expect(!persisted.contains("do-not-forward") && !persisted.contains("External Folder"))
            let runtime = WineRuntime(source: .custom, root: root, wineBinary: root.appendingPathComponent("absent"))
            #expect(throws: SteamShortcut.Issue.unavailable) {
                try WineBackend().launchCommand(for: saved, prefix: source.prefix, runtime: runtime)
            }
            let shortcut = try #require(saved.steamShortcut)
            #expect(throws: SteamShortcut.Issue.extraFiles) {
                try shortcut.launchHeadless(library: library, prefixes: PrefixManager(storageRoot: root), backend: WineBackend(),
                                            runtime: runtime, logLevel: .standard, extraFiles: [store])
            }
            try library.update(original)
            #expect(AppLibrary(fileURL: store).app(id: game.id) == original)
        }
    }

    private func makeGame(_ source: SteamLibrary) throws -> URL {
        let exe = source.drive.appendingPathComponent("Games/Space Run.exe")
        try FileManager.default.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: exe)
        return exe
    }

    @Test func offlineRegistrationPreservesTagsAndBuildsSilentCommand() throws {
        try fixture([record(), record(id: 0x80000002, hidden: 1)]) { source, file, _ in
            let exe = try makeGame(source)
            let original = try Data(contentsOf: file)
            let link = try source.registerShortcut(name: "Space Run", executable: exe, idle: { true })
            let written = try Data(contentsOf: file)
            #expect(written.starts(with: original.dropLast(2)))
            #expect(link.id == 0xe87c1d52)
            #expect(source.shortcuts(matching: exe).entries == [link])
            #expect(source.shortcuts().entries.count == 2)
            let command = try source.command(for: .shortcut(link)) { _ in
                LaunchCommand(executable: URL(fileURLWithPath: "/fake/wine"), arguments: [],
                              environment: ["WINEPREFIX": source.prefix.path.path])
            }
            #expect(command.arguments == ["start", "/unix", source.client.executableURL.path,
                                          "-silent", "--", "steam://rungameid/\(link.gameID)"])
            #expect(throws: SteamLibrary.RegistrationError.duplicate) {
                try source.registerShortcut(name: "Another title", executable: exe, idle: { true })
            }
            #expect(try Data(contentsOf: file) == written)
        }
    }

    @Test func firstShortcutSupportsExternalPathWithoutCreatingAnAccount() throws {
        try fixture([]) { source, file, root in
            try FileManager.default.removeItem(at: file)
            let exe = root.appendingPathComponent("Árbol 2.exe")
            try Data().write(to: exe)
            let link = try source.registerShortcut(name: "Árbol 2", executable: exe, idle: { true })
            #expect(source.shortcuts(matching: exe).entries == [link])
            #expect(try SteamShortcutFile.read(Data(contentsOf: file)).first?.target.hasPrefix("Z:") == true)
        }
    }

    @Test func busyChangingOrAmbiguousLibraryRefusesWrite() throws {
        try fixture([record()]) { source, file, _ in
            let exe = try makeGame(source)
            let original = try Data(contentsOf: file)
            var checks = 0
            #expect(throws: SteamLibrary.RegistrationError.active) {
                try source.registerShortcut(name: "Space Run", executable: exe) {
                    checks += 1
                    return checks == 1
                }
            }
            #expect(try Data(contentsOf: file) == original)
            let changed = vdf([record(name: "Changed")])
            checks = 0
            #expect(throws: SteamLibrary.RegistrationError.changed) {
                try source.registerShortcut(name: "Space Run", executable: exe) {
                    checks += 1
                    if checks == 2 { try? changed.write(to: file) }
                    return true
                }
            }
            try FileManager.default.createDirectory(at: source.root.appendingPathComponent("userdata/456/config"),
                                                    withIntermediateDirectories: true)
            #expect(throws: SteamLibrary.RegistrationError.owner) {
                try source.registerShortcut(name: "Space Run", executable: exe, idle: { true })
            }
            #expect(try Data(contentsOf: file) == changed)
        }
    }

    @Test func malformedLinkedOrCollidingCatalogIsNeverOverwritten() throws {
        try fixture([record(id: 0xe87c1d52, hidden: 1)]) { source, file, root in
            let exe = try makeGame(source)
            for bytes in [try Data(contentsOf: file), Data([0, 1])] {
                try bytes.write(to: file)
                #expect(throws: SteamShortcut.Issue.invalidFile) {
                    try source.registerShortcut(name: "Space Run", executable: exe, idle: { true })
                }
                #expect(try Data(contentsOf: file) == bytes)
            }
            let other = root.appendingPathComponent("elsewhere")
            try FileManager.default.moveItem(at: file, to: other)
            try FileManager.default.createSymbolicLink(at: file, withDestinationURL: other)
            #expect(throws: SteamShortcut.Issue.invalidFile) {
                try source.registerShortcut(name: "Space Run", executable: exe, idle: { true })
            }
            #expect(try Data(contentsOf: other) == Data([0, 1]))
        }
    }
}
