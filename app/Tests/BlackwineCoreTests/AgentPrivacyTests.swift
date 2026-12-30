// SPDX-License-Identifier: GPL-3.0-or-later

import BlackwineCore
import Foundation
import Testing

private final class PrivacyTestBundle {}

@Suite("Session annotations and agent output privacy")
struct AgentPrivacyTests {
    private struct History {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = WindowsApp(
            name: "Test Game",
            folder: URL(fileURLWithPath: LogRedactor.homePath).appendingPathComponent("Games"),
            executableRelativePath: "game.exe",
            arguments: ["--token", "private-marker-argument"],
            environment: ["GAME_API_KEY": "private-marker-app"]
        )
        var store: SessionStore { SessionStore(supportDirectory: directory) }

        func record(_ id: String, secondsAgo: Double) throws {
            let runtime = WineRuntime(source: .custom, root: directory, wineBinary: directory.appendingPathComponent("wine"))
            let command = LaunchCommand(
                executable: runtime.wineBinary,
                arguments: ["--token", "private-marker-\(id)"],
                environment: ["GAME_API_KEY": "private-marker-\(id)", "MULLION_LOG_LEVEL": "info"],
                notes: ["token=private-marker-note"]
            )
            let record = try store.beginSession(
                sessionID: id, origin: .cli, app: app, prefix: WinePrefix(name: "Windows", path: directory),
                runtime: runtime, command: command, logLevel: .standard, startedAt: Date().addingTimeInterval(-secondsAgo)
            )
            try Data("token=private-marker-log\n".utf8).write(to: URL(fileURLWithPath: record.paths.logPath))
            _ = try store.finishSession(sessionID: id, launchState: .exited(code: 0))
        }
    }

    @Test("Annotating latest resolves one actual session and handles an empty history")
    func annotateLatest() throws {
        let history = History()
        defer { try? FileManager.default.removeItem(at: history.directory) }
        let store = history.store
        #expect(throws: BlackwineError.self) {
            try store.annotate(sessionID: "latest", verdict: .works, note: "")
        }
        try history.record("first", secondsAgo: 20)
        try history.record("second", secondsAgo: 10)
        let result = try store.annotate(sessionID: "latest", verdict: .works, note: "Verified")
        #expect(result.sessionID == "second")
        #expect(try store.get(sessionID: "first").annotations.isEmpty)
        #expect(try store.get(sessionID: "second").annotations.first?.note == "Verified")
        #expect(!FileManager.default.fileExists(atPath: store.sessionDirectory(for: "latest").path))

        let diff = try store.diff(from: "first", to: "latest", redact: true)
        #expect(diff.argumentsChanged)
        #expect(diff.environmentChanged.first?.field == "GAME_API_KEY")
        #expect(diff.environmentChanged.first?.from == "<redacted>")
        #expect(diff.environmentChanged.first?.to == "<redacted>")
    }

    @Test("MCP redacts nested records, changes, annotations and memory even when a tool requests raw logs")
    func protectedMCPResults() throws {
        let history = History()
        defer { try? FileManager.default.removeItem(at: history.directory) }
        try history.record("first", secondsAgo: 20)
        try history.record("second", secondsAgo: 10)
        try AppLibrary(fileURL: history.directory.appendingPathComponent("library.json")).add(history.app)
        try MemoryStore(supportDirectory: history.directory).add(
            scope: "global", kind: "fact", title: "Test", body: "token=private-marker-memory"
        )
        let tools: [(String, [String: Any])] = [
            ("bw_sessions_get", ["redact": false]),
            ("bw_sessions_list", ["redact": false]),
            ("bw_logs_read", ["redact": false]),
            ("bw_sessions_diff", ["from_session_id": "first", "to_session_id": "latest"]),
            ("bw_sessions_annotate", ["session_id": "latest", "note": "token=private-marker-annotation"]),
            ("bw_memory_context", ["app": history.app.id.uuidString]),
            ("bw_memory_list", [:]),
        ]
        let bin = Bundle(for: PrivacyTestBundle.self).bundleURL.deletingLastPathComponent()
        let process = Process()
        process.executableURL = bin.appendingPathComponent("blackwine-mcp")
        process.arguments = ["--cli", bin.appendingPathComponent("blackwinectl").path, "--allow-writes"]
        var env = ProcessInfo.processInfo.environment
        env["BLACKWINE_DATA_DIR"] = history.directory.path
        env["BLACKWINE_MCP_NO_REDACT"] = nil
        process.environment = env
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        for (index, tool) in tools.enumerated() {
            let request: [String: Any] = [
                "jsonrpc": "2.0", "id": index, "method": "tools/call",
                "params": ["name": tool.0, "arguments": tool.1] as [String: Any],
            ]
            var line = try JSONSerialization.data(withJSONObject: request)
            line.append(0x0A)
            try input.fileHandleForWriting.write(contentsOf: line)
        }
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let replies = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
        #expect(replies.count == tools.count)
        for line in replies {
            let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            let result = try #require(object?["result"] as? [String: Any])
            #expect(result["isError"] as? Bool == false)
            let encoded = try JSONSerialization.data(withJSONObject: result, options: [.withoutEscapingSlashes])
            let text = String(decoding: encoded, as: UTF8.self)
            #expect(text.contains("<redacted>"))
            #expect(!text.contains("private-marker"))
            #expect(!text.contains(LogRedactor.homePath))
        }

        let saved = try history.store.get(sessionID: "second")
        #expect(saved.annotations.last?.note == "token=private-marker-annotation")
        #expect(saved.launch.environment["GAME_API_KEY"] == "private-marker-second")
    }
}
