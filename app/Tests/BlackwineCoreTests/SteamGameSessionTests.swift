// SPDX-License-Identifier: GPL-3.0-or-later

@testable import BlackwineCore
import Foundation
import Testing

@Suite struct SteamGameSessionTests {
    typealias Identity = SteamGameTarget.ProcessIdentity
    let first = Identity(pid: 42, name: "demo.exe", path: "/Game/Demo.exe", birth: 10)
    let reused = Identity(pid: 42, name: "demo.exe", path: "/Game/Demo.exe", birth: 11)

    @Test func handoffIsNotEvidenceAndTimeoutDoesNotEnableReplay() {
        var game = SteamGameSession()
        game.observe([], elapsed: .seconds(2))
        #expect(game.phase == .opening)
        game.observe(nil, elapsed: .seconds(90))
        #expect(game.phase == .unconfirmed)
        game.requestedQuit(at: .seconds(91))
        #expect(game.phase == .unconfirmed)
    }

    @Test func shortGameStillNeedsTenSecondsOfConfirmedAbsence() {
        var game = SteamGameSession()
        game.observe([], elapsed: .seconds(3), steamReportedExit: true)
        game.observe(nil, elapsed: .seconds(13), steamReportedExit: true)
        #expect(game.phase == .opening)
        game.observe([], elapsed: .seconds(14), steamReportedExit: true)
        game.observe([], elapsed: .seconds(23), steamReportedExit: true)
        #expect(game.phase == .opening)
        game.observe([], elapsed: .seconds(24), steamReportedExit: true)
        #expect(game.phase == .ended)
    }

    @Test func stableIdentityRequiredBeforeQuitAndAcrossLauncherTransitions() {
        var game = SteamGameSession()
        game.observe([first], elapsed: .seconds(1))
        game.observe([reused], elapsed: .seconds(2))
        #expect(game.phase == .opening)
        game.observe([reused], elapsed: .seconds(3))
        #expect(game.phase == .running(reused))
        game.observe([], elapsed: .seconds(4))
        game.observe(nil, elapsed: .seconds(14))
        game.observe([], elapsed: .seconds(15))
        #expect(game.phase == .opening)
        game.observe([first, reused], elapsed: .seconds(16))
        #expect(game.phase == .ambiguous)
        game.requestedQuit(at: .seconds(17))
        #expect(game.phase == .ambiguous)
        game.observe([first], elapsed: .seconds(18))
        game.observe([first], elapsed: .seconds(19))
        game.requestedQuit(at: .seconds(20))
        #expect(game.phase == .stopping)
        game.observe([first], elapsed: .seconds(36))
        #expect(game.phase == .running(first))
        game.requestedQuit(at: .seconds(37))
        game.observe([], elapsed: .seconds(38))
        game.observe([], elapsed: .seconds(47))
        #expect(game.phase == .stopping)
        game.observe([], elapsed: .seconds(48))
        #expect(game.phase == .ended)
    }

    @Test func exactPrefixAndFullPathOrMatchingShippingBinaryOnly() {
        let target = SteamGameTarget(prefix: "/lab", executable: #"Z:\My Games\Demo.exe"#, installedFolder: nil)
        func process(_ command: String, _ prefix: String = "/lab", _ image: String = "/bin/wine") -> WinePrefixProcess {
            WinePrefixProcess(pid: 42, executablePath: image, commandLine: command, winePrefix: prefix)
        }
        #expect(target.matches(process(#""Z:\My Games\Demo.exe" -arg"#)))
        #expect(target.matches(process("/My Games/Demo/Binaries/Win64/Demo-Win64-Shipping.exe")))
        let launcher = Identity(pid: 10, name: "demo.exe", path: "/My Games/Demo.exe", birth: 1)
        let child = Identity(pid: 11, name: "demo-win64-shipping.exe",
                             path: "/My Games/Demo/Binaries/Win64/Demo-Win64-Shipping.exe", birth: 2)
        #expect(target.preferredCandidates([launcher, child]) == [child])
        #expect(target.preferredCandidates([launcher, launcher]).count == 2)
        #expect(!target.matches(process("/My Games/Demo.exe", "/other")))
        #expect(!target.matches(process("/My Games/Demo.exe", "/lab", "/bin/tool")))
        for path in ["Demo.exe", "/Other/Demo.exe", "/My Games/Demo/Binaries/Win64/Other-Win64-Shipping.exe",
                     "/My Games/steam.exe", "/My Games/Demo/../Demo.exe", "/My Games/steamwebhelper.exe"] {
            #expect(!target.matches(process(path)))
        }
        let folder = SteamGameTarget(prefix: "/lab", executable: nil, installedFolder: "C:/Games/Game")
        #expect(folder.matches(process("/lab/drive_c/Games/Game/Example.exe")))
        #expect(!folder.matches(process("C:/Games/GameTwo/Example.exe")))
        #expect(!folder.matches(process("C:/Games/Game/steamwebhelper.exe")))
    }

    @Test func signalAloneDoesNotImplyVoluntaryQuit() {
        func result(_ signal: Int32, requested: Bool, log: String = "") -> SessionOutcomeKind {
            CrashAnalyzer.analyze(logText: log, launchState: .terminatedBySignal(signal),
                                  stopWasRequested: requested).outcome
        }
        #expect(result(9, requested: false) == .crash)
        #expect(result(9, requested: true, log: "signal 9") == .cleanExit)
        #expect(result(15, requested: true) == .cleanExit)
        #expect(result(11, requested: true) == .crash)
        for code: Int32 in [137, 143] {
            #expect(CrashAnalyzer.analyze(logText: "", launchState: .exited(code: code),
                                          stopWasRequested: true, managedHost: true).outcome == .cleanExit)
            #expect(CrashAnalyzer.analyze(logText: "", launchState: .exited(code: code),
                                          stopWasRequested: true).outcome != .cleanExit)
            #expect(CrashAnalyzer.analyze(logText: "", launchState: .exited(code: code),
                                          managedHost: true).outcome != .cleanExit)
        }
        #expect(result(9, requested: true, log: "Unhandled page fault") == .crash)
        #expect(result(9, requested: true, log: "DXGI_ERROR_DEVICE_REMOVED") == .deviceLost)
    }

    @Test func intentBelongsToOneSessionAndCannotBeAddedAfterExit() throws {
        let command = LaunchCommand(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["2"], environment: [:])
        let session = LaunchSession(command: command)
        try session.start()
        #expect(session.requestStop())
        #expect(session.stop())
        _ = session.waitUntilExit(timeout: 4)
        #expect(session.stopWasRequested)
        let next = LaunchSession(command: LaunchCommand(executable: URL(fileURLWithPath: "/usr/bin/true"),
                                                       arguments: [], environment: [:]))
        try next.start()
        #expect(next.waitUntilExit(timeout: 3) == .exited(code: 0))
        #expect(!next.requestStop())
        #expect(!next.stopWasRequested)
    }

    @Test func activeStagesCanBeRenderedAgainAfterLanguageSwitch() {
        for stage in [InstallationStage.preparing, .components, .installing, .checking, .adding] {
            let en = stage.message(name: "Example", language: .en)
            let es = stage.message(name: "Example", language: .es)
            #expect(en != es && en.contains("Example") && es.contains("Example"))
        }
    }
}
