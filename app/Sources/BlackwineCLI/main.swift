// SPDX-License-Identifier: GPL-3.0-or-later

import BlackwineCore
import Foundation

@main
struct BlackwineCLI {
    static func main() async {
        let support = AppSettings.supportDirectory
        let settings = JSONFileStore<AppSettings>(fileURL: support.appendingPathComponent("settings.json"))
            .load(default: AppSettings())
        L10n.setPreference(settings.language)

        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first else {
            printUsage()
            exit(0)
        }

        // Support shortcut invocation `blackwinectl --launch <UUID> [files...]`
        if command == "--launch" || command == "launch" {
            await runLaunch(args: Array(args.dropFirst()))
            return
        }

        switch command {
        case "status":
            runStatus()
        case "requirements":
            runRequirements()
        case "write-notices":
            guard args.count >= 2 else {
                fail(L10n.t(
                    en: "Usage: blackwinectl write-notices <output.md> [--lang en|es]",
                    es: "Uso: blackwinectl write-notices <salida.md> [--lang en|es]"
                ))
            }
            runWriteNotices(args: Array(args.dropFirst()))
        case "inspect":
            guard args.count >= 2 else {
                fail(L10n.t(
                    en: "Usage: blackwinectl inspect <file.exe|msi>",
                    es: "Uso: blackwinectl inspect <archivo.exe|msi>"
                ))
            }
            runInspect(path: args[1])
        case "extract-icon":
            guard args.count >= 3 else {
                fail(L10n.t(
                    en: "Usage: blackwinectl extract-icon <file.exe> <output.icns>",
                    es: "Uso: blackwinectl extract-icon <archivo.exe> <salida.icns>"
                ))
            }
            runExtractIcon(exePath: args[1], outPath: args[2])
        case "run":
            guard args.count >= 2 else {
                fail(L10n.t(
                    en: "Usage: blackwinectl run <file.exe> [args...]",
                    es: "Uso: blackwinectl run <archivo.exe> [args...]"
                ))
            }
            await runDirect(exePath: args[1], extraArgs: Array(args.dropFirst(2)))
        case "aot-compile":
            await runAOT()
        case "-h", "--help", "help":
            printUsage()
        default:
            fail(L10n.t(
                en: "Unknown command: \(command)",
                es: "Comando desconocido: \(command)"
            ))
        }
    }

    private static func printUsage() {
        print(L10n.t(
            en: """
            blackwinectl: Native ARM64 CLI for BlackWine (Wine 12 + FEX + DXMT Metal 4)

            Usage:
              blackwinectl status
              blackwinectl requirements
              blackwinectl write-notices <output.md> [--lang en|es]
              blackwinectl inspect <file.exe|msi>
              blackwinectl extract-icon <file.exe> <output.icns>
              blackwinectl run <file.exe> [arguments...]
              blackwinectl launch <app-uuid> [files...]
              blackwinectl aot-compile
            """,
            es: """
            blackwinectl: CLI nativo ARM64 de BlackWine (Wine 12 + FEX + DXMT Metal 4)

            Uso:
              blackwinectl status
              blackwinectl requirements
              blackwinectl write-notices <salida.md> [--lang en|es]
              blackwinectl inspect <archivo.exe|msi>
              blackwinectl extract-icon <archivo.exe> <salida.icns>
              blackwinectl run <archivo.exe> [argumentos...]
              blackwinectl launch <app-uuid> [archivos...]
              blackwinectl aot-compile
            """
        ))
    }

    private static func runStatus() {
        let backend = WineBackend()
        guard let rt = backend.discoverRuntime(probeVersion: false) else {
            print(L10n.t(en: "BlackWine ARM64 Runtime: NOT FOUND", es: "Runtime ARM64 de BlackWine: NO ENCONTRADO"))
            exit(1)
        }
        let probe = WineBackend.probeLoaderEntitlements(rt.wineBinary)
        print("BlackWine Runtime: \(rt.root.path) (\(rt.source.displayName))")
        print("Architectures: \(rt.architectures.map(\.rawValue).joined(separator: ", ")) (0% Rosetta)")
        print("Loader macOS 27: \(probe.summary)")
        print("FEX ARM64EC: \(rt.hasFEXArm64EC ? "yes" : "no") | FEX WoW64: \(rt.hasFEXWoW64 ? "yes" : "no") | FEXOfflineCompiler: \(rt.hasFEXOfflineCompiler ? "yes" : "no")")
        print("DXMT: \(rt.hasDXMT ? "yes" : "no") | D3D12: \(rt.hasDXMTD3D12 ? "yes" : "no") | Metal 4: \(rt.hasMetal4 ? "yes" : "no") | WineMetalGL: \(rt.hasWineMetalGL ? "yes" : "no")")
        print("MSync: \(rt.hasMSync ? "yes" : "no") | GnuTLS: \(rt.hasGnuTLS ? "yes" : "no")")
    }

