// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum MCPConnector {
    public enum Entry: Sendable { case absent, present, unknown }

    // Only report the presence of a section. Its path, permissions and enabled state may differ.
    public static func codexEntry(in text: String) -> Entry {
        let section = #"(?m)^\h*\[\h*["']?mcp_servers["']?\h*\.\h*["']?blackwine["']?\h*(?:\]|\.)"#
        if text.range(of: section, options: .regularExpression) != nil { return .present }
        let ambiguous = text.split(whereSeparator: \.isNewline).contains {
            $0.contains("mcp_servers") && $0.contains("blackwine")
        }
        return ambiguous ? .unknown : .absent
    }

    public static func cursorEntry(in text: String) -> Entry {
        guard let root = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            return .unknown
        }
        guard let servers = root["mcpServers"] else { return .absent }
        guard let entries = servers as? [String: Any] else { return .unknown }
        return entries["blackwine"] == nil ? .absent : .present
    }

    public static func entry(at file: URL, parse: (String) -> Entry) -> Entry {
        do {
            return parse(try String(contentsOf: file, encoding: .utf8))
        } catch CocoaError.fileReadNoSuchFile {
            return .absent
        } catch {
            return .unknown
        }
    }

    public static func codexCommand(binary: String) -> String {
        let path = binary.replacingOccurrences(of: "'", with: "'\\''")
        // The shell may use a different CODEX_HOME from the app. Recheck before adding.
        return "codex mcp get blackwine >/dev/null 2>&1 || codex mcp add blackwine -- '\(path)'"
    }

    public static func codexTOML(binary: String) throws -> String {
        // JSON string escapes also work in a TOML basic string, except escaped slashes.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let quoted = try encoder.encode(binary)
        return "[mcp_servers.blackwine]\ncommand = " + String(decoding: quoted, as: UTF8.self) + "\nargs = []\n"
    }

    public static func cursorInstallURL(binary: String) -> URL? {
        let config: [String: Any] = ["command": binary, "args": [String]()]
        guard let data = try? JSONSerialization.data(withJSONObject: config, options: [.withoutEscapingSlashes]),
              let value = data.base64EncodedString().addingPercentEncoding(withAllowedCharacters: .alphanumerics)
        else { return nil }
        return URL(string: "cursor://anysphere.cursor-deeplink/mcp/install?name=blackwine&config=\(value)")
    }

    public enum Client: String, Sendable {
        case claude, codex, cursor, other

        public init(name: String) {
            let name = name.lowercased()
            if name.contains("codex") { self = .codex }
            else if name.contains("cursor") { self = .cursor }
            else if name.contains("claude") { self = .claude }
            else { self = .other }
        }
    }

    public static let answered = Notification.Name("io.blackwine.mcp.answered")

    // UI feedback only. Client names are self-reported and never grant permissions.
    public static func reportReply(to client: Client?) {
        guard let client else { return }
        DistributedNotificationCenter.default().postNotificationName(
            answered, object: client.rawValue, userInfo: nil, deliverImmediately: true
        )
    }
}
