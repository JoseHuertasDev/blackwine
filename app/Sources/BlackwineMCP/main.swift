// SPDX-License-Identifier: GPL-3.0-or-later

import BlackwineCore
import Foundation

/// Pure-Swift stdio JSON-RPC 2.0 MCP server acting as a thin 1:1 proxy to `blackwinectl --json`.
/// Zero external package dependencies so BlackWine stays 100% offline / clean-room buildable.
@main
struct BlackwineMCPServer {
    static func main() {
        let rawArgs = Array(CommandLine.arguments.dropFirst())
        if rawArgs.contains("--help") || rawArgs.contains("-h") {
            let msg = """
            blackwine-mcp: Thin stdio MCP proxy over blackwinectl --json

            Options:
              --cli <path>       Explicit path to blackwinectl binary
              --allow-writes     Allow write and execution tools (overrides BlackWine Settings)
              --read-only        Force read-only mode (overrides BlackWine Settings)
              --no-redact        Disable path/user redaction in proxied session/log outputs
            """
            FileHandle.standardOutput.write(Data((msg + "\n").utf8))
            exit(0)
        }

        var explicitCLI: String?
        var allowWritesOverride: Bool?
        var redactOverride: Bool?
        var idx = 0
        while idx < rawArgs.count {
            switch rawArgs[idx] {
            case "--cli" where idx + 1 < rawArgs.count:
                explicitCLI = rawArgs[idx + 1]
                idx += 2
            case "--allow-writes":
                allowWritesOverride = true
                idx += 1
            case "--read-only":
                allowWritesOverride = false
                idx += 1
            case "--no-redact":
                redactOverride = false
                idx += 1
            default:
                idx += 1
            }
        }

        guard let cliURL = CLIProxy.resolveCLI(explicitPath: explicitCLI) else {
            FileHandle.standardError.write(Data("error: could not locate blackwinectl binary.\n".utf8))
            exit(1)
        }

        let config = ProxyConfig(
            cliURL: cliURL,
            allowWritesOverride: allowWritesOverride,
            redactLogsOverride: redactOverride
        )

        serveStdio(config: config)
    }

    private static func serveStdio(config: ProxyConfig) {
        let stdin = FileHandle.standardInput
        var buffer = Data()

        while true {
            let chunk = stdin.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)

            while let newlineIndex = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer[..<newlineIndex]
                buffer.removeSubrange(...newlineIndex)
                let trimmed = lineData.filter { $0 != 0x0D }
                guard !trimmed.isEmpty else { continue }
                handleLine(Data(trimmed), config: config)
            }
        }
        if !buffer.isEmpty {
            handleLine(buffer, config: config)
        }
    }

    private static func handleLine(_ data: Data, config: ProxyConfig) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            sendError(id: NSNull(), code: -32700, message: "Parse error: invalid JSON")
            return
        }

        let id = object["id"]
        guard let method = object["method"] as? String else {
            if let id {
                sendError(id: id, code: -32600, message: "Invalid Request: missing method")
            }
            return
        }

        // JSON-RPC notifications have no `id` and expect no response.
        if id == nil {
            return
        }
        let reqID = id!
        let params = (object["params"] as? [String: Any]) ?? [:]

        switch method {
        case "initialize":
            let clientVersion = (params["protocolVersion"] as? String) ?? "2025-03-26"
            let result: [String: Any] = [
                "protocolVersion": clientVersion,
                "capabilities": [
                    "tools": ["listChanged": false],
                    "resources": ["subscribe": false, "listChanged": false],
                ],
                "serverInfo": [
                    "name": "blackwine-mcp",
                    "version": "1.0.0",
                ],
                "instructions": MCPRegistry.serverInstructions,
            ]
            sendResult(id: reqID, result: result)

        case "ping":
            sendResult(id: reqID, result: [:])

        case "resources/list":
            let items: [[String: Any]] = MCPRegistry.resources.map { r in
                [
                    "uri": r.uri,
                    "name": r.name,
                    "description": r.description,
                    "mimeType": "application/json",
                ]
            }
            sendResult(id: reqID, result: ["resources": items])

        case "resources/read":
            guard let uri = params["uri"] as? String else {
                sendError(id: reqID, code: -32602, message: "Missing resource uri")
                return
            }
            guard let spec = MCPRegistry.resources.first(where: { $0.uri == uri }) else {
                sendError(id: reqID, code: -32002, message: "Resource not found: \(uri)")
                return
            }
            let proxy = CLIProxy.run(config: config, arguments: spec.cliArgs(config))
            sendResult(id: reqID, result: [
                "contents": [
                    [
                        "uri": uri,
                        "mimeType": "application/json",
                        "text": proxy.output,
                    ]
                ]
            ])

        case "tools/list":
            let items: [[String: Any]] = MCPRegistry.tools.map { t in
                [
                    "name": t.name,
                    "description": t.description,
                    "inputSchema": t.inputSchema,
                    "annotations": [
                        "readOnlyHint": !t.isWrite,
                        "destructiveHint": t.isDestructive,
                        "idempotentHint": t.isIdempotent,
                        "openWorldHint": false,
                    ],
                ]
            }
            sendResult(id: reqID, result: ["tools": items])

        case "tools/call":
            guard let name = params["name"] as? String else {
                sendError(id: reqID, code: -32602, message: "Missing tool name")
                return
            }
            guard let spec = MCPRegistry.tools.first(where: { $0.name == name }) else {
                sendError(id: reqID, code: -32602, message: "Unknown tool: \(name)")
                return
            }

            if spec.isWrite && !config.allowWrites {
                sendToolResult(
                    id: reqID,
                    text: "Write/execution tools are disabled in BlackWine Desktop MCP (read-only mode). Enable 'Allow Desktop MCP agents to run and modify apps' in BlackWine Settings -> AI Agents & CLI, or start blackwine-mcp with --allow-writes.",
                    isError: true
                )
                return
            }

            let toolArgs = (params["arguments"] as? [String: Any]) ?? [:]
            // Validate no unknown keys were passed.
            if let props = spec.inputSchema["properties"] as? [String: Any] {
                let allowed = Set(props.keys)
                let extra = Set(toolArgs.keys).subtracting(allowed)
                if !extra.isEmpty {
                    sendToolResult(
                        id: reqID,
                        text: "Unknown parameter(s) for \(name): \(extra.sorted().joined(separator: ", "))",
                        isError: true
                    )
                    return
                }
            }

            let cliArgs: [String]
            do {
                cliArgs = try spec.buildArgs(toolArgs, config)
            } catch {
                sendToolResult(id: reqID, text: error.localizedDescription, isError: true)
                return
            }

            let proxy = CLIProxy.run(config: config, arguments: cliArgs)
            sendToolResult(id: reqID, text: proxy.output, isError: proxy.isError)

        case "prompts/list":
            sendResult(id: reqID, result: ["prompts": [] as [Any]])

        default:
            sendError(id: reqID, code: -32601, message: "Method not found: \(method)")
        }
    }

    private static func sendToolResult(id: Any, text: String, isError: Bool) {
        sendResult(id: id, result: [
            "content": [
                ["type": "text", "text": text]
            ],
            "isError": isError,
        ])
    }

    private static func sendResult(id: Any, result: [String: Any]) {
        writeJSON([
            "jsonrpc": "2.0",
            "id": id,
            "result": result,
        ])
    }

    private static func sendError(id: Any, code: Int, message: String) {
        writeJSON([
            "jsonrpc": "2.0",
            "id": id,
            "error": [
                "code": code,
                "message": message,
            ],
        ])
    }

    private static func writeJSON(_ payload: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
            return
        }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }
}
