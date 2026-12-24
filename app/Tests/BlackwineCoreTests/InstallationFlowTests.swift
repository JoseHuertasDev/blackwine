// SPDX-License-Identifier: GPL-3.0-or-later

@testable import BlackwineCore
import Foundation
import Testing

@Suite("Installation flow with isolated prefix and library")
struct InstallationFlowTests {
    private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bw-flow-\(UUID())")
        lazy var prefix = WinePrefix(name: "Test", path: root.appendingPathComponent("pfx"))
        lazy var libraryURL = root.appendingPathComponent("library.json")
        lazy var library = AppLibrary(fileURL: libraryURL)
        var stages: [InstallationStage] = []
        var ticks = 0
        var registrations = 0
        var iconRequests = 0

        init() throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        }

        func cleanUp() {
            do { try FileManager.default.removeItem(at: root) }
            catch { Issue.record("Temporary fixture cleanup failed: \(error)") }
        }

        func write(_ data: Data, _ path: String) throws {
            let url = prefix.driveC.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }

        // Only the PE headers read by PEInspector. No sections, code or entry point.
        func writeGUI(_ path: String = "Client/steam.exe") throws {
            var pe = Data(count: 512)
            pe[0] = 0x4d; pe[1] = 0x5a; pe[0x3c] = 0x80
            pe[0x80] = 0x50; pe[0x81] = 0x45
            pe[0x84] = 0x64; pe[0x85] = 0x86
            pe[0x94] = 0xf0; pe[0x96] = 0x22
            pe[0x98] = 0x0b; pe[0x99] = 0x02; pe[0xdc] = 2
            try write(pe, path)
        }

        func writeLink() throws {
            var link = Data(count: 76)
            link[0] = 76
            link[4..<20] = Data([1, 20, 2, 0, 0, 0, 0, 0, 192, 0, 0, 0, 0, 0, 0, 70])
            link[20] = 0x38 // RelativePath, WorkingDir, Arguments
            for field in ["steam.exe", #"C:\Client"#, #"-silent "two words""#] {
                link.append(contentsOf: [UInt8(field.utf8.count), 0])
                link.append(contentsOf: field.utf8)
            }
            try write(link, "users/Public/Desktop/Client QA.lnk")
        }

        func process(_ path: String, pid: Int32 = 42) -> WinePrefixProcess {
            WinePrefixProcess(pid: pid, executablePath: "/wine", commandLine: path, winePrefix: prefix.path.path)
        }

        func run(
            preferShortcut: Bool = true,
            setup: () throws -> LaunchState,
            advance: (Int) throws -> Void = { _ in },
            processes: (Int) -> [WinePrefixProcess]? = { _ in [] }
        ) async throws -> AppInstaller.InstalledEntry {
            try await AppInstaller.runInstallation(
                prefix: prefix, installer: root.appendingPathComponent("TestSetup.exe"),
                name: "Manual", preferShortcutName: preferShortcut, graphics: .init(), language: .es,
                setup: setup,
                tick: {
                    self.ticks += 1
                    guard self.ticks <= 20 else { throw CancellationError() }
                    try advance(self.ticks)
                },
                processes: { processes(self.ticks) },
                progress: { stage in
                    self.stages.append(stage)
                    #expect(self.registrations == 0)
                    let text = stage.message(name: "Manual", language: .es)
                    let state = InstallationSheetState(installed: nil, autoStartedID: nil,
                                                       installing: true, message: text)
                    #expect(state == .progress(text))
                },
                prepareIcon: { _ in self.iconRequests += 1 },
                register: { app in
                    self.registrations += 1
                    try self.library.add(app)
                }
            )
        }
    }

    @Test func persistentClientWaitsForLateLinkAndRegistersOnce() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let entry = try await f.run(
            setup: {
                try f.writeGUI()
                try f.write(Data([0]), "users/Public/Desktop/Client QA.lnk")
                return .exited(code: 0)
            },
            advance: { tick in
                if tick == 6 {
                    #expect(f.library.apps.isEmpty)
                    try f.writeLink()
                }
            },
            processes: { tick in
                let alreadyRunning = f.process(#"C:\Games\another-game.exe"#, pid: 41)
                guard tick > 0 else { return [alreadyRunning] }
                return [alreadyRunning, f.process(#""C:\Client\steam.exe" -silent"#),
                        f.process(#"C:\Client\bin\cef\steamwebhelper.exe"#, pid: 43)]
            }
        )
        #expect(f.ticks == 10)
        #expect(f.stages == [.installing, .checking, .adding])
        #expect(f.iconRequests == 1 && f.registrations == 1)
        let saved = AppLibrary(fileURL: f.libraryURL).apps
        #expect(saved.map(\.id) == [entry.app.id])
        let app = try #require(saved.first)
        #expect(app.prefixID == f.prefix.id)
        #expect(app.name == "Client QA")
        #expect(app.arguments == ["-silent", "two words"])
        #expect(app.workingDirectory?.path == f.prefix.driveC.appendingPathComponent("Client").path)
        #expect(app.executableURL.path == f.prefix.driveC.appendingPathComponent("Client/steam.exe").path)
        let state = InstallationSheetState(installed: app, autoStartedID: entry.autoStartedAppID,
                                           installing: false, message: nil)
        #expect(state == .ready(app, canOpen: false))
    }

    @Test func childBlocksEarlyLinkAndManualNameSurvives() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let entry = try await f.run(
            preferShortcut: false,
            setup: {
                try f.writeGUI()
                try f.writeLink()
                return .exited(code: 0)
            },
            advance: { tick in
                if tick == 9 {
                    #expect(f.stages == [.installing, .checking])
                    #expect(f.registrations == 0)
                }
            },
            processes: { (1...8).contains($0) ? [f.process(#"C:\windows\system32\msiexec.exe"#)] : [] }
        )
        #expect(f.ticks == 13)
        #expect(entry.app.name == "Manual")
        #expect(!entry.clientRunning)
        #expect(f.registrations == 1)
        let state = InstallationSheetState(installed: entry.app, autoStartedID: UUID(), installing: false, message: nil)
        #expect(state == .ready(entry.app, canOpen: true))
    }

    @Test func nonzeroExitOverridesCompleteFiles() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        do {
            _ = try await f.run(setup: {
                try f.writeGUI()
                try f.writeLink()
                return .exited(code: 37)
            })
            Issue.record("Unexpected success")
        } catch BlackwineError.installFailed(let detail) {
            #expect(detail.contains("37"))
        }
        #expect(f.stages == [.installing])
        #expect(f.ticks == 0 && f.iconRequests == 0 && f.registrations == 0)
        #expect(!FileManager.default.fileExists(atPath: f.libraryURL.path))
    }

    @Test func explicitExecutableNeverSubstitutesSibling() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        try f.writeGUI("Folder/Game.exe")
        try f.write(Data([0]), "Game.exe")
        let path = f.prefix.driveC.appendingPathComponent("Game.exe")
        #expect(AppInstaller.existingGamePaths(at: path).isEmpty)
        try f.writeGUI("Game.exe")
        #expect(AppInstaller.existingGamePaths(at: path) == ["Game.exe"])
    }

    @Test func preexistingTargetsAndInvalidNewFileCannotProduceSuccess() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        try f.writeGUI()
        try f.writeLink()
        do {
            _ = try await f.run(setup: {
                try f.write(Data([0]), "Incomplete.exe")
                return .exited(code: 0)
            })
            Issue.record("Unexpected success")
        } catch BlackwineError.installFailed { }
        #expect(f.stages == [.installing, .checking])
        #expect(f.registrations == 0 && f.iconRequests == 0)
    }

    @Test func registrationErrorIsPropagatedWithoutRetry() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        // A regular file cannot be the parent directory of the library JSON.
        let blocker = f.root.appendingPathComponent("blocked")
        try Data([1]).write(to: blocker)
        f.libraryURL = blocker.appendingPathComponent("library.json")
        do {
            _ = try await f.run(setup: {
                try f.writeGUI()
                return .exited(code: 0)
            })
            Issue.record("Unexpected success")
        } catch BlackwineError.persistenceFailed { }
        #expect(f.stages == [.installing, .checking, .adding])
        #expect(f.registrations == 1)
        #expect(!FileManager.default.fileExists(atPath: f.libraryURL.path))
        #expect(f.library.apps.isEmpty)
        #expect(AppLibrary(fileURL: f.libraryURL).apps.isEmpty)
    }

    @Test func launchFailureStopsBeforePollingOrRegistration() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        do {
            _ = try await f.run(setup: { throw BlackwineError.launchFailed("unavailable") })
            Issue.record("Unexpected success")
        } catch BlackwineError.launchFailed(let detail) {
            #expect(detail == "unavailable")
        }
        #expect(f.stages == [.installing])
        #expect(f.ticks == 0 && f.iconRequests == 0 && f.registrations == 0)
    }

    @Test func dismissingSuccessClearsOpenDecisionForNextEntry() {
        let previous = UUID()
        let dismissed = InstallationSheetState(installed: nil, autoStartedID: previous,
                                               installing: false, message: "Previous step")
        #expect(dismissed == .form)
        let preparing = InstallationSheetState(installed: nil, autoStartedID: previous,
                                               installing: true, message: nil)
        #expect(preparing == .progress(nil))
    }
}
