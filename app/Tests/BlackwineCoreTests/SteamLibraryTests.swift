// SPDX-License-Identifier: GPL-3.0-or-later

@testable import BlackwineCore
import Foundation
import JavaScriptCore
import Testing

@Suite("Native Steam library")
struct SteamLibraryTests {
    private func words(_ values: UInt32...) -> Data {
        var bytes = Data()
        for value in values {
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }
        return bytes
    }

    private func metadata(_ version: Int = 42, type: String = "Game", id: UInt32 = 7) -> Data {
        let keys = ["appinfo", "common", "name", "type"]
        let table = Data((keys.joined(separator: "\0") + "\0").utf8)
        func key(_ index: Int) -> Data {
            version == 40 ? Data((keys[index] + "\0").utf8) : words(UInt32(index))
        }
        var record = Data(repeating: 0, count: version == 42 ? 20 : 60)
        record += Data([0]) + key(0) + Data([0]) + key(1)
        record += Data([1]) + key(2) + Data("Test title\0".utf8)
        record += Data([1]) + key(3) + Data((type + "\0").utf8) + Data([8, 8, 8])
        let size = UInt32(record.count)
        switch version {
        case 40: return words(0x07564428, 1, id, size) + record + words(0)
        case 41:
            let entries = words(id, size) + record + words(0)
            return words(0x07564429, 1, UInt32(entries.count + 16), 0) + entries + words(4) + table
        default:
            let head = words(0x0756442a, 1, id % 256, 256, 1, 80, 4, UInt32(table.count), size, 0, 0)
            let index = words(id, 0, size, 64) + Data(repeating: 0, count: 64)
            return head + index + table + record
        }
    }

