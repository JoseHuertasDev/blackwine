// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import BlackwineCore

@Suite("FEXAOTService pre-seeding, cancellation, and timeout")
struct FEXAOTServiceTests {
    private func makeMockRuntimeAndPrefix(
        root: URL,
        scriptBody: String,
        seedPendingCodemap: Bool = true
    ) throws -> (WineRuntime, WinePrefix, URL) {
        let fm = FileManager.default
        let runtimeRoot = root.appendingPathComponent("runtime", isDirectory: true)
        let windowsDir = runtimeRoot.appendingPathComponent("lib/wine/aarch64-windows", isDirectory: true)
        let binDir = runtimeRoot.appendingPathComponent("bin", isDirectory: true)
        try fm.createDirectory(at: windowsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)

        let fakeWine = binDir.appendingPathComponent("fake-wine.sh")
        try scriptBody.write(to: fakeWine, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeWine.path)

        let fakeCompiler = windowsDir.appendingPathComponent("FEXOfflineCompiler64.exe")
        try Data("stub".utf8).write(to: fakeCompiler)

        let prefixRoot = root.appendingPathComponent("prefix", isDirectory: true)
        try fm.createDirectory(at: prefixRoot.appendingPathComponent("drive_c"), withIntermediateDirectories: true)

        let cacheDir = root.appendingPathComponent("fex-cache", isDirectory: true)
        let newCodemap = cacheDir.appendingPathComponent("codemap/new", isDirectory: true)
        try fm.createDirectory(at: newCodemap, withIntermediateDirectories: true)
        if seedPendingCodemap {
            try Data("codemap".utf8).write(to: newCodemap.appendingPathComponent("sample.bin"))
        }

        let runtime = WineRuntime(
            source: .custom,
            root: runtimeRoot,
            wineBinary: fakeWine,
            architectures: [.arm64],
            hasFEXArm64EC: true,
            hasFEXOfflineCompiler: true
        )
        let prefix = WinePrefix(name: "Test", path: prefixRoot)
        return (runtime, prefix, cacheDir)
    }

    private func writeMinimalPE64(to url: URL, machine: UInt16 = 0x8664) throws {
        var bytes = [UInt8](repeating: 0, count: 0x600)
        func writeUInt16(_ offset: Int, _ value: UInt16) {
            bytes[offset] = UInt8(value & 0xFF)
            bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
        }
        func writeUInt32(_ offset: Int, _ value: UInt32) {
            bytes[offset] = UInt8(value & 0xFF)
            bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
            bytes[offset + 2] = UInt8((value >> 16) & 0xFF)
            bytes[offset + 3] = UInt8((value >> 24) & 0xFF)
        }

        // DOS header
        bytes[0] = 0x4D // 'M'
        bytes[1] = 0x5A // 'Z'
        let peOffset = 0x80
        writeUInt32(0x3C, UInt32(peOffset))

        // PE signature + COFF header
        bytes[peOffset] = 0x50 // 'P'
        bytes[peOffset + 1] = 0x45 // 'E'
        let is64Bit = machine == 0x8664
        let optionalHeaderSize: UInt16 = is64Bit ? 0xF0 : 0xE0
        writeUInt16(peOffset + 4, machine)
        writeUInt16(peOffset + 6, 2) // 2 sections: .text and .pdata
        writeUInt32(peOffset + 8, 0x6500_0001) // TimeDateStamp
        writeUInt16(peOffset + 20, optionalHeaderSize)
        writeUInt16(peOffset + 22, 0x0022) // EXECUTABLE_IMAGE | LARGE_ADDRESS_AWARE

        // Optional header
        let optionalHeaderOffset = peOffset + 24
        writeUInt16(optionalHeaderOffset, is64Bit ? 0x020B : 0x010B)
        writeUInt32(optionalHeaderOffset + 16, 0x1000) // AddressOfEntryPoint
        writeUInt32(optionalHeaderOffset + 56, 0x3000) // SizeOfImage
        writeUInt16(optionalHeaderOffset + 68, 2) // GUI subsystem
        if is64Bit {
            writeUInt32(optionalHeaderOffset + 108, 16) // NumberOfRvaAndSizes
            // DataDirectory[3] = Exception Table (.pdata)
            writeUInt32(optionalHeaderOffset + 112 + 3 * 8, 0x2000)
            writeUInt32(optionalHeaderOffset + 112 + 3 * 8 + 4, 12)
        } else {
            writeUInt32(optionalHeaderOffset + 92, 16)
        }

        // Section 0: .text (VA 0x1000, RawOffset 0x200, RawSize 0x200, executable)
        let textSectionOffset = optionalHeaderOffset + Int(optionalHeaderSize)
        for (index, byte) in ".text".utf8.enumerated() { bytes[textSectionOffset + index] = byte }
        writeUInt32(textSectionOffset + 8, 0x100)
        writeUInt32(textSectionOffset + 12, 0x1000)
        writeUInt32(textSectionOffset + 16, 0x200)
        writeUInt32(textSectionOffset + 20, 0x200)
        writeUInt32(textSectionOffset + 36, 0x6000_0020) // CODE | EXECUTE | READ

        // Section 1: .pdata (VA 0x2000, RawOffset 0x400, RawSize 0x200)
        let pdataSectionOffset = textSectionOffset + 40
        for (index, byte) in ".pdata".utf8.enumerated() { bytes[pdataSectionOffset + index] = byte }
        writeUInt32(pdataSectionOffset + 8, 12)
        writeUInt32(pdataSectionOffset + 12, 0x2000)
        writeUInt32(pdataSectionOffset + 16, 0x200)
        writeUInt32(pdataSectionOffset + 20, 0x400)
        writeUInt32(pdataSectionOffset + 36, 0x4000_0040) // INITIALIZED_DATA | READ

        // One RUNTIME_FUNCTION entry in .pdata: [0x1040, 0x1080)
        writeUInt32(0x400, 0x1040)
        writeUInt32(0x404, 0x1080)
        writeUInt32(0x408, 0x2010)

        try Data(bytes).write(to: url)
    }

