// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation

public enum SessionOutcomeKind: String, Codable, CaseIterable, Sendable {
    case cleanExit
    case crash
    case deviceLost
    case outOfMemory
    case missingDLL
    case antiCheat
    case hang
    case failed
}

public struct CrashAnalysis: Equatable, Sendable {
    public let outcome: SessionOutcomeKind
    public let title: String
    public let detail: String
    public let suggestion: String
    public let exceptionCode: String?
    public let missingModule: String?
    public let signatureHash: String?
    public let redactedLogTail: String

    public init(
        outcome: SessionOutcomeKind,
        title: String,
        detail: String,
        suggestion: String,
        exceptionCode: String?,
        missingModule: String?,
        signatureHash: String?,
        redactedLogTail: String
    ) {
        self.outcome = outcome
        self.title = title
        self.detail = detail
        self.suggestion = suggestion
        self.exceptionCode = exceptionCode
        self.missingModule = missingModule
        self.signatureHash = signatureHash
        self.redactedLogTail = redactedLogTail
    }
}

public enum CrashAnalyzer {
    private static let maxTailChars = 24_000

    public static func analyze(
        logText: String,
        launchState: LaunchState,
        stopWasRequested: Bool = false,
        managedHost: Bool = false,
        homePath: String = LogRedactor.homePath,
        username: String = NSUserName(),
        language: ResolvedLanguage? = nil
    ) -> CrashAnalysis {
        let redacted = LogRedactor.redact(logText, homePath: homePath, username: username)
        let redactedTail = String(redacted.suffix(maxTailChars))

        // Only the signals used by the quit path are expected. Keep independent
        // fault evidence (DLL, device loss, access violation, other signals).
        let quitStatus: Bool
        switch launchState {
        case .terminatedBySignal(let signal): quitStatus = signal == SIGTERM || signal == SIGKILL
        case .exited(let code): quitStatus = managedHost && (code == 128 + SIGTERM || code == 128 + SIGKILL)
        default: quitStatus = false
        }
        if stopWasRequested && quitStatus {
            let evidence = redacted.replacingOccurrences(
                of: #"(?i)\bsignal\s+(9|15)\b"#, with: "", options: .regularExpression
            )
            return analyze(logText: evidence, launchState: .exited(code: 0),
                           homePath: homePath, username: username, language: language)
        }

        // Qt probes optional image plugins. An unavailable SVG reader can be harmless
        // on a successful exit. Keep the diagnostic in the log and retain other errors.
        let imports: String
        if launchState == .exited(code: 0), redacted.localizedCaseInsensitiveContains("Qt5Svg.dll") {
            imports = redacted.replacingOccurrences(
                of: #"(?i)err:module:import_dll\s+Library\s+Qt5Svg\.dll\s+\(which is needed by L"[^"\r\n]*[\\/]+imageformats[\\/]+qsvg\.dll"\) not found"#,
                with: "", options: .regularExpression
            )
        } else {
            imports = redacted
        }
        let detectedModule = extractMissingDLL(in: imports)
        let detectedCode = extractExceptionCode(in: redacted, launchState: launchState)

        let outcome: SessionOutcomeKind
        let matchedKeyLine: String?

        if let line = firstMatchingLine(
            pattern: #"(?i)EasyAntiCheat|BattlEye|BEService|vgk\.sys"#,
            in: redacted
        ) {
            outcome = .antiCheat
            matchedKeyLine = line
        } else if let line = firstMatchingLine(
            pattern: #"(?i)DXGI_ERROR_DEVICE_REMOVED|DXGI_ERROR_DEVICE_HUNG|DXGI_ERROR_DEVICE_RESET|DEVICE_REMOVED|device removed"#,
            in: redacted
        ) {
            outcome = .deviceLost
            matchedKeyLine = line
        } else if let line = firstMatchingLine(
            pattern: #"(?i)E_OUTOFMEMORY|0xc0000017|out of video memory|out of memory"#,
            in: redacted
        ) {
            outcome = .outOfMemory
            matchedKeyLine = line
        } else if let line = firstMatchingLine(
            pattern: #"(?i)Library\s+\S+\.dll\b[^\r\n]*not found|err:module:import_dll"#,
            in: imports
        ) {
            outcome = .missingDLL
            matchedKeyLine = line
        } else if let line = firstMatchingLine(
            pattern: #"(?i)wait timed out in thread"#,
            in: redacted
        ) {
            outcome = .hang
            matchedKeyLine = line
        } else if let line = firstMatchingLine(
            pattern: #"(?i)Unhandled page fault|Unhandled exception|EXCEPTION_ACCESS_VIOLATION|0xc0000005|0xc0000409|0xe06d7363|0xc00000fd|\bsignal\s+(11|6|9|4)\b"#,
            in: redacted
        ) {
            outcome = .crash
            matchedKeyLine = line
        } else {
            switch launchState {
            case .exited(code: 0):
                outcome = .cleanExit
                matchedKeyLine = nil
            case .terminatedBySignal(let sig) where [11, 6, 9, 4].contains(Int(sig)):
                outcome = .crash
                matchedKeyLine = "signal \(sig)"
            case .failed(let msg) where msg.localizedCaseInsensitiveContains("timed out")
                || msg.localizedCaseInsensitiveContains("timeout"):
                outcome = .hang
                matchedKeyLine = msg
            default:
                outcome = .failed
                matchedKeyLine = nil
            }
        }

        let finalCode: String?
        if let detectedCode {
            finalCode = detectedCode
        } else if outcome == .crash, case .terminatedBySignal(let sig) = launchState {
            finalCode = "signal \(sig)"
        } else {
            finalCode = nil
        }

        let signatureHash: String?
        if outcome == .cleanExit {
            signatureHash = nil
        } else {
            signatureHash = computeSignatureHash(
                outcome: outcome,
                exceptionCode: finalCode,
                missingModule: detectedModule,
                keyLine: matchedKeyLine
            )
        }

        let copy = localizedCopy(
            outcome: outcome,
            exceptionCode: finalCode,
            missingModule: detectedModule,
            launchState: launchState,
            language: language
        )

        return CrashAnalysis(
            outcome: outcome,
            title: copy.title,
            detail: copy.detail,
            suggestion: copy.suggestion,
            exceptionCode: finalCode,
            missingModule: outcome == .missingDLL ? detectedModule : nil,
            signatureHash: signatureHash,
            redactedLogTail: redactedTail
        )
    }