    private func fixture(_ body: (SteamLibrary, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let prefix = WinePrefix(name: "Test", path: root.appendingPathComponent("Prefixes/Test"))
        let path = prefix.driveC.appendingPathComponent("Program Files (x86)/Steam")
        try FileManager.default.createDirectory(at: path.appendingPathComponent("appcache/appinfo"), withIntermediateDirectories: true)
        try Data().write(to: path.appendingPathComponent("Steam.exe"))
        let client = WindowsApp(name: "Steam", folder: path, executableRelativePath: "Steam.exe", prefixID: prefix.id)
        let source = try #require(SteamLibrary(client: client, prefix: prefix, storageRoot: root))
        try body(source, root)
    }

    private func manifest(_ source: SteamLibrary, flags: Int, id: UInt32 = 7, folder: String = "Test") throws {
        let location = source.root.appendingPathComponent("steamapps")
        try FileManager.default.createDirectory(at: location.appendingPathComponent("common/Test"), withIntermediateDirectories: true)
        let acf = #""AppState" { "appid" "\#(id)" "name" "Installed" "StateFlags" "\#(flags)" "installdir" "\#(folder)" "BytesDownloaded" "25" "BytesToDownload" "100" }"#
        try Data(acf.utf8).write(to: location.appendingPathComponent("appmanifest_\(id).acf"))
    }

    @Test func onlyInstalledManifestCanSupplyAGameFolder() throws {
        try fixture { source, _ in
            try manifest(source, flags: 256)
            #expect(source.gameTarget(for: .play(7)) == nil)
            try manifest(source, flags: 4)
            let target = try #require(source.gameTarget(for: .play(7)))
            #expect(target.installedFolder?.hasSuffix(#"\steamapps\common\Test"#) == true)
            #expect(source.gameTarget(for: .install(7)) == nil)
            #expect(source.gameTarget(for: .play(8)) == nil)
        }
    }

    @Test func formatsAndCorruptionAreIsolated() {
        for version in 40...42 {
            let file = metadata(version)
            var index = SteamAppIndex()
            index.read(file, wanted: [9])
            #expect(index.entries.isEmpty)
            index.read(file, wanted: [7])
            #expect(!index.incomplete)
            #expect(index.entries[7]?.name == "Test title")
            #expect(index.entries[7]?.isGame == true)
        }
        let file = metadata()
        for size in 0..<file.count {
            var index = SteamAppIndex()
            index.read(file.prefix(size), wanted: [7])
            #expect(index.incomplete && index.entries.isEmpty)
        }
        for offset in [12, 16, 20, 24, 28, 32, 48, 52, 56] {
            var damaged = file
            damaged.replaceSubrange(offset..<(offset + 4), with: words(.max))
            var index = SteamAppIndex()
            index.read(damaged, wanted: [7])
            #expect(index.incomplete && index.entries.isEmpty)
            index.read(file, wanted: [7])
            #expect(index.entries[7]?.name == "Test title")
        }
    }

    @Test func cacheIsNotOwnershipAndToolStaysHiddenAfterRefresh() throws {
        try fixture { source, _ in
            let cache = source.root.appendingPathComponent("appcache")
            let art = cache.appendingPathComponent("librarycache/7/" + String(repeating: "b", count: 40))
            try FileManager.default.createDirectory(at: art, withIntermediateDirectories: true)
            let cover = art.appendingPathComponent("library_600x900.jpg")
            try Data([1]).write(to: cover)
            try metadata().write(to: cache.appendingPathComponent("appinfo/appinfo_07.vdf"))
            try metadata(type: "Tool", id: 8).write(to: cache.appendingPathComponent("appinfo/appinfo_08.vdf"))
            try manifest(source, flags: 4, id: 8)
            let snapshot = try source.scan()
            #expect(!snapshot.incomplete)
            #expect(snapshot.games.map(\.id) == [7])
            #expect(snapshot.library(owned: [:]).isEmpty)
            #expect(source.updatingInstalls(in: snapshot).library(owned: [:]).isEmpty)
            let games = snapshot.library(owned: [7: "Game 10", 9: "Game 2"])
            #expect(games.map(\.id) == [9, 7])
            #expect(games.map(\.action) == [.install(9), .install(7)])
            let resolved = try #require(source.cover(for: games[1]))
            let actual = resolved.resolvingSymlinksInPath().path
            let expected = cover.resolvingSymlinksInPath().path
            #expect(actual == expected)
            #expect(try Data(contentsOf: resolved) == Data([1]))
        }
    }

    @Test func downloadInstallAndRemovalDoNotDuplicateGames() throws {
        try fixture { source, _ in
            let initial = try source.scan()
            try manifest(source, flags: 1048576)
            let pending = source.updatingInstalls(in: initial)
            #expect(pending.games.map(\.status) == [.downloading(0.25)])
            #expect(pending.games.map(\.action) == [.downloads])
            try manifest(source, flags: 4)
            let ready = source.updatingInstalls(in: pending)
            #expect(ready.library(owned: [:]).map(\.action) == [.play(7)])
            #expect(ready.library(owned: [7: "Online"]).map(\.name) == ["Online"])
            try manifest(source, flags: 1)
            let removed = source.updatingInstalls(in: ready)
            #expect(removed.library(owned: [:]).isEmpty)
            #expect(removed.library(owned: [7: "Online"]).map(\.action) == [.install(7)])
        }
    }

    @Test func prefixBoundariesAndBrokenManifest() throws {
        try fixture { source, root in
            var client = source.client
            client.prefixID = UUID()
            #expect(SteamLibrary(client: client, prefix: source.prefix, storageRoot: root) == nil)
            #expect(SteamLibrary(client: source.client, prefix: source.prefix, storageRoot: root.appendingPathComponent("other")) == nil)
            try manifest(source, flags: 4, folder: "..")
            try manifest(source, flags: 4, id: 228980)
            let cache = source.root.appendingPathComponent("appcache")
            try FileManager.default.createSymbolicLink(at: cache.appendingPathComponent("librarycache"), withDestinationURL: root)
            try Data([1]).write(to: root.appendingPathComponent("7_library_600x900.jpg"))
            let snapshot = try source.scan()
            #expect(snapshot.games.isEmpty)
            let game = SteamLibrary.Game(id: 7, name: "External", status: .available,
                                         artwork: cache.appendingPathComponent("librarycache/7"))
            #expect(source.cover(for: game) == nil)
        }
    }

    @Test func gameEventsRequireFreshMatchingPairsAndWaitForTheLastProcess() throws {
        try fixture { source, _ in
            let logs = source.root.appendingPathComponent("logs")
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
            let file = logs.appendingPathComponent("gameprocess_log.txt")
            let start = "[2026-12-20 12:45:41] AppID 7 adding PID 1180 as a tracked process\r\n"
            let end = "[2026-12-20 12:46:27] AppID 7 no longer tracking PID 1180, exit code 0\r\n"
            try Data((start + end).utf8).write(to: file)
            var all = SteamGameEvents(source: source, action: .showClient)
            var game = SteamGameEvents(source: source, action: .play(7))
            let output = try FileHandle(forWritingTo: file)
            defer { try? output.close() }
            try output.seekToEnd()
            try output.write(contentsOf: Data(end.utf8))
            #expect(all.finished() == false)
            try output.write(contentsOf: Data((start + start.replacingOccurrences(of: "AppID 7", with: "AppID 8")).utf8))
            try output.write(contentsOf: Data(end.utf8.dropLast()))
            #expect(game.finished() == false)
            try output.write(contentsOf: Data([10]))
            #expect(game.finished() == true)
            #expect(all.finished() == false)
            try output.write(contentsOf: Data(end.replacingOccurrences(of: "AppID 7", with: "AppID 8").utf8))
            #expect(all.finished() == true)
            try output.write(contentsOf: Data(start.utf8))
            #expect(all.finished() == false)
        }
    }

    @Test func shutdownRequiresOnlyTheRegisteredClientAndItsHelpers() throws {
        try fixture { source, _ in
            func process(_ name: String, prefix: String? = nil) -> WinePrefixProcess {
                WinePrefixProcess(pid: 22, executablePath: "/bin/wine", commandLine: name,
                                  winePrefix: prefix ?? source.prefix.path.path)
            }
            let path = #"C:\Program Files (x86)\Steam\steam.exe"#
            let client = process(path)
            let helpers = [process("start.exe"), process(#"C:\windows\system32\start.exe"#),
                           process(#"C:\windows\system32\explorer.exe"#),
                           process(#"C:\Program Files (x86)\Steam\bin\cef\steamwebhelper.exe"#)]
            #expect(source.idleClient(in: helpers) == nil)
            #expect(source.idleClient(in: helpers + [client]) == client)
            #expect(source.idleClient(in: [process(path, prefix: "/other")]) == nil)
            #expect(source.idleClient(in: [process(#"C:\Elsewhere\steam.exe"#)]) == nil)
            for other in [client, process(#"Z:\Games\Game.exe"#), process(#"C:\Games\start.exe"#),
                          process(#"C:\Games\steamwebhelper.exe"#), process("unknown")] {
                #expect(source.idleClient(in: helpers + [client, other]) == nil)
            }
        }
    }

    @Test func requestsOnlyReachTheSelectedClient() throws {
        try fixture { source, _ in
            let actions: [(SteamLibrary.Action, [String])] = [
                (.install(7), ["steam://install/7"]), (.play(7), ["-silent", "-applaunch", "7"]),
                (.downloads, ["steam://open/downloads"]), (.showClient, ["steam://open/games"]),
                (.shutdown, ["-shutdown"])
            ]
            for (action, arguments) in actions {
                let command = try source.command(for: action) { target in
                    #expect(target.arguments == arguments)
                    #expect(target.workingDirectory == source.root)
                    return LaunchCommand(executable: URL(fileURLWithPath: "/fake/wine"), arguments: ["start", "/wait"],
                                         environment: ["WINEPREFIX": source.prefix.path.path], waitsForChildProcesses: true)
                }
                #expect(!command.waitsForChildProcesses)
                #expect(command.arguments == ["start", "/unix", source.client.executableURL.path] + arguments)
                #expect(source.client.arguments.isEmpty)
            }
            for action in [SteamLibrary.Action.play(0), .install(0), .showClient] {
                #expect(throws: (any Error).self) {
                    try source.command(for: action) { _ in
                        #expect(action == .showClient)
                        return LaunchCommand(executable: URL(fileURLWithPath: "/fake/wine"), arguments: [],
                                             environment: ["WINEPREFIX": "/other"])
                    }
                }
            }
        }
    }

    @Test func handoffPreservesExitCodeAndLaunchErrors() async throws {
        let stub = LaunchCommand(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "exit 19"])
        let exit = try await SteamLibrary.send(stub)
        #expect(exit == .exited(code: 19))
        await #expect(throws: (any Error).self) {
            try await SteamLibrary.send(LaunchCommand(executable: URL(fileURLWithPath: "/no/such/wine"), arguments: []))
        }
    }

    @Test func importedListSurvivesReloadWithoutRegisteringGamesAsApps() throws {
        try fixture { source, root in
            let store = JSONFileStore<[UInt32: String]>(fileURL: root.appendingPathComponent("SteamLibrary/list.json"))
            let saved = try #require(SteamCommunity.validated(["7": "Árbol", "8": "Beta"]))
            try store.save(saved)
            try manifest(source, flags: 4)
            let reopened = try source.scan().library(owned: store.load(default: [:]))
            #expect(reopened.map(\.action) == [.play(7), .install(8)])
            #expect(reopened.map(\.name) == ["Árbol", "Beta"])
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("library.json").path))
        }
    }

    @Test func sendsUnmodifiedArgumentsToADisposableReceiver() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let prefix = WinePrefix(name: "Receiver", path: root.appendingPathComponent("Prefixes/Lab A"))
        let path = prefix.driveC.appendingPathComponent("Program Files (x86)/Steam")
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let client = WindowsApp(name: "Steam", folder: path, executableRelativePath: "Steam.exe", prefixID: prefix.id)
        try Data().write(to: client.executableURL)
        let source = try #require(SteamLibrary(client: client, prefix: prefix, storageRoot: root))
        let receiver = root.appendingPathComponent("receiver")
        try Data("#!/bin/sh\nprintf '%s\\n' \"$WINEPREFIX\" \"$@\" > received\n".utf8).write(to: receiver)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: receiver.path)
        for action in [SteamLibrary.Action.install(123), .play(123)] {
            let command = try source.command(for: action) { target in
                LaunchCommand(executable: receiver, arguments: [], environment: ["WINEPREFIX": prefix.path.path],
                              workingDirectory: target.workingDirectory)
            }
            let result = try await SteamLibrary.send(command)
            #expect(result == .exited(code: 0))
            let lines = try String(contentsOf: path.appendingPathComponent("received"), encoding: .utf8)
                .split(separator: "\n").map(String.init)
            #expect(lines == [prefix.path.path, "start", "/unix", client.executableURL.path] + action.arguments)
        }
    }

