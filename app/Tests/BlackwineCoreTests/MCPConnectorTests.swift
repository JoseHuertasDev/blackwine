// SPDX-License-Identifier: GPL-3.0-or-later

import BlackwineCore
import Foundation
import Testing

@Suite("Assistant setup")
struct MCPConnectorTests {
    @Test("A client reports its name independently of the selected setup tab")
    func identifyClient() {
        #expect(MCPConnector.Client(name: "codex-mcp-client") == .codex)
        #expect(MCPConnector.Client(name: "Claude Desktop") == .claude)
        #expect(MCPConnector.Client(name: "cursor-vscode") == .cursor)
        #expect(MCPConnector.Client(name: "unknown") == .other)
    }

    @Test("Codex TOML escapes a binary path without injecting another setting")
    func codexPath() throws {
        let path = "/Applications/Game \"Tools\"/BlackWine.app/Contents/MacOS/blackwine-mcp"
        let block = try MCPConnector.codexTOML(binary: path)
        #expect(MCPConnector.codexEntry(in: block) == .present)
        let line = try #require(block.split(separator: "\n").first(where: { $0.hasPrefix("command = ") }))
        #expect(try JSONDecoder().decode(String.self, from: Data(line.dropFirst("command = ".count).utf8)) == path)
        #expect(MCPConnector.codexEntry(in: "[mcp_servers.'blackwine']\nenabled = false") == .present)
        #expect(MCPConnector.codexEntry(in: "# [mcp_servers.blackwine]") == .unknown)
        #expect(MCPConnector.codexEntry(in: "[mcp_servers.another]") == .absent)
        #expect(MCPConnector.codexEntry(in: "[projects.'/dev/blackwine']") == .absent)
    }

    @Test("Cursor install links carry one stdio configuration without permission overrides")
    func cursorLink() throws {
        let path = "/Applications/A + B/BlackWine.app/Contents/MacOS/blackwine-mcp"
        let url = try #require(MCPConnector.cursorInstallURL(binary: path))
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(url.scheme == "cursor")
        #expect(url.host == "anysphere.cursor-deeplink")
        #expect(url.path == "/mcp/install")
        #expect(items.first { $0.name == "name" }?.value == "blackwine")
        let value = try #require(items.first { $0.name == "config" }?.value)
        let data = try #require(Data(base64Encoded: value))
        let config = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(config.keys) == ["command", "args"])
        #expect(config["command"] as? String == path)
        #expect(config["args"] as? [String] == [])
    }

    @Test("Existing and unreadable Cursor settings are left alone")
    func cursorSettings() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(MCPConnector.entry(at: url, parse: MCPConnector.cursorEntry) == .absent)
        let contents = #"{"mcpServers":{"blackwine":{"command":"custom"},"other":{}}}"#
        try contents.write(to: url, atomically: true, encoding: .utf8)
        #expect(MCPConnector.entry(at: url, parse: MCPConnector.cursorEntry) == .present)
        #expect(try String(contentsOf: url, encoding: .utf8) == contents)
        #expect(MCPConnector.cursorEntry(in: "{") == .unknown)
        #expect(MCPConnector.cursorEntry(in: #"{"mcpServers":{"other":{}}}"#) == .absent)
    }
}
