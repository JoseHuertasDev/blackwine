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

    public var errorDescription: String? {
        switch self {
        case .runtimeUnavailable(let msg):
            return msg
        case .runtimeNotArm64(let path):
            return "El binario \(path) no es ARM64 nativo. blackwine nunca usa Rosetta 2."
        case .entitlementsBlocked(let detail):
            return "macOS bloqueó el cargador ARM64 de Wine (AMFI/entitlement cross-architecture). \(detail)"
        case .executableNotFound(let path):
            return "No se encontró el ejecutable: \(path)"
        case .notAWindowsExecutable(let path):
            return "\(path) no es un ejecutable de Windows (.exe) válido."
        case .unsupportedExecutableArchitecture(let arch):
            return "Arquitectura PE no soportada: \(arch)."
        case .prefixNotInitialized(let name):
            return "El entorno \(name) todavía no se inicializó."
        case .prefixNotFound:
            return "No se encontró el entorno de la aplicación."
        case .launchFailed(let msg):
            return msg
        case .installFailed(let msg):
            return msg
        case .iconExtractionFailed(let msg):
            return "No se pudo extraer el ícono PE: \(msg)"
        case .shortcutFailed(let msg):
            return "No se pudo generar el lanzador .app: \(msg)"
        case .persistenceFailed(let msg):
            return "Error al guardar datos: \(msg)"
        case .invalidEnvironmentKey(let key):
            return "Variable de entorno inválida: \(key)"
        case .blockedEnvironmentKey(let key):
            return "Variable de entorno restringida por seguridad: \(key)"
        case .alreadyRunning:
            return "Esta aplicación ya está en ejecución."
        }
    }
}