    private static func runRequirements() {
        let report = SystemRequirements.current()
        let diskString = String(format: "%.1f GB", report.freeDiskGB)
        print(L10n.t(
            en: "BlackWine System Requirements: \(report.chipName), \(report.ramGB) GB RAM, macOS \(report.macOSVersion), \(diskString) free",
            es: "Requisitos del sistema BlackWine: \(report.chipName), \(report.ramGB) GB RAM, macOS \(report.macOSVersion), \(diskString) libres"
        ))
        for item in report.items {
            let tag: String
            switch item.status {
            case .ok: tag = "[OK]"
            case .warning: tag = "[WARN]"
            case .blocked: tag = "[BLOCKED]"
            }
            print("  \(tag) \(item.title): \(item.detail)")
        }
        if report.isBlocked {
            print(L10n.t(
                en: "Summary: Blocked - one or more minimum requirements are not met.",
                es: "Resumen: Bloqueado - no se cumplen uno o más requisitos mínimos."
            ))
            exit(1)
        } else if report.hasWarnings {
            print(L10n.t(
                en: "Summary: Ready with warnings (16 GB RAM recommended for modern games).",
                es: "Resumen: Compatible con advertencias (se recomiendan 16 GB de RAM para juegos modernos)."
            ))
        } else {
            print(L10n.t(
                en: "Summary: Ready - all BlackWine requirements satisfied.",
                es: "Resumen: Listo - todos los requisitos de BlackWine cumplidos."
            ))
        }
    }

    private static func runWriteNotices(args: [String]) {
        let outPath = args[0]
        var overrideLanguage: ResolvedLanguage?
        if args.count >= 3 && args[1] == "--lang" {
            switch args[2].lowercased() {
            case "en": overrideLanguage = .en
            case "es": overrideLanguage = .es
            default: fail("Unsupported language '\(args[2])' (expected en or es).")
            }
        }
        let markdown = overrideLanguage.map { OpenSourceNotices.localizedNoticeMarkdown(language: $0) }
            ?? OpenSourceNotices.noticeMarkdown
        let outURL = URL(fileURLWithPath: outPath)
        do {
            try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(markdown.utf8).write(to: outURL, options: .atomic)
            print("BlackWine open-source notices written to \(outURL.path)")
        } catch {
            fail(error.localizedDescription)
        }
    }

    private static func runInspect(path: String) {
        let url = URL(fileURLWithPath: path)
        let analysis = WindowsEntryClassifier.classify(url)
        print("File: \(url.lastPathComponent)")
        print("Kind: \(analysis.kind.rawValue) (\(analysis.reason))")
        print("Suggested name: \(analysis.suggestedName)")
        if let pe = analysis.peInfo {
            print("PE: \(pe.machine.rawValue) · \(pe.subsystem.rawValue) · DLL=\(pe.isDLL) · supported=\(pe.machine.isSupportedByBlackwine)")
        }
        if url.pathExtension.lowercased() == "exe" {
            if let icon = try? PEIconExtractor.extract(from: url) {
                print("PE icon: yes (\(icon.width)x\(icon.height), icns \(icon.icnsData.count) bytes)")
            } else {
                print("PE icon: unavailable")
            }
        }
    }

    private static func runExtractIcon(exePath: String, outPath: String) {
        let exe = URL(fileURLWithPath: exePath)
        let out = URL(fileURLWithPath: outPath)
        do {
            let icon = try PEIconExtractor.writeICNS(from: exe, to: out)
            print("Extracted icon (\(icon.width)x\(icon.height)) -> \(out.path) (\(icon.icnsData.count) bytes)")
        } catch {
            fail(error.localizedDescription)
        }
    }