    @Test("locatePreseedScript resolves bundle Resources, CLI sibling Resources, parent app, and repo checkout")
    func locatePreseedScriptResolution() throws {
        let fileManager = FileManager.default
        let temporaryDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("bw-fex-locate-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: temporaryDirectory) }

        let emptyDirectory = temporaryDirectory.appendingPathComponent("empty", isDirectory: true)
        try fileManager.createDirectory(at: emptyDirectory, withIntermediateDirectories: true)

        // 1. Bundle Contents/Resources/scripts/fex-preseed-pdata.py
        let appBundle = temporaryDirectory.appendingPathComponent("BlackWine.app", isDirectory: true)
        let resourcesDirectory = appBundle.appendingPathComponent("Contents/Resources", isDirectory: true)
        let bundledScript = resourcesDirectory.appendingPathComponent("scripts/fex-preseed-pdata.py")
        try fileManager.createDirectory(at: bundledScript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/usr/bin/env python3\n".utf8).write(to: bundledScript)

        #expect(
            FEXAOTService.locatePreseedScript(
                resourceURL: resourcesDirectory,
                executableURL: nil,
                parentAppPath: nil,
                currentDirectoryURL: emptyDirectory,
                fallbackAppURLs: []
            )?.standardizedFileURL == bundledScript.standardizedFileURL
        )

        // 2. CLI sibling lookup from Contents/MacOS/blackwinectl
        let macOSDirectory = appBundle.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try fileManager.createDirectory(at: macOSDirectory, withIntermediateDirectories: true)
        let cliBinary = macOSDirectory.appendingPathComponent("blackwinectl")
        try Data().write(to: cliBinary)
        #expect(
            FEXAOTService.locatePreseedScript(
                resourceURL: macOSDirectory,
                executableURL: cliBinary,
                parentAppPath: nil,
                currentDirectoryURL: emptyDirectory,
                fallbackAppURLs: []
            )?.standardizedFileURL == bundledScript.standardizedFileURL
        )

        // 3. Shortcut host lookup via BlackwineParentAppPath
        #expect(
            FEXAOTService.locatePreseedScript(
                resourceURL: emptyDirectory,
                executableURL: nil,
                parentAppPath: appBundle.path,
                currentDirectoryURL: emptyDirectory,
                fallbackAppURLs: []
            )?.standardizedFileURL == bundledScript.standardizedFileURL
        )

