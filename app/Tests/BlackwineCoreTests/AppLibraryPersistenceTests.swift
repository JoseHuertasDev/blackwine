// SPDX-License-Identifier: GPL-3.0-or-later

@testable import BlackwineCore
import Foundation
import Testing

@Suite("AppLibrary persistence")
struct AppLibraryPersistenceTests {
    private func withLibrary(_ test: (AppLibrary, URL, WindowsApp) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bw-library-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            do { try FileManager.default.removeItem(at: root) }
            catch { Issue.record("Temporary library cleanup failed: \(error)") }
        }
        let url = root.appendingPathComponent("library.json")
        let app = WindowsApp(
            name: "Client", folder: root, executableRelativePath: "client.exe",
            prefixID: UUID(), dateAdded: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try test(AppLibrary(fileURL: url), url, app)
    }

    private func expectContents(_ expected: [WindowsApp], library: AppLibrary, url: URL) {
        #expect(library.apps == expected)
        #expect(AppLibrary(fileURL: url).apps == expected)
    }

    @Test func failedMutationsPreservePreviousStateAndAllowRetry() throws {
        try withLibrary { library, url, first in
            try library.add(first)
            let original = try Data(contentsOf: url)
            var second = first
            second.id = UUID()
            second.name = "Next"
            var edited = first
            edited.name = "Changed"

            // A directory at the JSON destination reliably blocks atomic replacement,
            // even when the test runner can write read-only files.
            let fm = FileManager.default
            let parked = url.deletingLastPathComponent().appendingPathComponent("original.json")
            try fm.moveItem(at: url, to: parked)
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
            #expect(throws: BlackwineError.self) { try library.add(second) }
            #expect(library.app(id: second.id) == nil)
            #expect(library.apps == [first])
            #expect(throws: BlackwineError.self) { try library.update(edited) }
            #expect(library.app(id: first.id) == first)
            #expect(throws: BlackwineError.self) { try library.remove(id: first.id) }
            #expect(library.apps == [first])

            try fm.removeItem(at: url)
            try fm.moveItem(at: parked, to: url)
            #expect(try Data(contentsOf: url) == original)
            expectContents([first], library: library, url: url)
            try library.add(second)
            expectContents([first, second], library: library, url: url)
        }
    }

    @Test func distinctIDsCanShareATargetAndOnlyMatchingEntryIsReplaced() throws {
        try withLibrary { library, url, first in
            var second = first
            second.id = UUID()
            second.prefixID = UUID()
            try library.add(first)
            try library.add(second)
            expectContents([first, second], library: library, url: url)

            var edited = first
            edited.name = "Renamed"
            edited.arguments = ["-silent"]
            try library.update(edited)
            expectContents([edited, second], library: library, url: url)
            try library.remove(id: first.id)
            try library.update(first) // Updating a missing ID must not reinsert it.
            expectContents([second], library: library, url: url)
        }
    }

    @Test func repeatedIDKeepsExistingLookupUpdateAndRemovalRules() throws {
        try withLibrary { library, url, first in
            var duplicate = first
            duplicate.name = "Second copy"
            try library.add(first)
            try library.add(duplicate)
            let reloaded = AppLibrary(fileURL: url)
            #expect(reloaded.app(id: first.id) == first)
            var edited = first
            edited.name = "Edited"
            try reloaded.update(edited)
            expectContents([edited, duplicate], library: reloaded, url: url)
            try reloaded.remove(id: first.id)
            expectContents([], library: reloaded, url: url)
        }
    }

    @Test func visibleEntriesUseIdentityAndKeepDistinctStoreGames() throws {
        try withLibrary { _, _, first in
            var second = first
            second.id = UUID()
            var stale = first
            stale.name = "Stale name"
            #expect(AppLibrary.visible(saved: [first], discovered: [stale, second, second]) == [first, second])
        }
    }

    @Test func sharedInstallationReusesSteamAndOpensExistingPortableGamesThere() throws {
        try withLibrary { _, _, game in
            let manager = PrefixManager(storageRoot: game.folder)
            let portable = try manager.createPrefix(name: "Portable", runtimeID: nil)
            let steam = try manager.createPrefix(name: "Steam", runtimeID: nil)
            let steamFolder = steam.driveC.appendingPathComponent("Program Files (x86)/Steam")
            try FileManager.default.createDirectory(at: steamFolder, withIntermediateDirectories: true)
            try Data().write(to: steamFolder.appendingPathComponent("steam.exe"))
            try Data().write(to: steam.path.appendingPathComponent("system.reg"))

            var external = game
            external.prefixID = portable.id
            let shared = try manager.sharedWindowsPrefix(runtimeID: nil)
            #expect(shared.id == steam.id)
            #expect(try manager.launchPrefix(for: external, runtimeID: nil) == shared)
            let reloaded = try PrefixManager(storageRoot: game.folder).sharedWindowsPrefix(runtimeID: nil)
            #expect(reloaded.id == shared.id)
            #expect(reloaded.sharedWindows == true)

            var installed = game
            installed.prefixID = portable.id
            installed.folder = portable.driveC
            #expect(try manager.launchPrefix(for: installed, runtimeID: nil) == portable)
        }
    }

    @Test func protectingSharedPortableAndOutsideEnvironments() throws {
        try withLibrary { _, _, game in
            let root = game.folder
            let prefix = WinePrefix(id: try #require(game.prefixID), name: "Test", path: root.appendingPathComponent("Prefixes/Test"))
            try FileManager.default.createDirectory(at: prefix.path, withIntermediateDirectories: true)
            func permitted(_ p: WinePrefix, others: [WindowsApp] = []) -> Bool {
                AppLibrary.canTrashEnvironment(of: game, prefix: p, root: root, entries: [game] + others)
            }
            #expect(permitted(prefix))
            var sibling = game
            sibling.id = UUID()
            #expect(!permitted(prefix, others: [sibling]))
            sibling.prefixID = UUID()
            sibling.folder = prefix.driveC
            #expect(!permitted(prefix, others: [sibling]))
            #expect(!permitted(WinePrefix(id: prefix.id, name: "Portable", path: prefix.path)))
            #expect(!permitted(WinePrefix(id: prefix.id, name: "External", path: root)))
            let symlink = root.appendingPathComponent("Prefixes/Alias")
            try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: prefix.path)
            #expect(!permitted(WinePrefix(id: prefix.id, name: "Alias", path: symlink)))
        }
    }

    @Test func shortcutNamesNeverClaimAnExistingBundleFromAnotherGame() throws {
        try withLibrary { _, _, first in
            let folder = first.folder
            let url = try MacAppShortcutGenerator.destination(for: first, directory: folder)
            let contents = url.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: ["BlackwineAppID": first.id.uuidString],
                                                          format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
            var second = first
            second.id = UUID()
            let alternate = try MacAppShortcutGenerator.destination(for: second, directory: folder)
            #expect(url != alternate)
            #expect(try MacAppShortcutGenerator.destination(for: first, directory: folder) == url)
            try FileManager.default.createDirectory(at: alternate, withIntermediateDirectories: false)
            #expect(throws: BlackwineError.self) {
                try MacAppShortcutGenerator.destination(for: second, directory: folder)
            }
        }
    }
}
