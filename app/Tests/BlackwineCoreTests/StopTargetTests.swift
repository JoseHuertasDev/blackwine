// SPDX-License-Identifier: GPL-3.0-or-later

import BlackwineCore
import Foundation
import Testing

private final class StopTestBundle {}

@Suite("CLI stop targeting")
struct StopTargetTests {
    private func stop(_ target: [String], in directory: URL) throws -> Int32 {
        let bin = Bundle(for: StopTestBundle.self).bundleURL.deletingLastPathComponent()
        let cli = Process()
        cli.executableURL = bin.appendingPathComponent("blackwinectl")
        cli.arguments = ["stop"] + target + ["--json"]
        cli.environment = [
            "BLACKWINE_DATA_DIR": directory.path,
            "BLACKWINE_CACHE_DIR": directory.appendingPathComponent("cache").path,
        ]
        cli.standardOutput = FileHandle.nullDevice
        try cli.run()
        cli.waitUntilExit()
        return cli.terminationStatus
    }

    @Test("An explicit shared prefix cannot select the first isolated prefix")
    func missingSharedPrefix() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let isolated = try PrefixManager(storageRoot: dir).createPrefix(name: "Isolated", runtimeID: nil)
        #expect(try stop(["--prefix", "shared"], in: dir) != 0)
        #expect(try stop(["--prefix", "shared", "--prefix", isolated.id.uuidString], in: dir) != 0)
    }

    @Test("A stop requires a running session and the original process identity, even with --force")
    func verifySessionIdentity() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sleeper = Process()
        let executable = URL(fileURLWithPath: "/bin/sleep")
        sleeper.executableURL = executable
        sleeper.arguments = ["30"]
        try sleeper.run()
        defer {
            if sleeper.isRunning { sleeper.terminate() }
            sleeper.waitUntilExit()
        }

        let store = SessionStore(supportDirectory: dir)
        let app = WindowsApp(name: "Stop test", folder: dir, executableRelativePath: "test.exe")
        try AppLibrary(fileURL: dir.appendingPathComponent("library.json")).add(app)
        let prefix = WinePrefix(name: "Test", path: dir)
        let runtime = WineRuntime(source: .custom, root: dir, wineBinary: executable)
        let cmd = LaunchCommand(executable: executable, arguments: ["30"], environment: [:])
        let pid = sleeper.processIdentifier
        let ended = try store.beginSession(
            origin: .cli, app: app, prefix: prefix, runtime: runtime, command: cmd, logLevel: .standard, pid: pid
        )
        #expect(ended.verifiedRunningPID == pid)
        try store.finishSession(sessionID: ended.sessionID, launchState: .exited(code: 0))
        #expect(try stop([ended.sessionID, "--force"], in: dir) != 0)
        try #require(sleeper.isRunning)

        let live = try store.beginSession(
            origin: .cli, app: app, prefix: prefix, runtime: runtime, command: cmd, logLevel: .standard
        )
        store.updatePID(pid, for: live.sessionID)
        var stale = try store.get(sessionID: live.sessionID)
        try #require(stale.verifiedRunningPID == pid)
        let url = store.recordURL(for: live.sessionID)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // A different birth timestamp models PID reuse, while nil covers legacy records.
        for start: UInt64? in [1, nil] {
            stale.pidStartMicros = start
            try encoder.encode(stale).write(to: url, options: .atomic)
            #expect(try stop([live.sessionID, "--force"], in: dir) != 0)
            #expect(try stop(["--app", app.id.uuidString], in: dir) != 0)
            try #require(sleeper.isRunning)
            #expect(try store.get(sessionID: live.sessionID).stopRequested == false)
        }
        store.updatePID(pid, for: live.sessionID)
        #expect(try stop([live.sessionID], in: dir) == 0)
        #expect(!sleeper.isRunning)
        #expect(try store.get(sessionID: live.sessionID).stopRequested)
    }
}
