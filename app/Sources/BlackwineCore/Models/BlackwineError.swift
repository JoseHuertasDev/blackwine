// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum BlackwineError: Error, LocalizedError, Equatable, Sendable {
    case runtimeUnavailable(String)
    case runtimeNotArm64(path: String)
    case entitlementsBlocked(String)
    case executableNotFound(path: String)
    case notAWindowsExecutable(path: String)
    case unsupportedExecutableArchitecture(String)
    case prefixNotInitialized(name: String)
    case prefixNotFound
    case launchFailed(String)
    case installFailed(String)
    case iconExtractionFailed(String)
    case shortcutFailed(String)
    case persistenceFailed(String)
    case invalidEnvironmentKey(String)
    case blockedEnvironmentKey(String)
    case alreadyRunning
    case notFound(String)
    case invalidArgument(String)

    public var errorDescription: String? {
        switch self {
        case .runtimeUnavailable(let msg):
            return msg
        case .runtimeNotArm64(let path):
            return L10n.t(
                en: "\(path) is not native ARM64. BlackWine never uses Rosetta 2.",
                es: "El binario \(path) no es ARM64 nativo. BlackWine nunca usa Rosetta 2."
            )
        case .entitlementsBlocked(let detail):
            return L10n.t(
                en: "macOS blocked the ARM64 Wine loader (cross-architecture entitlement missing). \(detail)",
                es: "macOS bloqueó el cargador ARM64 de Wine (falta el entitlement cross-architecture). \(detail)"
            )
        case .executableNotFound(let path):
            return L10n.t(
                en: "Executable not found: \(path)",
                es: "No se encontró el ejecutable: \(path)"
            )
        case .notAWindowsExecutable(let path):
            return L10n.t(
                en: "\(path) is not a valid Windows executable (.exe).",
                es: "\(path) no es un ejecutable de Windows (.exe) válido."
            )
        case .unsupportedExecutableArchitecture(let arch):
            return L10n.t(
                en: "Unsupported PE architecture: \(arch).",
                es: "Arquitectura PE no compatible: \(arch)."
            )
        case .prefixNotInitialized(let name):
            return L10n.t(
                en: "Environment \(name) is not ready yet.",
                es: "El entorno \(name) todavía no se inicializó."
            )
        case .prefixNotFound:
            return L10n.t(
                en: "Could not find the app environment.",
                es: "No se encontró el entorno de la aplicación."
            )
        case .launchFailed(let msg):
            return msg
        case .installFailed(let msg):
            return msg
        case .iconExtractionFailed(let msg):
            return L10n.t(
                en: "Could not read PE icon: \(msg)",
                es: "No se pudo extraer el ícono PE: \(msg)"
            )
        case .shortcutFailed(let msg):
            return L10n.t(
                en: "Could not create .app shortcut: \(msg)",
                es: "No se pudo crear el acceso .app: \(msg)"
            )
        case .persistenceFailed(let msg):
            return L10n.t(
                en: "Could not save data: \(msg)",
                es: "No se pudieron guardar los datos: \(msg)"
            )
        case .invalidEnvironmentKey(let key):
            return L10n.t(
                en: "Invalid environment variable: \(key)",
                es: "Variable de entorno inválida: \(key)"
            )
        case .blockedEnvironmentKey(let key):
            return L10n.t(
                en: "Restricted environment variable: \(key)",
                es: "Variable de entorno restringida: \(key)"
            )
        case .alreadyRunning:
            return L10n.t(
                en: "This app is already running.",
                es: "Esta app ya está abierta."
            )
        case .notFound(let msg):
            return msg
        case .invalidArgument(let msg):
            return msg
        }
    }
}
