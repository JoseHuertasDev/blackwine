// SPDX-License-Identifier: GPL-3.0-or-later

import BlackwineCore
import Foundation

enum SessionMemoryCommands {
    // MARK: - sessions

    static func runSessions(args: [String], ctx: CLIContext) {
        guard let sub = args.first else {
            CLIOutput.fail("Usage: \(CLIHelp.programName) sessions <list|get|diff|annotate|delete> ...", code: "usage", json: ctx.json)
        }
        let rest = Array(args.dropFirst())
        do {
            switch sub {
            case "list":
                let parsed = try ParsedArgs.parse(rest, valueFlags: ["--app", "--limit"], boolFlags: ["--running", "--redact"])
                guard parsed.positionals.isEmpty else {
                    throw BlackwineError.invalidArgument("Unexpected argument: \(parsed.positionals[0])")
                }
                var appID: UUID?
                var appNameFilter: String?
                if let appRef = parsed.string("--app") {
                    if let resolved = try? ctx.resolveApp(appRef) {
                        appID = resolved.id
                    } else if let uuid = UUID(uuidString: appRef) {
                        appID = uuid
                    } else {
                        appNameFilter = appRef
                    }
                }
                let limit = try parsed.strictPositiveInt("--limit") ?? 25
                let redact = parsed.has("--redact")
                let records = ctx.sessionStore.list(
                    appID: appID,
                    appNameContains: appNameFilter,
                    runningOnly: parsed.has("--running"),
                    limit: limit
                ).map { redact ? $0.redacted() : $0 }

                CLIOutput.emit(records, json: ctx.json) {
                    if records.isEmpty { return "No recorded sessions found." }
                    return records.map { r in
                        let dur = r.durationSec.map { String(format: "%.1fs", $0) } ?? "running"
                        let fps = r.metrics.map { String(format: " · %.1f FPS", $0.fpsAvg) } ?? ""
                        let exitPart = r.exitCode.map { " exit=\($0)" } ?? (r.signal.map { " sig=\($0)" } ?? "")
                        return "\(r.sessionID) | \(r.status.rawValue)\(exitPart) | \(r.appName) | \(r.origin.rawValue) | \(dur)\(fps)"
                    }.joined(separator: "\n")
                }

            case "get":
                let parsed = try ParsedArgs.parse(rest, boolFlags: ["--redact"])
                guard parsed.positionals.count <= 1 else {
                    throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) sessions get [session-id|latest] [--redact]")
                }
                let id = parsed.positionals.first ?? "latest"
                let record = try ctx.sessionStore.get(sessionID: id)
                let output = parsed.has("--redact") ? record.redacted() : record
                CLIOutput.emit(output, json: ctx.json) {
                    var lines: [String] = [
                        "Session: \(output.sessionID) [\(output.status.rawValue)]",
                        "App: \(output.appName) (\(output.appKind), PE=\(output.peArch ?? "unknown"), origin=\(output.origin.rawValue))",
                        "Executable: \(output.executablePath)",
                        "Prefix: \(output.prefixName ?? "unknown") (\(output.prefixPath))",
                        "Started: \(ISO8601DateFormatter().string(from: output.startedAt)) · Duration: \(output.durationSec.map { String(format: "%.1fs", $0) } ?? "running")",
                        "Runtime: \(output.runtime.rootPath) (wine=\(output.runtime.wineCommit) fex=\(output.runtime.fexCommit) mullion=\(output.runtime.mullionCommit))",
                        "Log: \(output.paths.logPath)",
                    ]
                    if let m = output.metrics {
                        lines.append(String(format: "Metrics: %.1f FPS avg (P1 %.1f, P95 %.1fms, stutters>50ms=%llu, PSO=%llu, %dx%d, %@)",
                                            m.fpsAvg, m.fpsP1, m.frameTimeP95Ms, m.stuttersOver50Ms, m.psoCompiles, m.width, m.height, m.metalAPI))
                    }
                    if let sig = output.signals {
                        lines.append("Extracted signals: category=\(sig.outcomeCategory) exception=\(sig.exceptionCode ?? "none") missingModule=\(sig.missingModule ?? "none")")
                    }
                    if !output.annotations.isEmpty {
                        lines.append("Annotations:")
                        for a in output.annotations {
                            lines.append("  [\(a.verdict?.rawValue ?? "note")] \(a.note)")
                        }
                    }
                    return lines.joined(separator: "\n")
                }

            case "diff":
                let parsed = try ParsedArgs.parse(rest, boolFlags: ["--redact"])
                guard parsed.positionals.count == 2 else {
                    throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) sessions diff <session-a> <session-b> [--redact] [--json]")
                }
                let diff = try ctx.sessionStore.diff(
                    from: parsed.positionals[0], to: parsed.positionals[1], redact: parsed.has("--redact")
                )
                CLIOutput.emit(diff, json: ctx.json) {
                    var lines: [String] = ["Diff \(diff.fromSessionID) -> \(diff.toSessionID)"]
                    for c in diff.appChanges + diff.runtimeChanges + diff.graphicsChanges + diff.outcomeChanges {
                        lines.append("  \(c.field): \(c.from ?? "(nil)") -> \(c.to ?? "(nil)")")
                    }
                    for (k, v) in diff.environmentAdded.sorted(by: { $0.key < $1.key }) {
                        lines.append("  + env \(k)=\(v)")
                    }
                    for (k, v) in diff.environmentRemoved.sorted(by: { $0.key < $1.key }) {
                        lines.append("  - env \(k)=\(v)")
                    }
                    for c in diff.environmentChanged {
                        lines.append("  ~ env \(c.field): \(c.from ?? "") -> \(c.to ?? "")")
                    }
                    for m in diff.metricDeltas {
                        let dStr = m.delta.map { String(format: "%+.2f", $0) } ?? "n/a"
                        lines.append("  metric \(m.metric): \(m.from.map { String(format: "%.2f", $0) } ?? "n/a") -> \(m.to.map { String(format: "%.2f", $0) } ?? "n/a") (\(dStr))")
                    }
                    return lines.joined(separator: "\n")
                }

            case "annotate":
                let parsed = try ParsedArgs.parse(
                    rest,
                    valueFlags: ["--verdict", "--note", "--tag", "--author"],
                    boolFlags: ["--redact"]
                )
                guard parsed.positionals.count <= 1 else {
                    throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) sessions annotate [session-id|latest] [--verdict ...] [--note ...] [--tag ...]")
                }
                let id = parsed.positionals.first ?? "latest"
                let verdict = try parsed.strictEnum("--verdict", as: SessionVerdict.self)
                let updated = try ctx.sessionStore.annotate(
                    sessionID: id,
                    verdict: verdict,
                    note: parsed.string("--note") ?? "",
                    tags: parsed.strings("--tag"),
                    author: parsed.string("--author")
                )
                CLIOutput.emit(parsed.has("--redact") ? updated.redacted() : updated, json: ctx.json) {
                    "Annotated session \(updated.sessionID) (total annotations: \(updated.annotations.count))"
                }

