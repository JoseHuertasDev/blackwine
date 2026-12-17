// SPDX-License-Identifier: GPL-3.0-or-later

import BlackwineCore
import Foundation

@main
struct BlackwineCLI {
    static func main() async {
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
        case "inspect":
            guard args.count >= 2 else { fail("Uso: blackwinectl inspect <archivo.exe|msi>") }
            runInspect(path: args[1])
        case "extract-icon":
            guard args.count >= 3 else { fail("Uso: blackwinectl extract-icon <archivo.exe> <salida.icns>") }
            runExtractIcon(exePath: args[1], outPath: args[2])
        case "run":
            guard args.count >= 2 else { fail("Uso: blackwinectl run <archivo.exe> [args...]") }
            await runDirect(exePath: args[1], extraArgs: Array(args.dropFirst(2)))
        case "aot-compile":
            await runAOT()
        case "-h", "--help", "help":
            printUsage()
        default:
            fail("Comando desconocido: \(command)")
        }
    }

    private static func printUsage() {
        print("""
        blackwinectl — CLI nativo ARM64 de blackwine (Wine 12 + FEX + DXMT Metal 4)

        Uso:
          blackwinectl status
          blackwinectl inspect <archivo.exe|msi>
          blackwinectl extract-icon <archivo.exe> <salida.icns>
          blackwinectl run <archivo.exe> [argumentos...]
          blackwinectl launch <app-uuid> [archivos...]
          blackwinectl aot-compile
        """)
    }

    private static func runStatus() {
        let backend = WineBackend()
        guard let rt = backend.discoverRuntime(probeVersion: false) else {
            print("Runtime ARM64: NO ENCONTRADO")
            exit(1)
        }
        let probe = WineBackend.probeLoaderEntitlements(rt.wineBinary)
        print("Runtime: \(rt.root.path) (\(rt.source.displayName))")
        print("Arquitecturas: \(rt.architectures.map(\.rawValue).joined(separator: ", ")) (0 % Rosetta)")
        print("Loader macOS 27: \(probe.summary)")
        print("FEX ARM64EC: \(rt.hasFEXArm64EC ? "sí" : "no") | FEX WoW64: \(rt.hasFEXWoW64 ? "sí" : "no") | FEXOfflineCompiler: \(rt.hasFEXOfflineCompiler ? "sí" : "no")")
        print("DXMT: \(rt.hasDXMT ? "sí" : "no") | D3D12: \(rt.hasDXMTD3D12 ? "sí" : "no") | Metal 4: \(rt.hasMetal4 ? "sí" : "no") | WineMetalGL: \(rt.hasWineMetalGL ? "sí" : "no")")
        print("MSync: \(rt.hasMSync ? "sí" : "no") | GnuTLS: \(rt.hasGnuTLS ? "sí" : "no")")
    }

    private static func runInspect(path: String) {
        let url = URL(fileURLWithPath: path)
        let analysis = WindowsEntryClassifier.classify(url)
        print("Archivo: \(url.lastPathComponent)")
        print("Tipo: \(analysis.kind.rawValue) (\(analysis.reason))")
        print("Nombre sugerido: \(analysis.suggestedName)")
        if let pe = analysis.peInfo {
            print("PE: \(pe.machine.rawValue) · \(pe.subsystem.rawValue) · DLL=\(pe.isDLL) · soportado=\(pe.machine.isSupportedByBlackwine)")
        }
        if url.pathExtension.lowercased() == "exe" {
            if let icon = try? PEIconExtractor.extract(from: url) {
                print("Ícono PE: sí (\(icon.width)x\(icon.height), icns \(icon.icnsData.count) bytes)")
            } else {
                print("Ícono PE: no disponible")
            }
        }
    }

    private static func runExtractIcon(exePath: String, outPath: String) {
        let exe = URL(fileURLWithPath: exePath)
        let out = URL(fileURLWithPath: outPath)
        do {
            let icon = try PEIconExtractor.writeICNS(from: exe, to: out)
            print("Ícono extraído (\(icon.width)x\(icon.height)) → \(out.path) (\(icon.icnsData.count) bytes)")
        } catch {
            fail(error.localizedDescription)
        }
    }

    private static func runLaunch(args: [String]) async {
        guard let rawID = args.first, let appID = UUID(uuidString: rawID) else {
            fail("Uso: blackwinectl launch <app-uuid> [archivos...]")
        }
        let extraFiles = args.dropFirst().map { URL(fileURLWithPath: $0) }
        let support = AppSettings.supportDirectory
        let settings = JSONFileStore<AppSettings>(fileURL: support.appendingPathComponent("settings.json")).load(default: AppSettings())
        let library = AppLibrary(fileURL: support.appendingPathComponent("library.json"))
        let prefixManager = PrefixManager(storageRoot: support)
        let backend = WineBackend(customRuntimeRoot: settings.customRuntimePath, enableFEXAOT: settings.enableFEXAOT)

        guard let app = library.app(id: appID) else { fail("No existe la aplicación \(appID.uuidString).") }
        guard let runtime = backend.discoverRuntime(probeVersion: false) else { fail("No se encontró runtime ARM64.") }
        guard let prefix = (app.prefixID.flatMap { prefixManager.prefix(id: $0) }) ?? (try? prefixManager.sharedPortablePrefix(runtimeID: runtime.id)) else {
            fail("No se pudo obtener el entorno de la aplicación.")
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
        guard let runtime = backend.discoverRuntime(probeVersion: false) else { fail("Runtime ARM64 no encontrado.") }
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
        guard let runtime = backend.discoverRuntime(probeVersion: false) else { fail("Runtime ARM64 no encontrado.") }
        guard let prefix = prefixManager.allPrefixes.first(where: { $0.isInitialized() }) else {
            print("No hay entornos inicializados todavía.")
            return
        }
        let service = FEXAOTService()
        await service.runNow(prefix: prefix, runtime: runtime)
        let stats = service.cacheStats()
        print("FEX AOT estado: \(await service.state) · compilados=\(stats.compiledCaches) pendientes=\(stats.pendingCodeMaps)")
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("error: \(message)\n".utf8))
        exit(1)
    }
}