    private static func runLaunch(args: [String]) async {
        guard let rawID = args.first, let appID = UUID(uuidString: rawID) else {
            fail("Usage: blackwinectl launch <app-uuid> [files...]")
        }
        let extraFiles = args.dropFirst().map { URL(fileURLWithPath: $0) }
        let support = AppSettings.supportDirectory
        let settings = JSONFileStore<AppSettings>(fileURL: support.appendingPathComponent("settings.json")).load(default: AppSettings())
        let library = AppLibrary(fileURL: support.appendingPathComponent("library.json"))
        let prefixManager = PrefixManager(storageRoot: support)
        let backend = WineBackend(customRuntimeRoot: settings.customRuntimePath, enableFEXAOT: settings.enableFEXAOT)

        guard let app = library.app(id: appID) else { fail("No application found with ID \(appID.uuidString).") }
        guard let runtime = backend.discoverRuntime(probeVersion: false) else { fail("BlackWine ARM64 runtime not found.") }
        guard let prefix = (app.prefixID.flatMap { prefixManager.prefix(id: $0) }) ?? (try? prefixManager.sharedPortablePrefix(runtimeID: runtime.id)) else {
            fail("Could not resolve application environment.")
        }

        do {
            try await backend.ensurePrefixReady(prefix, runtime: runtime)
            PrefixManager.ensureFontSmoothingDefaults(in: prefix)
            let cmd = try backend.launchCommand(for: app, extraFileArguments: extraFiles, prefix: prefix, runtime: runtime, logLevel: settings.logLevel)
            let session = LaunchSession(command: cmd)
            try session.start()
            let state = await session.waitForExit()

            let prefixPath = prefix.path.path
            if !PrefixProcessInspector.hasInteractiveProcess(inPrefix: prefixPath) &&
                !PrefixProcessInspector.processes(inPrefix: prefixPath).isEmpty {
                let killSession = LaunchSession(command: backend.stopPrefixCommand(prefix: prefix, runtime: runtime))
                try? killSession.start()
                killSession.waitUntilExit(timeout: 2.0)
                if !PrefixProcessInspector.processes(inPrefix: prefixPath).isEmpty {
                    let forceKill = LaunchSession(command: backend.forceStopPrefixCommand(prefix: prefix, runtime: runtime))
                    try? forceKill.start()
                    forceKill.waitUntilExit(timeout: 1.5)
                    PrefixProcessInspector.terminateRemainingProcesses(inPrefix: prefixPath, grace: 1.0)
                }
                PrefixManager.clearStaleCrashMarkers(in: prefix)
            }

            if settings.enableFEXAOT {
                let aot = FEXAOTService()
                await aot.runNow(prefix: prefix, runtime: runtime, targetExecutable: app.executableURL)
            }
            if case .exited(let code) = state { exit(code) }
        } catch {
            fail(error.localizedDescription)
        }
    }

    private static func runDirect(exePath: String, extraArgs: [String]) async {
        let exe = URL(fileURLWithPath: exePath)
        let backend = WineBackend()
        let prefixManager = PrefixManager()
        guard let runtime = backend.discoverRuntime(probeVersion: false) else { fail("BlackWine ARM64 runtime not found.") }
        do {
            let prefix = try prefixManager.sharedPortablePrefix(runtimeID: runtime.id)
            try await backend.ensurePrefixReady(prefix, runtime: runtime)
            let temp = WindowsApp(
                name: WindowsEntryClassifier.suggestedName(for: exe),
                folder: exe.deletingLastPathComponent(),
                executableRelativePath: exe.lastPathComponent,
                prefixID: prefix.id,
                arguments: extraArgs
            )
            PrefixManager.ensureFontSmoothingDefaults(in: prefix)
            let cmd = try backend.launchCommand(for: temp, prefix: prefix, runtime: runtime)
            let session = LaunchSession(command: cmd)
            session.onLine = { line in
                if line.stream != .blackwine { print(line.text) }
            }
            try session.start()
            let state = await session.waitForExit()
            if case .exited(let code) = state { exit(code) }
        } catch {
            fail(error.localizedDescription)
        }
    }

    private static func runAOT() async {
        let backend = WineBackend()
        let prefixManager = PrefixManager()
        guard let runtime = backend.discoverRuntime(probeVersion: false) else { fail("BlackWine ARM64 runtime not found.") }
        guard let prefix = prefixManager.allPrefixes.first(where: { $0.isInitialized() }) else {
            print("No initialized BlackWine environments yet.")
            return
        }
        let service = FEXAOTService()
        await service.runNow(prefix: prefix, runtime: runtime)
        let stats = service.cacheStats()
        print("FEX AOT state: \(await service.state) · compiled=\(stats.compiledCaches) pending=\(stats.pendingCodeMaps)")
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("error: \(message)\n".utf8))
        exit(1)
    }
}
