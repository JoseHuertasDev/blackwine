// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import BlackwineCore

final class StoreLibraryScannerTests: XCTestCase {
    private var tempRoot: URL!
    private let prefixID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("bw-store-scan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempRoot)
    }

    func testScanSteamFindsInstalledGamesAndFiltersRuntimes() throws {
        let fm = FileManager.default
        let steamRoot = tempRoot.appendingPathComponent("drive_c/Program Files (x86)/Steam", isDirectory: true)
        let steamApps = steamRoot.appendingPathComponent("steamapps", isDirectory: true)
        let common = steamApps.appendingPathComponent("common", isDirectory: true)
        let cache = steamRoot.appendingPathComponent("appcache/librarycache", isDirectory: true)
        try fm.createDirectory(at: common.appendingPathComponent("Hades"), withIntermediateDirectories: true)
        try fm.createDirectory(at: common.appendingPathComponent("Steamworks Shared"), withIntermediateDirectories: true)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data().write(to: steamRoot.appendingPathComponent("steam.exe"))
        try Data("art".utf8).write(to: cache.appendingPathComponent("1145360_library_600x900.jpg"))

        let hadesACF = """
        "AppState"
        {
            "appid"        "1145360"
            "name"         "Hades"
            "StateFlags"   "4"
            "installdir"   "Hades"
        }
        """
        let redistACF = """
        "AppState"
        {
            "appid"        "228980"
            "name"         "Steamworks Common Redistributables"
            "StateFlags"   "4"
            "installdir"   "Steamworks Shared"
        }
        """
        let pendingACF = """
        "AppState"
        {
            "appid"        "999999"
            "name"         "Pending Game"
            "StateFlags"   "2"
            "installdir"   "Hades"
        }
        """
        try hadesACF.write(to: steamApps.appendingPathComponent("appmanifest_1145360.acf"), atomically: true, encoding: .utf8)
        try redistACF.write(to: steamApps.appendingPathComponent("appmanifest_228980.acf"), atomically: true, encoding: .utf8)
        try pendingACF.write(to: steamApps.appendingPathComponent("appmanifest_999999.acf"), atomically: true, encoding: .utf8)

        let games = StoreLibraryScanner.scanSteam(prefixRoot: tempRoot, prefixID: prefixID)
        XCTAssertEqual(games.count, 1)
        XCTAssertEqual(games[0].store, .steam)
        XCTAssertEqual(games[0].name, "Hades")
        XCTAssertEqual(games[0].launchArguments, ["-silent", "-applaunch", "1145360"])
        XCTAssertEqual(games[0].artworkURL?.lastPathComponent, "1145360_library_600x900.jpg")
        XCTAssertEqual(games[0].stableUUID, games[0].asWindowsApp().id)
        XCTAssertEqual(games[0].asWindowsApp().detectedStore, .steam)
    }

    func testScanEpicFindsCompleteManifestAndSkipsIncomplete() throws {
        let fm = FileManager.default
        let manifests = tempRoot.appendingPathComponent("drive_c/ProgramData/Epic/EpicGamesLauncher/Data/Manifests", isDirectory: true)
        let gameDir = tempRoot.appendingPathComponent("drive_c/Program Files/Epic Games/RocketLeague", isDirectory: true)
        let launcherDir = tempRoot.appendingPathComponent("drive_c/Program Files (x86)/Epic Games/Launcher/Portal/Binaries/Win64", isDirectory: true)
        try fm.createDirectory(at: manifests, withIntermediateDirectories: true)
        try fm.createDirectory(at: gameDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: launcherDir, withIntermediateDirectories: true)
        try Data().write(to: launcherDir.appendingPathComponent("EpicGamesLauncher.exe"))

        let complete: [String: Any] = [
            "DisplayName": "Rocket League",
            "AppName": "Sugar",
            "CatalogNamespace": "9773aa1aa54f4f7b80e44bef04986cea",
            "CatalogItemId": "530145df28a24424923f5828cc9031a1",
            "InstallLocation": "C:\\Program Files\\Epic Games\\RocketLeague",
            "LaunchExecutable": "Binaries/Win64/RocketLeague.exe",
            "bIsIncompleteInstall": false,
        ]
        let incomplete: [String: Any] = [
            "DisplayName": "Half Download",
            "AppName": "Half",
            "InstallLocation": "C:\\Program Files\\Epic Games\\RocketLeague",
            "bIsIncompleteInstall": true,
        ]
        try JSONSerialization.data(withJSONObject: complete).write(to: manifests.appendingPathComponent("a.item"))
        try JSONSerialization.data(withJSONObject: incomplete).write(to: manifests.appendingPathComponent("b.item"))

        let games = StoreLibraryScanner.scanEpic(prefixRoot: tempRoot, prefixID: prefixID)
        XCTAssertEqual(games.count, 1)
        XCTAssertEqual(games[0].store, .epic)
        XCTAssertEqual(games[0].name, "Rocket League")
        XCTAssertTrue(games[0].launchArguments.first?.contains("com.epicgames.launcher://apps/") == true)
    }