    private static func localizedCopy(
        outcome: SessionOutcomeKind,
        exceptionCode: String?,
        missingModule: String?,
        launchState: LaunchState,
        language: ResolvedLanguage?
    ) -> (title: String, detail: String, suggestion: String) {
        switch outcome {
        case .cleanExit:
            return (
                title: L10n.t(
                    en: "Session ended normally",
                    es: "Sesión cerrada sin problemas",
                    language: language
                ),
                detail: L10n.t(
                    en: "The app closed with no errors.",
                    es: "La app cerró sin errores.",
                    language: language
                ),
                suggestion: ""
            )

        case .missingDLL:
            return (
                title: missingModule.map {
                    L10n.t(en: "Missing library \($0)", es: "Falta \($0)", language: language)
                } ?? L10n.t(
                    en: "Missing Windows DLL",
                    es: "Falta una DLL de Windows",
                    language: language
                ),
                detail: missingModule.map {
                    L10n.t(
                        en: "This app needs \($0), which is missing from its Windows environment.",
                        es: "Esta app necesita \($0), pero no está en su entorno de Windows.",
                        language: language
                    )
                } ?? L10n.t(
                    en: "A Windows DLL required to start this app is missing.",
                    es: "Falta una DLL de Windows para arrancar esta app.",
                    language: language
                ),
                suggestion: L10n.t(
                    en: "Install the matching redistributable (Visual C++ or DirectX) into the app's environment.",
                    es: "Instalá el paquete que la trae (Visual C++ o DirectX) en el entorno de la app.",
                    language: language
                )
            )

        case .deviceLost:
            return (
                title: L10n.t(
                    en: "GPU reset (device lost)",
                    es: "Se reinició la GPU",
                    language: language
                ),
                detail: L10n.t(
                    en: "The game lost connection to Metal (device removed or hung).",
                    es: "El juego perdió conexión con Metal (device removed/hung).",
                    language: language
                ),
                suggestion: L10n.t(
                    en: "Lower shadows or ray tracing, switch to Balanced, or turn off Frame Generation.",
                    es: "Bajá sombras o ray tracing, pasá a Balanceado o apagá Frame Generation.",
                    language: language
                )
            )

        case .outOfMemory:
            return (
                title: L10n.t(
                    en: "Out of RAM / GPU memory",
                    es: "Sin memoria RAM / GPU",
                    language: language
                ),
                detail: L10n.t(
                    en: "The app ran out of memory.",
                    es: "La app se quedó sin memoria.",
                    language: language
                ),
                suggestion: L10n.t(
                    en: "Close heavy background apps, lower texture quality, and turn on MetalFX.",
                    es: "Cerrá otras apps pesadas, bajá texturas y prendé MetalFX.",
                    language: language
                )
            )

        case .antiCheat:
            return (
                title: L10n.t(
                    en: "Blocked by kernel anti-cheat",
                    es: "Bloqueado por anti-cheat de kernel",
                    language: language
                ),
                detail: L10n.t(
                    en: "This game requires a Windows kernel anti-cheat driver (EAC, BattlEye, or Vanguard), which doesn't work on macOS.",
                    es: "Este juego exige un driver anti-cheat de Windows (EAC, BattlEye o Vanguard) que no funciona en macOS.",
                    language: language
                ),
                suggestion: L10n.t(
                    en: "Check if the game has an offline or anti-cheat-free launch option.",
                    es: "Fijate si el juego tiene modo offline o sin anti-cheat.",
                    language: language
                )
            )

        case .hang:
            return (
                title: L10n.t(
                    en: "App froze",
                    es: "La app dejó de responder",
                    language: language
                ),
                detail: L10n.t(
                    en: "A thread stopped responding and the app had to close.",
                    es: "Un hilo dejó de responder y hubo que cerrar la app.",
                    language: language
                ),
                suggestion: L10n.t(
                    en: "Check for leftover background processes or switch the sync mode (MSync) in app settings.",
                    es: "Revisá si quedó algún proceso colgado o probá cambiar MSync en las opciones de la app.",
                    language: language
                )
            )

        case .crash:
            return (
                title: L10n.t(
                    en: "The application crashed unexpectedly",
                    es: "La aplicación se cerró inesperadamente",
                    language: language
                ),
                detail: exceptionCode.map {
                    L10n.t(
                        en: "Fatal error (\($0)).",
                        es: "Error fatal (\($0)).",
                        language: language
                    )
                } ?? L10n.t(
                    en: "Fatal error while running.",
                    es: "Error fatal durante la ejecución.",
                    language: language
                ),
                suggestion: L10n.t(
                    en: "Try updating BlackWine or switching to Balanced.",
                    es: "Probá actualizar BlackWine o pasar a Balanceado.",
                    language: language
                )
            )

        case .failed:
            let detailText: String
            switch launchState {
            case .exited(let code):
                detailText = L10n.t(
                    en: "Exited with code \(code).",
                    es: "Cerró con código \(code).",
                    language: language
                )
            case .terminatedBySignal(let sig):
                detailText = L10n.t(
                    en: "Stopped by signal \(sig).",
                    es: "Cortada por señal \(sig).",
                    language: language
                )
            case .failed(let msg):
                detailText = L10n.t(
                    en: "Could not open: \(msg)",
                    es: "No pudo abrir: \(msg)",
                    language: language
                )
            case .idle, .running:
                detailText = L10n.t(
                    en: "Closed with an error.",
                    es: "Cerró con un error.",
                    language: language
                )
            }
            return (
                title: L10n.t(
                    en: "Closed with an error",
                    es: "Se cerró con error",
                    language: language
                ),
                detail: detailText,
                suggestion: L10n.t(
                    en: "Check the log below or make sure the game folder isn't missing files.",
                    es: "Mirá el registro abajo o fijate que no falten archivos en la carpeta.",
                    language: language
                )
            )
        }
    }