        // 4. Dev checkout lookup from app/ subdirectory
        let repoRoot = temporaryDirectory.appendingPathComponent("repo", isDirectory: true)
        let repoAppDirectory = repoRoot.appendingPathComponent("app", isDirectory: true)
        let repoScript = repoRoot.appendingPathComponent("scripts/fex-preseed-pdata.py")
        try fileManager.createDirectory(at: repoAppDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: repoScript.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/usr/bin/env python3\n".utf8).write(to: repoScript)
        #expect(
            FEXAOTService.locatePreseedScript(
                resourceURL: emptyDirectory,
                executableURL: nil,
                parentAppPath: nil,
                currentDirectoryURL: repoAppDirectory,
                fallbackAppURLs: []
            )?.standardizedFileURL == repoScript.standardizedFileURL
        )
    }

    @Test("runNow passes --prefix, --cache-dir, and executable to preseed script and compiles generated codemap")
    func preseedInvocationPassesExpectedFlags() async throws {
        let fileManager = FileManager.default
        let temporaryDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("bw-fex-preseed-args-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: temporaryDirectory) }

        let compilerLog = temporaryDirectory.appendingPathComponent("compiler.args")
        let wineScript = """
        #!/bin/sh
        printf '%s\n' "$@" > "\(compilerLog.path)"
        exit 0
        """
        let (runtime, prefix, cacheDirectory) = try makeMockRuntimeAndPrefix(
            root: temporaryDirectory,
            scriptBody: wineScript,
            seedPendingCodemap: false
        )

        let gameExecutable = prefix.driveC.appendingPathComponent("game/demo.exe")
        try fileManager.createDirectory(at: gameExecutable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeMinimalPE64(to: gameExecutable)

        let fakeScript = temporaryDirectory.appendingPathComponent("fex-preseed-pdata.py")
        try Data("# stub\n".utf8).write(to: fakeScript)

        let recordedArgumentsFile = temporaryDirectory.appendingPathComponent("python.args")
        let fakePython = temporaryDirectory.appendingPathComponent("fake-python3.sh")
        let fakePythonBody = """
        #!/bin/sh
        printf '%s\n' "$@" > "\(recordedArgumentsFile.path)"
        mkdir -p "\(cacheDirectory.path)/codemap/new"
        printf 'preseeded' > "\(cacheDirectory.path)/codemap/new/demo.preseed.bin"
        exit 0
        """
        try fakePythonBody.write(to: fakePython, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakePython.path)

        let service = FEXAOTService(
            cacheDirectory: cacheDirectory,
            compilerTimeoutSeconds: 10,
            pythonExecutable: fakePython,
            preseedScriptURL: fakeScript
        )

        await service.runNow(prefix: prefix, runtime: runtime, targetExecutable: gameExecutable)

        let expectedArguments = FEXAOTService.preseedArguments(
            script: fakeScript,
            executable: gameExecutable,
            prefix: prefix,
            cacheDirectory: cacheDirectory
        )
        #expect(expectedArguments == [
            fakeScript.path,
            "--prefix", prefix.path.path,
            "--cache-dir", cacheDirectory.path,
            gameExecutable.path,
        ])

        let actualArguments = try String(contentsOf: recordedArgumentsFile, encoding: .utf8)
            .split(separator: "\n")
            .map(String.init)
        #expect(actualArguments == expectedArguments)
        #expect(await service.lastPreseedError == nil)

        if case .completed = await service.state {
            // Expected completion after pre-seeded codemap is compiled.
        } else {
            Issue.record("Expected completed state, got \(await service.state)")
        }

        let compilerArguments = try String(contentsOf: compilerLog, encoding: .utf8)
            .split(separator: "\n")
            .map(String.init)
        #expect(compilerArguments.last == "process-all")
    }

    @Test("runNow surfaces preseed exit code and stderr instead of failing silently")
    func preseedFailureIsSurfaced() async throws {
        let fileManager = FileManager.default
        let temporaryDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("bw-fex-preseed-fail-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: temporaryDirectory) }

        let (runtime, prefix, cacheDirectory) = try makeMockRuntimeAndPrefix(
            root: temporaryDirectory,
            scriptBody: "#!/bin/sh\nexit 0\n",
            seedPendingCodemap: false
        )

        let gameExecutable = prefix.driveC.appendingPathComponent("broken.exe")
        try writeMinimalPE64(to: gameExecutable)

        let fakeScript = temporaryDirectory.appendingPathComponent("fex-preseed-pdata.py")
        try Data("# stub\n".utf8).write(to: fakeScript)

        let fakePython = temporaryDirectory.appendingPathComponent("failing-python3.sh")
        let fakePythonBody = """
        #!/bin/sh
        echo "error: invalid PE image" >&2
        exit 2
        """
        try fakePythonBody.write(to: fakePython, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakePython.path)

        let service = FEXAOTService(
            cacheDirectory: cacheDirectory,
            compilerTimeoutSeconds: 10,
            pythonExecutable: fakePython,
            preseedScriptURL: fakeScript
        )

        await service.runNow(prefix: prefix, runtime: runtime, targetExecutable: gameExecutable)

        let lastError = await service.lastPreseedError
        #expect(lastError?.contains("exit 2") == true)
        #expect(lastError?.contains("error: invalid PE image") == true)

        if case .failed(let message) = await service.state {
            #expect(message.contains("exit 2"))
            #expect(message.contains("error: invalid PE image"))
        } else {
            Issue.record("Expected failed state when pre-seeding fails with no pending/ready codemaps, got \(await service.state)")
        }
    }

    @Test("missing Python 3 on clean macOS skips Step 1 non-fatally and still recompiles ready codemaps")
    func missingPythonSkipsNonFatallyAndStillCompilesReadyCodemaps() async throws {
        let fileManager = FileManager.default
        let temporaryDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("bw-fex-no-python-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: temporaryDirectory) }

        let compilerRanMarker = temporaryDirectory.appendingPathComponent("compiler.ran")
        let wineScript = """
        #!/bin/sh
        printf 'ran' > "\(compilerRanMarker.path)"
        exit 0
        """
        let (runtime, prefix, cacheDirectory) = try makeMockRuntimeAndPrefix(
            root: temporaryDirectory,
            scriptBody: wineScript,
            seedPendingCodemap: false
        )
        let gameExecutable = prefix.driveC.appendingPathComponent("game64.exe")
        try writeMinimalPE64(to: gameExecutable)

        let fakeScript = temporaryDirectory.appendingPathComponent("fex-preseed-pdata.py")
        try Data("# stub\n".utf8).write(to: fakeScript)

        let service = FEXAOTService(
            cacheDirectory: cacheDirectory,
            compilerTimeoutSeconds: 10,
            pythonSearchCandidates: [],
            preseedScriptURL: fakeScript
        )

        // 1. With no pending/ready codemaps, missing Python 3 should report .skipped (not .failed).
        await service.runNow(prefix: prefix, runtime: runtime, targetExecutable: gameExecutable)
        #expect(await service.lastPreseedError == nil)
        if case .skipped = await service.state {
            // Expected non-fatal skip when Python 3 is unavailable.
        } else {
            Issue.record("Expected skipped state when Python 3 is missing and cache is empty, got \(await service.state)")
        }

        // 2. With existing ready codemaps, missing Python 3 must NOT block FEXOfflineCompiler64.exe.
        let readyDirectory = cacheDirectory.appendingPathComponent("codemap/ready", isDirectory: true)
        try fileManager.createDirectory(at: readyDirectory, withIntermediateDirectories: true)
        try Data("ready".utf8).write(to: readyDirectory.appendingPathComponent("othergame.exe-0000000000000001"))

        await service.runNow(prefix: prefix, runtime: runtime, targetExecutable: gameExecutable)
        #expect(await service.lastPreseedError == nil)
        #expect(fileManager.fileExists(atPath: compilerRanMarker.path))
        if case .completed = await service.state {
            // Expected completion after recompiling ready codemaps.
        } else {
            Issue.record("Expected completed state when ready codemaps exist without Python 3, got \(await service.state)")
        }
    }

    @Test("real fex-preseed-pdata.py generates a .preseed.bin codemap for PE64 and skips x86 PE32")
    func realPreseedScriptGeneratesCodemapAndSkipsX86() async throws {
        let fileManager = FileManager.default
        let temporaryDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("bw-fex-preseed-e2e-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: temporaryDirectory) }

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // BlackwineCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // app
            .deletingLastPathComponent() // repo root
        let realScript = try #require(
            FEXAOTService.locatePreseedScript(
                resourceURL: nil,
                executableURL: nil,
                parentAppPath: nil,
                currentDirectoryURL: repoRoot,
                fallbackAppURLs: []
            )
        )
        let python3 = try #require(FEXAOTService.locatePython3())
        #expect(python3.path != "/usr/bin/python3")

        let (runtime, prefix, cacheDirectory) = try makeMockRuntimeAndPrefix(
            root: temporaryDirectory,
            scriptBody: "#!/bin/sh\nexit 0\n",
            seedPendingCodemap: false
        )

        // 32-bit x86 PE should skip .pdata pre-seeding cleanly without error.
        let x86Executable = prefix.driveC.appendingPathComponent("legacy32.exe")
        try writeMinimalPE64(to: x86Executable, machine: 0x014C)

        let service = FEXAOTService(
            cacheDirectory: cacheDirectory,
            compilerTimeoutSeconds: 10,
            pythonExecutable: python3,
            preseedScriptURL: realScript
        )

        await service.runNow(prefix: prefix, runtime: runtime, targetExecutable: x86Executable)
        #expect(await service.lastPreseedError == nil)
        if case .skipped = await service.state {
            // Expected: no pre-seed for x86 PE32 and no pending codemaps.
        } else {
            Issue.record("Expected skipped state for x86 PE32, got \(await service.state)")
        }

        // 64-bit x64 PE should produce a .preseed.bin codemap and run offline compiler.
        let x64Executable = prefix.driveC.appendingPathComponent("game64.exe")
        try writeMinimalPE64(to: x64Executable, machine: 0x8664)

        await service.runNow(prefix: prefix, runtime: runtime, targetExecutable: x64Executable)
        #expect(await service.lastPreseedError == nil)

        let newCodemapDirectory = cacheDirectory.appendingPathComponent("codemap/new", isDirectory: true)
        let preseedFiles = try fileManager.contentsOfDirectory(at: newCodemapDirectory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasSuffix(".preseed.bin") }
        #expect(preseedFiles.count == 1)

        if case .completed = await service.state {
            // Expected completion after real pre-seed script generated codemap.
        } else {
            Issue.record("Expected completed state after real PE64 pre-seed, got \(await service.state)")
        }

        // Moving the preseed into codemap/ready (simulating a compiled game with DLL deps) must prevent re-preseeding.
        let readyCodemapDirectory = cacheDirectory.appendingPathComponent("codemap/ready", isDirectory: true)
        try fileManager.createDirectory(at: readyCodemapDirectory, withIntermediateDirectories: true)
        let generatedName = try #require(preseedFiles.first?.lastPathComponent)
        let readyName = generatedName.replacingOccurrences(of: ".preseed.bin", with: "")
        let readyCodemap = readyCodemapDirectory.appendingPathComponent(readyName)
        try fileManager.removeItem(at: preseedFiles[0])
        try Data("ready-with-dll-deps".utf8).write(to: readyCodemap)

        await service.runNow(prefix: prefix, runtime: runtime, targetExecutable: x64Executable)
        #expect(await service.lastPreseedError == nil)
        let preseedFilesAfterReady = try fileManager.contentsOfDirectory(at: newCodemapDirectory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasSuffix(".preseed.bin") }
        #expect(preseedFilesAfterReady.isEmpty)
        #expect((try? String(contentsOf: readyCodemap, encoding: .utf8)) == "ready-with-dll-deps")

        // Pending runtime codemap in codemap/new must also prevent .preseed.bin from overwriting its DLL deps.
        try fileManager.removeItem(at: readyCodemap)
        let runtimeCodemap = newCodemapDirectory.appendingPathComponent("\(readyName).12345.bin")
        try Data("runtime-with-dll-deps".utf8).write(to: runtimeCodemap)

        await service.runNow(prefix: prefix, runtime: runtime, targetExecutable: x64Executable)
        #expect(await service.lastPreseedError == nil)
        let preseedFilesAfterPending = try fileManager.contentsOfDirectory(at: newCodemapDirectory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasSuffix(".preseed.bin") }
        #expect(preseedFilesAfterPending.isEmpty)

        // Packed PE (0 RVAs) and non-ASCII path must skip cleanly without writing an empty .preseed.bin.
        try fileManager.removeItem(at: runtimeCodemap)
        let nonAsciiExecutable = prefix.driveC.appendingPathComponent("juegos-ñ/demo64.exe")
        try fileManager.createDirectory(at: nonAsciiExecutable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeMinimalPE64(to: nonAsciiExecutable, machine: 0x8664)
        await service.runNow(prefix: prefix, runtime: runtime, targetExecutable: nonAsciiExecutable)
        #expect(await service.lastPreseedError == nil)
        let preseedAfterNonAscii = try fileManager.contentsOfDirectory(at: newCodemapDirectory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasSuffix(".preseed.bin") }
        #expect(preseedAfterNonAscii.isEmpty)

        let packedExecutable = prefix.driveC.appendingPathComponent("packed64.exe")
        try writeMinimalPE64(to: packedExecutable, machine: 0x8664)
        var packedData = try Data(contentsOf: packedExecutable)
        // Zero out .text rawSize (section 0 at 0x80 + 24 + 0xF0 + 16 = 0x198) to simulate a packed PE with 0 RVAs.
        for offset in 0x198..<0x19C { packedData[offset] = 0 }
        try packedData.write(to: packedExecutable)
        await service.runNow(prefix: prefix, runtime: runtime, targetExecutable: packedExecutable)
        #expect(await service.lastPreseedError == nil)
        let preseedAfterPacked = try fileManager.contentsOfDirectory(at: newCodemapDirectory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasSuffix(".preseed.bin") }
        #expect(preseedAfterPacked.isEmpty)
    }

    @Test("runNow skips pre-seeding when offline compiler is missing and direct runNow cancels before Step 2")
    func missingCompilerSkipsPreseedAndDirectCancelStopsBeforeCompiler() async throws {
        let fileManager = FileManager.default
        let temporaryDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("bw-fex-order-cancel-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: temporaryDirectory) }

        let preseedRanMarker = temporaryDirectory.appendingPathComponent("preseed.ran")
        let compilerRanMarker = temporaryDirectory.appendingPathComponent("compiler.ran")
        let fakeScript = temporaryDirectory.appendingPathComponent("fex-preseed-pdata.py")
        try Data("# stub\n".utf8).write(to: fakeScript)

        let fakePython = temporaryDirectory.appendingPathComponent("slow-python3.sh")
        let fakePythonBody = """
        #!/bin/sh
        printf 'ran' > "\(preseedRanMarker.path)"
        exec /bin/sleep 30
        """
        try fakePythonBody.write(to: fakePython, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakePython.path)

        let wineBody = """
        #!/bin/sh
        printf 'ran' > "\(compilerRanMarker.path)"
        exit 0
        """
        let (runtime, prefix, cacheDirectory) = try makeMockRuntimeAndPrefix(
            root: temporaryDirectory,
            scriptBody: wineBody,
            seedPendingCodemap: true
        )
        let gameExecutable = prefix.driveC.appendingPathComponent("game64.exe")
        try writeMinimalPE64(to: gameExecutable, machine: 0x8664)

        // 1. Missing offline compiler must skip immediately without invoking Python.
        let compilerPath = runtime.aarch64WindowsDir.appendingPathComponent("FEXOfflineCompiler64.exe")
        try fileManager.removeItem(at: compilerPath)
        let service = FEXAOTService(
            cacheDirectory: cacheDirectory,
            compilerTimeoutSeconds: 10,
            pythonExecutable: fakePython,
            preseedScriptURL: fakeScript
        )
        await service.runNow(prefix: prefix, runtime: runtime, targetExecutable: gameExecutable)
        #expect(!fileManager.fileExists(atPath: preseedRanMarker.path))
        if case .skipped = await service.state {
            // Expected skip when FEXOfflineCompiler64.exe is absent.
        } else {
            Issue.record("Expected skipped state when offline compiler is missing, got \(await service.state)")
        }

        // 2. Cancelling a direct runNow() during Step 1 must not log exit 15 or start Step 2.
        try Data("stub".utf8).write(to: compilerPath)
        let directRunTask = Task {
            await service.runNow(prefix: prefix, runtime: runtime, targetExecutable: gameExecutable)
        }
        for _ in 0..<60 {
            if fileManager.fileExists(atPath: preseedRanMarker.path) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(fileManager.fileExists(atPath: preseedRanMarker.path))

        await service.cancelIfRunning()
        await directRunTask.value

        #expect(await service.lastPreseedError == nil)
        #expect(await service.state == .idle)
        #expect(!fileManager.fileExists(atPath: compilerRanMarker.path))

        // 3. Overlapping runNow() terminates the prior active process and prevents the cancelled prior task from clobbering the newer state.
        try? fileManager.removeItem(at: preseedRanMarker)
        let firstRunTask = Task {
            await service.runNow(prefix: prefix, runtime: runtime, targetExecutable: gameExecutable)
        }
        for _ in 0..<60 {
            if fileManager.fileExists(atPath: preseedRanMarker.path) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(fileManager.fileExists(atPath: preseedRanMarker.path))

        let secondRunTask = Task {
            await service.runNow(prefix: prefix, runtime: runtime, targetExecutable: nil)
        }
        firstRunTask.cancel()
        await secondRunTask.value
        await firstRunTask.value

        #expect(fileManager.fileExists(atPath: compilerRanMarker.path))
        if case .completed = await service.state {
            // Newer runNow() completed and was not overwritten to .idle by the cancelled first run.
        } else {
            Issue.record("Expected completed state from newer overlapping runNow, got \(await service.state)")
        }
    }

    @Test("cancelIfRunning interrupts an active AOT compilation immediately without deadlocking the actor")
    func cancelIfRunningDoesNotDeadlock() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("bw-fex-cancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let marker = tmp.appendingPathComponent("started")
        let script = """
        #!/bin/sh
        printf '%s' "$WINE_NO_WAIT_WINDOW:$BLACKWINE_NO_DOCK" > "\(marker.path)"
        exec /bin/sleep 30
        """
        let (runtime, prefix, cacheDir) = try makeMockRuntimeAndPrefix(root: tmp, scriptBody: script)
        let service = FEXAOTService(cacheDirectory: cacheDir, compilerTimeoutSeconds: 30)

        await service.scheduleCompilation(prefix: prefix, runtime: runtime, debounceSeconds: 0)

        // Wait until the background process has actually launched.
        for _ in 0..<60 {
            if FileManager.default.fileExists(atPath: marker.path) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(FileManager.default.fileExists(atPath: marker.path))
        #expect((try? String(contentsOf: marker, encoding: .utf8)) == "1:1")

        let start = ContinuousClock.now
        await service.cancelIfRunning()
        let elapsed = ContinuousClock.now - start

        #expect(elapsed < .seconds(2))
    }

    @Test("hung AOT compiler process is terminated automatically when compilerTimeoutSeconds expires")
    func hungCompilerTimesOut() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("bw-fex-timeout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let script = """
        #!/bin/sh
        exec /bin/sleep 30
        """
        let (runtime, prefix, cacheDir) = try makeMockRuntimeAndPrefix(root: tmp, scriptBody: script)
        let service = FEXAOTService(cacheDirectory: cacheDir, compilerTimeoutSeconds: 0.4)

        let start = ContinuousClock.now
        await service.runNow(prefix: prefix, runtime: runtime)
        let elapsed = ContinuousClock.now - start

        #expect(elapsed < .seconds(3))
        if case .failed = await service.state {
            // Expected non-zero exit status after timeout termination.
        } else {
            Issue.record("Expected failed state after timeout, got \(await service.state)")
        }
    }
}
