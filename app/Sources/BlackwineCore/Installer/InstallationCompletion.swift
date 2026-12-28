// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

extension AppInstaller {
    public struct InstallationResult: Sendable {
        public let candidate: ExecutableCandidate
        public let clientRunning: Bool
    }

    static func detectCompletion(
        tick: () async throws -> Void,
        processes: () -> [WinePrefixProcess]?,
        scan: () -> [ExecutableCandidate]
    ) async throws -> InstallationResult {
        var monitor = InstallationMonitor()
        while true {
            try await tick()
            try Task.checkCancellation()
            guard let current = processes() else {
                monitor = InstallationMonitor()
                continue
            }
            guard let phase = monitor.observe(current) else { continue }
            let candidates = scan()
            // A bootstrapper can start another stage while the filesystem is being scanned.
            guard let latest = processes(), monitor.matches(phase, latest) else {
                monitor = InstallationMonitor()
                continue
            }
            try Task.checkCancellation()
            if let result = try phase.resolve(candidates) { return result }
            monitor = InstallationMonitor()
        }
    }

    static func validateSetupExit(_ state: LaunchState) throws {
        switch state {
        case .exited(code: 0): return
        case .exited(let code):
            throw BlackwineError.installFailed(L10n.t(
                en: "Setup exited with code \(code).", es: "El instalador terminó con código \(code)."
            ))
        case .terminatedBySignal(let signal):
            throw BlackwineError.installFailed(L10n.t(
                en: "Setup stopped by signal \(signal).", es: "El instalador se detuvo por la señal \(signal)."
            ))
        case .failed(let message): throw BlackwineError.installFailed(message)
        case .idle, .running:
            throw BlackwineError.installFailed(L10n.t(
                en: "Setup has not finished.", es: "El instalador todavía no terminó."
            ))
        }
    }
}

/// Tracks the processes started during setup after successful root exit.
/// Neither pipe EOF nor the presence of a shortcut proves that setup finished.
struct InstallationMonitor {
    enum Phase: Equatable {
        case idle
        case client(path: String, pids: Set<Int32>)

        // A partial install can leave only a service or a browser subprocess behind.
        private func isLaunchTarget(_ candidate: ExecutableCandidate) -> Bool {
            let name = candidate.relativePath.lowercased().split(separator: "/").last.map(String.init) ?? ""
            return candidate.score >= 0 && !name.isEmpty && name != "steamwebhelper.exe"
                && !PrefixProcessInspector.backgroundServiceNames.contains(name)
        }

        func resolve(_ candidates: [ExecutableCandidate]) throws -> AppInstaller.InstallationResult? {
            switch self {
            case .idle:
                guard let best = candidates.first(where: isLaunchTarget) else {
                    throw BlackwineError.installFailed(L10n.t(
                        en: "Setup closed without adding a usable app.",
                        es: "El instalador cerró sin agregar una app válida."
                    ))
                }
                return .init(candidate: best, clientRunning: false)
            case .client(let path, _):
                guard let target = candidates.first(where: {
                    isLaunchTarget($0) && $0.fromStartMenuShortcut && $0.subsystem == .gui
                        && $0.relativePath.lowercased() == path
                }) else { return nil }
                return .init(candidate: target, clientRunning: true)
            }
        }
    }

    private var previous: Phase?
    private var count = 0

    mutating func observe(_ processes: [WinePrefixProcess]) -> Phase? {
        let next = phase(processes)
        count = next == previous ? count + 1 : 1
        previous = next
        return count >= 5 ? next : nil
    }

    func matches(_ expected: Phase, _ processes: [WinePrefixProcess]) -> Bool {
        phase(processes) == expected
    }

    private func phase(_ processes: [WinePrefixProcess]) -> Phase? {
        var client: String?
        var clientPIDs = Set<Int32>()
        var helpers: [String] = []
        for process in processes {
            let name = process.programName
            // The general launch heuristic ignores all of system32, including msiexec.
            if PrefixProcessInspector.backgroundServiceNames.contains(name),
               name != "rundll32.exe", name != "rundll32" { continue }
            let path = process.programPath.lowercased().replacingOccurrences(of: "\\", with: "/")
            let chars = Array(path)
            guard chars.count >= 4,
                  chars[0] >= "a", chars[0] <= "z",
                  chars[1] == ":", chars[2] == "/",
                  !path.split(separator: "/").contains("..") else { return nil }
            let relative = chars[0] == "c" ? String(path.dropFirst(3)) : path
            if name == "steamwebhelper.exe" {
                helpers.append(relative)
            } else {
                guard AppInstaller.knownGameLaunchers.contains(name),
                      client == nil || client == relative else { return nil }
                client = relative
                clientPIDs.insert(process.pid)
            }
        }
        if !helpers.isEmpty {
            guard let client, client.hasSuffix("/steam.exe") else { return nil }
            let bin = String(client.dropLast("steam.exe".count)) + "bin/"
            guard helpers.allSatisfy({ $0.hasPrefix(bin) }) else { return nil }
        }
        return client.map { .client(path: $0, pids: clientPIDs) } ?? .idle
    }
}