    func testScanGOGEAAndUbisoft() throws {
        let fm = FileManager.default

        // GOG
        let gogDir = tempRoot.appendingPathComponent("drive_c/GOG Games/Witcher3", isDirectory: true)
        try fm.createDirectory(at: gogDir.appendingPathComponent("bin/x64"), withIntermediateDirectories: true)
        try Data().write(to: gogDir.appendingPathComponent("bin/x64/witcher3.exe"))
        let gogInfo: [String: Any] = [
            "gameId": "1207664643",
            "name": "The Witcher 3",
            "playTasks": [
                ["type": "FileTask", "isPrimary": true, "path": "bin\\x64\\witcher3.exe", "arguments": "-dx12"]
            ],
        ]
        try JSONSerialization.data(withJSONObject: gogInfo).write(to: gogDir.appendingPathComponent("goggame-1207664643.info"))

        // EA
        let eaDir = tempRoot.appendingPathComponent("drive_c/Program Files/EA Games/ItTakesTwo", isDirectory: true)
        try fm.createDirectory(at: eaDir.appendingPathComponent("__Installer"), withIntermediateDirectories: true)
        try Data().write(to: eaDir.appendingPathComponent("ItTakesTwo.exe"))
        let eaXML = """
        <DiPManifest>
          <gameTitles>
            <gameTitle locale="en_US">It Takes Two</gameTitle>
          </gameTitles>
          <runtime>
            <launcher>
              <filePath>ItTakesTwo.exe</filePath>
            </launcher>
          </runtime>
        </DiPManifest>
        """
        try eaXML.write(to: eaDir.appendingPathComponent("__Installer/installerdata.xml"), atomically: true, encoding: .utf8)

        // Ubisoft
        let ubiDir = tempRoot.appendingPathComponent("drive_c/Program Files (x86)/Ubisoft/Ubisoft Game Launcher/games/Rayman", isDirectory: true)
        try fm.createDirectory(at: ubiDir, withIntermediateDirectories: true)
        try Data(count: 1024).write(to: ubiDir.appendingPathComponent("Rayman.exe"))
        try Data(count: 2048).write(to: ubiDir.appendingPathComponent("unins000.exe"))

        let gogGames = StoreLibraryScanner.scanGOG(prefixRoot: tempRoot, prefixID: prefixID)
        XCTAssertEqual(gogGames.map(\.name), ["The Witcher 3"])
        XCTAssertEqual(gogGames.first?.launchArguments, ["-dx12"])

        let eaGames = StoreLibraryScanner.scanEA(prefixRoot: tempRoot, prefixID: prefixID)
        XCTAssertEqual(eaGames.map(\.name), ["It Takes Two"])

        let ubiGames = StoreLibraryScanner.scanUbisoft(prefixRoot: tempRoot, prefixID: prefixID)
        XCTAssertEqual(ubiGames.map(\.name), ["Rayman"])
        XCTAssertEqual(ubiGames.first?.launchExecutable.lastPathComponent, "Rayman.exe")
    }
}