    private static func extractMissingDLL(in text: String) -> String? {
        let patterns = [
            #"(?i)Library\s+([^\s()"\\/:]+\.dll)\b[^\r\n]*not found"#,
            #"(?i)err:module:import_dll[^\r\n]*?\b([^\s"\\/:()]+\.dll)\b"#,
        ]
        for pattern in patterns {
            if let capture = firstCapture(pattern: pattern, in: text) {
                return capture
            }
        }
        return nil
    }

    private static func extractExceptionCode(in text: String, launchState: LaunchState) -> String? {
        let knownPattern = #"(?i)\b(0xc0000005|0xc0000409|0xe06d7363|0xc00000fd|0xc0000017|0x887a0005|0x887a0006|0x887a0007|0x8007000e)\b"#
        if let hex = firstCapture(pattern: knownPattern, in: text) {
            return hex.lowercased()
        }
        if let hex = firstCapture(pattern: #"(?i)Unhandled\s+(?:page\s+fault|exception)[^\r\n]*\((0x[0-9a-fA-F]{8})\)"#, in: text) {
            return hex.lowercased()
        }
        if let symbol = firstCapture(
            pattern: #"(?i)\b(EXCEPTION_ACCESS_VIOLATION|DXGI_ERROR_DEVICE_REMOVED|DXGI_ERROR_DEVICE_HUNG|DXGI_ERROR_DEVICE_RESET|E_OUTOFMEMORY)\b"#,
            in: text
        ) {
            return symbol.uppercased()
        }
        if let sig = firstCapture(pattern: #"(?i)\bsignal\s+(11|6|9|4)\b"#, in: text) {
            return "signal \(sig)"
        }
        if case .terminatedBySignal(let sig) = launchState {
            return "signal \(sig)"
        }
        return nil
    }

