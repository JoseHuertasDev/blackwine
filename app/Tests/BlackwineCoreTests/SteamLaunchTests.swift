// SPDX-License-Identifier: GPL-3.0-or-later

@testable import BlackwineCore
import CoreGraphics
import Foundation
import Testing

@Suite("Steam launch from Library")
struct SteamLaunchTests {
    private var client: WindowsApp {
        WindowsApp(name: "Launcher", kind: .game, folder: URL(fileURLWithPath: "/fixture"),
                   executableRelativePath: #"Steam\STEAM.EXE"#)
    }

    @Test func onlyInteractiveSteamClientsWaitForWebHelper() {
        var app = client
        #expect(app.isSteamClient)
        for argument in ["-applaunch", "-AppLaunch 123", "steam://run/123", "-silent", "-shutdown", "-install"] {
            app.arguments = [argument]
            #expect(!app.isSteamClient)
        }
        app.arguments = []
        app.notes = "store:steam:123"
        #expect(!app.isSteamClient)
        app.notes = ""
        for image in ["SteamSetup.exe", "steamwebhelper.exe", "notsteam.exe", "other.exe"] {
            app.executableRelativePath = image
            #expect(!app.isSteamClient)
        }
    }

    private func window(width: CGFloat = 800, height: CGFloat = 600, layer: Int = 0,
                        alpha: Double = 1) -> [String: Any] {
        [kCGWindowNumber as String: NSNumber(value: 7), kCGWindowOwnerPID as String: NSNumber(value: 4),
         kCGWindowLayer as String: NSNumber(value: layer), kCGWindowAlpha as String: NSNumber(value: alpha),
         kCGWindowBounds as String: CGRect(x: 0, y: 0, width: width, height: height).dictionaryRepresentation]
    }

    @Test func ignoresUpdaterOtherPrefixesAndIncompleteMetadata() {
        func match(_ image: String, _ path: String) -> CGWindowID? {
            SteamWindow.match(window(), prefix: "/lab/steam") { pid in
                #expect(pid == 4)
                return WinePrefixProcess(pid: pid, executablePath: "/wine", commandLine: image, winePrefix: path)
            }
        }
        #expect(match(#""C:\Program Files\Steam\bin\cef\SteamWebHelper.exe" --type=renderer"#, "/lab/steam/") == 7)
        #expect(match("Steam.exe", "/lab/steam") == nil)
        #expect(match("SteamWebHelper.exe", "/other/steam") == nil)
        #expect(match("other.exe steamwebhelper.exe", "/lab/steam") == nil)
        #expect(SteamWindow.match(window(), prefix: "/lab/steam", inspect: { _ in nil }) == nil)
        for item in [[:], window(width: 100), window(height: 80), window(layer: 5), window(alpha: 0)] {
            let result = SteamWindow.match(item, prefix: "/lab/steam") { _ in
                Issue.record("Unexpected process inspection")
                return nil
            }
            #expect(result == nil)
        }
    }

    @Test func directLaunchIgnoresOtherProgramsInTheSamePrefix() {
        let process = WinePrefixProcess(pid: 4, executablePath: "/wine", commandLine: #""C:\Tools\Editor.exe""#, winePrefix: "/lab/apps")
        #expect(SteamWindow.match(window(), prefix: "/lab/apps", executable: "Editor.exe") { _ in process } == 7)
        #expect(SteamWindow.match(window(), prefix: "/lab/apps", executable: "Other.exe") { _ in process } == nil)
        #expect(SteamWindow.match(window(), prefix: "/lab/other", executable: "Editor.exe") { _ in process } == nil)
    }

    @Test func transientWindowDoesNotFinishStartup() {
        var check = SteamWindowCheck()
        #expect(check.observe(7, elapsed: .seconds(1)) == .waiting)
        #expect(check.observe(nil, elapsed: .seconds(14)) == .waiting)
        #expect(check.observe(7, elapsed: .seconds(15)) == .delayed)
        #expect(check.observe(9, elapsed: .seconds(29)) == .delayed)
        #expect(check.observe(9, elapsed: .seconds(30)) == nil)
    }

    @Test func timeoutDoesNotClaimAWindowOrAnExit() {
        var check = SteamWindowCheck()
        #expect(check.observe(nil, elapsed: .seconds(59)) == .delayed)
        #expect(check.observe(nil, elapsed: .seconds(60)) == .unconfirmed)
        var retry = SteamWindowCheck()
        #expect(retry.observe(3, elapsed: .zero) == .waiting)
        #expect(retry.observe(3, elapsed: .seconds(1)) == nil)
    }

    #if STEAM_LAB
    @Test func laboratoryHasNoExternalRuntimeFallbackOrSharedAppPaths() {
        let support = AppSettings.supportDirectory
        #expect(support.lastPathComponent == "io.blackwine.steam-lab")
        #expect(AppSettings.cachesDirectory.deletingLastPathComponent() == support)
        #expect(AppSettings.shortcutsDirectory.deletingLastPathComponent() == support)
        let custom = URL(fileURLWithPath: "/fixture/runtime")
        #expect(WineBackend(customRuntimeRoot: custom).candidateRoots().isEmpty)
        #expect(TelemetryClient.configuredEndpoint(environment: ["BLACKWINE_TELEMETRY_URL": "https://example.com"]) == nil)
    }

    #if BLACKWINE_QA
    @Test func packagedQAUsesStockWinePolicy() {
        var command = LaunchCommand(executable: URL(fileURLWithPath: "/fixture/wine"), arguments: [], environment: [:])
        SteamLabMode.direct.apply(to: &command, app: client, extraFiles: [])
        #expect(command.environment.isEmpty)
    }
    #else
    @Test func selectedModeOnlyAppliesToInteractiveSteam() {
        var app = client
        let file = URL(fileURLWithPath: "/fixture/data")
        for path in ["/fixture/wine", "/fixture/host"] {
            var command = LaunchCommand(executable: URL(fileURLWithPath: path), arguments: [], environment: ["KEEP": "1"])
            app.arguments = []
            for mode in [SteamLabMode.compatible, .direct, .angle] {
                mode.apply(to: &command, app: app, extraFiles: [])
                #expect(command.environment[SteamLabMode.key] == mode.rawValue)
            }
            SteamLabMode.angle.apply(to: &command, app: app, extraFiles: [file])
            #expect(command.environment[SteamLabMode.key] == "compatible")
            app.arguments = ["-applaunch", "123"]
            SteamLabMode.angle.apply(to: &command, app: app, extraFiles: [])
            #expect(command.environment == [SteamLabMode.key: "compatible", "KEEP": "1"])
        }
    }
    #endif
    #endif
}