            case "delete":
                let parsed = try ParsedArgs.parse(rest)
                guard parsed.positionals.count == 1 else {
                    throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) sessions delete <session-id>")
                }
                let id = parsed.positionals[0]
                try ctx.sessionStore.delete(sessionID: id)
                CLIOutput.emit(["deleted_session_id": id], json: ctx.json) {
                    "Deleted session \(id)."
                }

            default:
                CLIOutput.fail("Unknown sessions subcommand: \(sub)", code: "usage", json: ctx.json)
            }
        } catch {
            CLIOutput.fail(error, defaultCode: "session_error", json: ctx.json)
        }
    }

    // MARK: - logs

    static func runLogs(args: [String], ctx: CLIContext) {
        do {
            let parsed = try ParsedArgs.parse(args, valueFlags: ["--tail", "--grep"], boolFlags: ["--redact"])
            guard parsed.positionals.count <= 1 else {
                throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) logs [session-id|latest] [--tail N] [--grep PAT] [--redact]")
            }
            let id = parsed.positionals.first ?? "latest"
            let tail = try parsed.strictPositiveInt("--tail") ?? 200
            let slice = try ctx.sessionStore.readLogs(
                sessionID: id,
                tail: tail,
                grep: parsed.string("--grep"),
                redact: parsed.has("--redact")
            )
            CLIOutput.emit(slice, json: ctx.json) {
                if slice.lines.isEmpty {
                    return "(no log lines for \(slice.sessionID))"
                }
                return slice.lines.joined(separator: "\n")
            }
        } catch {
            CLIOutput.fail(error, defaultCode: "logs_error", json: ctx.json)
        }
    }

    // MARK: - metrics

    struct MetricsPayload: Encodable {
        let sessionID: String
        let status: String
        let metrics: MullionMetricsSnapshot?
        let samples: [SessionSample]?
    }

    static func runMetrics(args: [String], ctx: CLIContext) {
        do {
            let parsed = try ParsedArgs.parse(args, boolFlags: ["--samples"])
            guard parsed.positionals.count <= 1 else {
                throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) metrics [session-id|latest] [--samples]")
            }
            let id = parsed.positionals.first ?? "latest"
            let record = try ctx.sessionStore.get(sessionID: id)
            let liveMetrics = record.metrics ?? MullionMetricsSnapshot.load(from: URL(fileURLWithPath: record.paths.metricsPath))
            let samples = parsed.has("--samples") ? (try? ctx.sessionStore.readSamples(sessionID: record.sessionID)) : nil
            let payload = MetricsPayload(
                sessionID: record.sessionID,
                status: record.status.rawValue,
                metrics: liveMetrics,
                samples: samples
            )
            CLIOutput.emit(payload, json: ctx.json) {
                var lines: [String] = ["Session: \(record.sessionID) [\(record.status.rawValue)]"]
                if let m = liveMetrics {
                    lines.append(String(format: "FPS avg=%.2f P1=%.2f P95=%.2fms stutters>50ms=%llu frames=%llu pso=%llu (%dx%d, %@, metalfx=%@, framegen=%@)",
                                        m.fpsAvg, m.fpsP1, m.frameTimeP95Ms, m.stuttersOver50Ms, m.framesTotal, m.psoCompiles,
                                        m.width, m.height, m.metalAPI, m.metalFX ? "on" : "off", m.frameGen ? "on" : "off"))
                } else {
                    lines.append("Mullion metrics: unavailable (no metrics.json yet)")
                }
                if let samples {
                    lines.append("Samples (\(samples.count)):")
                    for s in samples.suffix(20) {
                        let mb = String(format: "%.0f MB", Double(s.residentBytes) / 1_048_576.0)
                        lines.append(String(format: "  +%.0fs · RAM=%@ · thermal=%@ · procs=%d [%@]",
                                            s.elapsedSec, mb, s.thermalState, s.processCount, s.interactiveProcesses.joined(separator: ", ")))
                    }
                }
                return lines.joined(separator: "\n")
            }
        } catch {
            CLIOutput.fail(error, defaultCode: "metrics_error", json: ctx.json)
        }
    }

    // MARK: - memory

    static func runMemory(args: [String], ctx: CLIContext) {
        guard let sub = args.first else {
            CLIOutput.fail("Usage: \(CLIHelp.programName) memory <list|search|get|add|update|delete|context> ...", code: "usage", json: ctx.json)
        }
        let rest = Array(args.dropFirst())
        do {
            switch sub {
            case "list":
                let parsed = try ParsedArgs.parse(rest, valueFlags: ["--scope", "--kind", "--tag"], boolFlags: ["--redact"])
                guard parsed.positionals.isEmpty else {
                    throw BlackwineError.invalidArgument("Unexpected argument: \(parsed.positionals[0])")
                }
                var items = try ctx.memoryStore.listStrict(
                    scope: parsed.string("--scope"),
                    kind: parsed.string("--kind"),
                    tag: parsed.string("--tag")
                )
                if parsed.has("--redact") { items = items.map { $0.redacted() } }
                CLIOutput.emit(items, json: ctx.json) {
                    if items.isEmpty { return "No memory entries found." }
                    return items.map { "[\($0.id)] (\($0.scope) · \($0.kind)) \($0.title)" }.joined(separator: "\n")
                }

            case "search":
                let parsed = try ParsedArgs.parse(rest, valueFlags: ["--scope"], boolFlags: ["--redact"])
                let query = parsed.positionals.joined(separator: " ")
                var items = try ctx.memoryStore.searchStrict(query: query, scope: parsed.string("--scope"))
                if parsed.has("--redact") { items = items.map { $0.redacted() } }
                CLIOutput.emit(items, json: ctx.json) {
                    if items.isEmpty { return "No matching memory entries." }
                    return items.map { "[\($0.id)] (\($0.scope) · \($0.kind)) \($0.title): \($0.body)" }.joined(separator: "\n")
                }

            case "get":
                let parsed = try ParsedArgs.parse(rest, boolFlags: ["--redact"])
                guard parsed.positionals.count == 1 else {
                    throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) memory get <id>")
                }
                var entry = try ctx.memoryStore.get(id: parsed.positionals[0])
                if parsed.has("--redact") { entry = entry.redacted() }
                CLIOutput.emit(entry, json: ctx.json) {
                    """
                    [\(entry.id)] \(entry.title)
                    Scope: \(entry.scope) · Kind: \(entry.kind)
                    Tags: \(entry.tags.joined(separator: ", "))
                    Sessions: \(entry.sessionIDs.joined(separator: ", "))
                    ---
                    \(entry.body)
                    """
                }

            case "add":
                let parsed = try ParsedArgs.parse(
                    rest,
                    valueFlags: ["--scope", "--kind", "--title", "--body", "--tag", "--session", "--author"],
                    boolFlags: ["--redact"]
                )
                guard parsed.positionals.isEmpty else {
                    throw BlackwineError.invalidArgument("Unexpected positional argument: \(parsed.positionals[0])")
                }
                guard let scope = parsed.string("--scope"),
                      let kind = parsed.string("--kind"),
                      let title = parsed.string("--title") else {
                    throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) memory add --scope <scope> --kind <kind> --title <title> --body <body> [--tag ...] [--session ...]")
                }
                var entry = try ctx.memoryStore.add(
                    scope: scope,
                    kind: kind,
                    title: title,
                    body: parsed.string("--body") ?? "",
                    tags: parsed.strings("--tag"),
                    sessionIDs: parsed.strings("--session"),
                    author: parsed.string("--author")
                )
                if parsed.has("--redact") { entry = entry.redacted() }
                CLIOutput.emit(entry, json: ctx.json) {
                    "Added memory [\(entry.id)] (\(entry.scope) · \(entry.kind)): \(entry.title)"
                }

            case "update":
                let parsed = try ParsedArgs.parse(
                    rest,
                    valueFlags: ["--scope", "--kind", "--title", "--body", "--tag", "--add-session", "--author"],
                    boolFlags: ["--redact"]
                )
                guard parsed.positionals.count == 1 else {
                    throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) memory update <id> [options]")
                }
                let tags = parsed.strings("--tag")
                var updated = try ctx.memoryStore.update(
                    id: parsed.positionals[0],
                    scope: parsed.string("--scope"),
                    kind: parsed.string("--kind"),
                    title: parsed.string("--title"),
                    body: parsed.string("--body"),
                    tags: tags.isEmpty ? nil : tags,
                    addSessionIDs: parsed.strings("--add-session"),
                    author: parsed.string("--author")
                )
                if parsed.has("--redact") { updated = updated.redacted() }
                CLIOutput.emit(updated, json: ctx.json) {
                    "Updated memory [\(updated.id)]: \(updated.title)"
                }

            case "delete":
                let parsed = try ParsedArgs.parse(rest)
                guard parsed.positionals.count == 1 else {
                    throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) memory delete <id>")
                }
                let id = parsed.positionals[0]
                try ctx.memoryStore.delete(id: id)
                CLIOutput.emit(["deleted_id": id], json: ctx.json) {
                    "Deleted memory entry \(id)."
                }

            case "context":
                let parsed = try ParsedArgs.parse(rest, valueFlags: ["--app", "--sessions"], boolFlags: ["--redact"])
                guard let appRef = parsed.string("--app") ?? parsed.positionals.first else {
                    throw BlackwineError.invalidArgument("Usage: \(CLIHelp.programName) memory context --app <id|name> [--sessions N] [--redact] [--json]")
                }
                let limit = try parsed.strictPositiveInt("--sessions") ?? 10
                let app = try ctx.resolveApp(appRef)
                var bundle = try ctx.memoryStore.contextStrict(
                    for: app,
                    sessionStore: ctx.sessionStore,
                    sessionLimit: limit
                )
                if parsed.has("--redact") { bundle = bundle.redacted() }
                CLIOutput.emit(bundle, json: ctx.json) {
                    var lines: [String] = [
                        "Context for \(bundle.app.name) (\(bundle.app.id.uuidString))",
                        "App memories: \(bundle.appMemories.count) | Global memories: \(bundle.globalMemories.count) | Recent sessions: \(bundle.recentSessions.count)",
                    ]
                    for m in bundle.appMemories {
                        lines.append("  [app:\(m.kind)] \(m.title): \(m.body)")
                    }
                    for m in bundle.globalMemories {
                        lines.append("  [global:\(m.kind)] \(m.title): \(m.body)")
                    }
                    for s in bundle.recentSessions.prefix(5) {
                        lines.append("  [session] \(s.sessionID) \(s.status.rawValue)")
                    }
                    return lines.joined(separator: "\n")
                }

            default:
                CLIOutput.fail("Unknown memory subcommand: \(sub)", code: "usage", json: ctx.json)
            }
        } catch {
            CLIOutput.fail(error, defaultCode: "memory_error", json: ctx.json)
        }
    }
}