    private static func computeSignatureHash(
        outcome: SessionOutcomeKind,
        exceptionCode: String?,
        missingModule: String?,
        keyLine: String?
    ) -> String {
        var normalizedLine = (keyLine ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        normalizedLine = replaceRegex(#"^\[\s*\d+(?:\.\d+)?s\]\s*"#, in: normalizedLine, with: "")
        normalizedLine = replaceRegex(#"^[0-9a-fA-F]{4}:"#, in: normalizedLine, with: "")
        normalizedLine = replaceRegex(#"(?i)\bthread\s+[0-9a-fA-F]+\b"#, in: normalizedLine, with: "thread <tid>")
        normalizedLine = replaceRegex(#"0x[0-9a-fA-F]+"#, in: normalizedLine, with: "<addr>")
        if let exceptionCode, exceptionCode.hasPrefix("0x") {
            normalizedLine += "|code=\(exceptionCode.lowercased())"
        }

        let input = [
            outcome.rawValue,
            exceptionCode?.lowercased() ?? "",
            missingModule?.lowercased() ?? "",
            normalizedLine.lowercased(),
        ].joined(separator: "|")

        let digest = SHA256.hash(data: Data(input.utf8))
        let fullHex = digest.map { String(format: "%02x", $0) }.joined()
        return String(fullHex.prefix(16))
    }

    private static func firstMatchingLine(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        for line in text.split(whereSeparator: \.isNewline) {
            let s = String(line)
            let range = NSRange(s.startIndex..<s.endIndex, in: s)
            if regex.firstMatch(in: s, options: [], range: range) != nil {
                return s
            }
        }
        return nil
    }

    private static func firstCapture(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1,
              let captureRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[captureRange])
    }

    private static func replaceRegex(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}
