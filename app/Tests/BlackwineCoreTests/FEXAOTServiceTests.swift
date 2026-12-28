// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import BlackwineCore

@Suite("FEXAOTService cancellation and timeout")
struct FEXAOTServiceTests {
    private func makeMockRuntimeAndPrefix(
        root: URL,
        scriptBody: String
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
        try Data("codemap".utf8).write(to: newCodemap.appendingPathComponent("sample.bin"))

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
