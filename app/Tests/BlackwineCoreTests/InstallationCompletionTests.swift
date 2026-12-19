// SPDX-License-Identifier: GPL-3.0-or-later

@testable import BlackwineCore
import Testing

@Suite("InstallationCompletion")
struct InstallationCompletionTests {
    private func process(_ path: String, pid: Int32 = 10) -> WinePrefixProcess {
        WinePrefixProcess(pid: pid, executablePath: "/wine", commandLine: path, winePrefix: "/prefix")
    }

    private let steamPath = "Program Files (x86)/Steam/Steam.exe"
    private var steam: WinePrefixProcess { process("\"C:/\(steamPath)\" -silent") }
    private var helper: WinePrefixProcess {
        process(#"C:\Program Files (x86)\Steam\bin\cef\steamwebhelper.exe --type=renderer"#, pid: 11)
    }

    private var target: ExecutableCandidate {
        ExecutableCandidate(relativePath: steamPath, score: 120, machine: .x86, subsystem: .gui,
                            fromStartMenuShortcut: true, shortcutName: "Steam")
    }

    @Test func persistentClientNeedsMatchingShortcut() throws {
        var monitor = InstallationMonitor()
        let processes = [steam, helper, process("services.exe")]
        for _ in 0..<4 { #expect(monitor.observe(processes) == nil) }
        let observed = monitor.observe(processes)
        let phase = try #require(observed)
        var other = target
        other.relativePath = "Temp/Steam.exe"
        var unlinked = target
        unlinked.fromStartMenuShortcut = false
        #expect(try phase.resolve([other, unlinked]) == nil)
        let resolved = try phase.resolve([other, target])
        let result = try #require(resolved)
        #expect(result.clientRunning)
        #expect(result.candidate == target)
        #expect(!monitor.matches(phase, processes + [process("setup.exe")]))
    }

    @Test func childStagesRestartGraceEvenWithoutPipes() throws {
        var monitor = InstallationMonitor()
        for _ in 0..<4 { #expect(monitor.observe([]) == nil) }
        for child in ["C:/windows/system32/msiexec.exe", "C:/Temp/stage2.exe", "rundll32.exe"] {
            for _ in 0..<7 { #expect(monitor.observe([steam, helper, process(child)]) == nil) }
        }
        for _ in 0..<4 { #expect(monitor.observe([steam]) == nil) }
        for _ in 0..<4 { #expect(monitor.observe([]) == nil) }
        let observed = monitor.observe([])
        let phase = try #require(observed)
        #expect(try phase.resolve([target])?.clientRunning == false)
        var rejected = target
        rejected.score = -100
        #expect(throws: BlackwineError.self) { try phase.resolve([rejected]) }
        #expect(throws: BlackwineError.self) { try phase.resolve([]) }
    }

    @Test func helpersAloneOrFromAnotherDirectoryCannotComplete() {
        for group in [[helper], [steam, process("C:/Temp/steamwebhelper.exe")], [process("steam.exe")]] {
            var monitor = InstallationMonitor()
            for _ in 0..<7 { #expect(monitor.observe(group) == nil) }
        }
    }

    @Test func lateChildInvalidatesScanAndReturnsOnceWithClientStillRunning() async throws {
        var ticks = 0
        var scans = 0
        let result = try await AppInstaller.detectCompletion(
            tick: {
                ticks += 1
                if ticks > 12 { throw CancellationError() }
            },
            processes: {
                if ticks == 5 && scans == 1 { return [process("C:/Temp/stage2.exe")] }
                if ticks == 7 { return nil } // Failed enumeration breaks the stable interval.
                return [steam, helper]
            },
            scan: {
                scans += 1
                return [target]
            }
        )
        #expect(ticks == 12)
        #expect(scans == 2)
        #expect(result.clientRunning)
        #expect(result.candidate == target)
    }

    @Test func onlySuccessfulRootCanStartDetection() throws {
        try AppInstaller.validateSetupExit(.exited(code: 0))
        for state: LaunchState in [.exited(code: 1), .terminatedBySignal(9), .failed("setup"), .running(pid: 1), .idle] {
            #expect(throws: BlackwineError.self) { try AppInstaller.validateSetupExit(state) }
        }
    }

    @Test func restartAtSamePathRequiresFreshIntervalButHelpersCanChurn() throws {
        var monitor = InstallationMonitor()
        let restarted = process(steam.commandLine, pid: 22)
        for _ in 0..<4 { #expect(monitor.observe([steam]) == nil) }
        for pid: Int32 in 30...33 {
            #expect(monitor.observe([restarted, process(helper.commandLine, pid: pid)]) == nil)
        }
        let observed = monitor.observe([helper, restarted])
        let phase = try #require(observed)
        #expect(!monitor.matches(phase, [steam, helper]))
        #expect(monitor.matches(phase, [restarted]))
    }

    @Test func partialInstallWithOnlyHelpersFails() throws {
        let partial = ["Steam/bin/cef/steamwebhelper.exe", "EA/EABackgroundService.exe", "Steam/SteamService.exe"]
            .map { path in
                var item = target
                item.relativePath = path
                return item
            }
        let idle = InstallationMonitor.Phase.idle
        #expect(throws: BlackwineError.self) { try idle.resolve(partial) }
        #expect(try idle.resolve(partial + [target])?.candidate == target)
    }

    @Test func ambiguousClientsAndMisleadingPathsKeepWaiting() {
        for extra in ["C:/Temp/Steam.exe", "C:/EA/EADesktop.exe", "Z:/Steam/Steam.exe",
                      "C:/Program Files (x86)/Steam/bin/../steamwebhelper.exe", "C:/Temp/setup.exe /run Steam.exe"] {
            var monitor = InstallationMonitor()
            for _ in 0..<8 { #expect(monitor.observe([steam, process(extra, pid: 42)]) == nil) }
        }
    }

    @Test func missingOrInvalidShortcutCanBecomeUsableLater() async throws {
        var ticks = 0
        var scans = 0
        let result = try await AppInstaller.detectCompletion(
            tick: {
                ticks += 1
                if ticks > 15 { throw CancellationError() }
            },
            processes: { [steam] },
            scan: {
                scans += 1
                if scans == 1 { return [] }
                var item = target
                if scans == 2 { item.subsystem = .console }
                return [item]
            }
        )
        #expect(ticks == 15)
        #expect(scans == 3)
        #expect(result.candidate == target)
        #expect(result.clientRunning)
    }

    @Test func clientExitDuringScanRequiresNewIdleScan() async throws {
        var ticks = 0
        var scans = 0
        let result = try await AppInstaller.detectCompletion(
            tick: {
                ticks += 1
                if ticks > 10 { throw CancellationError() }
            },
            processes: { scans == 0 ? [steam] : [] },
            scan: {
                scans += 1
                return [target]
            }
        )
        #expect(scans == 2)
        #expect(ticks == 10)
        #expect(!result.clientRunning)
    }

    @Test func cancellationDuringScanCannotReturnSuccess() async {
        let candidate = target
        let task = Task {
            try await AppInstaller.detectCompletion(
                tick: {},
                processes: { [] },
                scan: {
                    withUnsafeCurrentTask { $0?.cancel() }
                    return [candidate]
                }
            )
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func failuresPreserveDiagnosticDetails() {
        for (state, detail) in [(LaunchState.exited(code: 37), "37"), (.terminatedBySignal(9), "9"),
                                (.failed("setup unavailable"), "setup unavailable")] {
            do {
                try AppInstaller.validateSetupExit(state)
                Issue.record("Unexpected success")
            } catch {
                #expect(error.localizedDescription.contains(detail))
            }
        }
    }
}