    @Test func restrictsNavigationAndInvalidResults() throws {
        #expect(SteamCommunity.isGamesPage(SteamCommunity.gamesURL))
        for address in ["http://steamcommunity.com/my/games", "https://steamcommunity.com.example.org/my/games",
                        "https://someone@steamcommunity.com/my/games", "https://steamcommunity.com:8443/my/games",
                        "steam://install/7", "file:///tmp/games"] {
            #expect(!SteamCommunity.allowsNavigation(try #require(URL(string: address))))
        }
        #expect(!SteamCommunity.isGamesPage(try #require(URL(string: "https://steamcommunity.com/login/home/"))))
        #expect(!SteamCommunity.isGamesPage(try #require(URL(string: "https://steamcommunity.com/id/qa/games/?tab=recent"))))
        #expect(SteamCommunity.isGamesPage(try #require(URL(string: "https://steamcommunity.com/profiles/42/games/?tab=all"))))
        #expect(SteamCommunity.validated(["7": " Test "]) == [7: "Test"])
        for rows in [[:], ["0": "Zero"], ["-1": "Bad"], ["01": "Alias"], ["7": " "], ["7": "Bad\nTitle"]] {
            #expect(SteamCommunity.validated(rows) == nil)
        }
    }

    @Test func readsSteamGameDataOnlyOnTheGameList() throws {
        let js = try #require(JSContext())
        func read() -> [String: String]? {
            js.evaluateScript(SteamCommunity.readGames)?.toDictionary() as? [String: String]
        }
        js.evaluateScript("""
          var location = {origin:'https://steamcommunity.com',pathname:'/my/games/',search:'?tab=all'};
          var document = {getElementById: () => ({getAttribute: () => JSON.stringify({
            rgGames:[{appid:7,name:'Alpha'},{appid:7,name:'Alpha'},{appid:9,name:'Beta'}]})})};
          var window = {};
          """)
        #expect(read() == ["7": "Alpha", "9": "Beta"])
        js.evaluateScript("location.search='?tab=recent';")
        #expect(read() == nil)
        js.evaluateScript("location.search='?tab=all';")
        js.evaluateScript("location.pathname='/login/';")
        #expect(read() == nil)
        js.evaluateScript("""
          location.pathname='/profiles/123/games'; document.getElementById=()=>null;
          window.SSR={loaderData:{games:JSON.stringify({games:[{app_id:8,app_name:'One'}]})},
            renderContext:{queryData:JSON.stringify({queries:[
              {queryKey:['owned_games'],state:{data:{games:[{appid:9,name:'Two'}]}}},
              {queryKey:['recommended'],state:{data:{games:[{appid:10,name:'Other'}]}}}
            ]})}};
          """)
        #expect(read() == ["8": "One", "9": "Two"])
        js.evaluateScript("window.SSR={};")
        #expect(read() == nil)
        #expect(js.exception == nil)
    }
}
