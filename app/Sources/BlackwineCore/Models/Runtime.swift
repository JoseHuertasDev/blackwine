// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

public enum HostArchitecture: String, Codable, Sendable, CaseIterable {
    case arm64
    case x86_64
}

/// Apple Silicon generation detected from the host CPU/GPU brand string.
/// Used to select generation-appropriate DXMT/Mullion defaults (e.g. Metal 3 and
/// reduced register hoisting on M1/M2/M3 vs Metal 4 with full hoisting on M4+).
public enum AppleSiliconGeneration: String, Codable, Sendable, Equatable {
    case m1
    case m2
    case m3
    case m4OrNewer
    case unknown

    public var displayName: String {
        switch self {
        case .m1: return "Apple M1"
        case .m2: return "Apple M2"
        case .m3: return "Apple M3"
        case .m4OrNewer: return "Apple M4+"
        case .unknown: return "Apple Silicon"
        }
    }

    /// M1, M2, and M3 benefit from Metal 3 (avoiding Metal 4 MTLResidencySet churn)
    /// and disabling M4-tuned 32-register load hoisting plus enabling LLVM O2 on airconv.
    public var usesPreM4Tuning: Bool {
        switch self {
        case .m1, .m2, .m3: return true
        case .m4OrNewer, .unknown: return false
        }
    }

    public static func detect(brandString: String) -> AppleSiliconGeneration {
        let lower = brandString.lowercased()
        guard let range = lower.range(of: "apple m") else { return .unknown }
        let suffix = lower[range.upperBound...]
        let digits = suffix.prefix(while: { $0.isNumber })
        guard let gen = Int(digits) else { return .unknown }
        switch gen {
        case 1: return .m1
        case 2: return .m2
        case 3: return .m3
        case 4...: return .m4OrNewer
        default: return .unknown
        }
    }

    public static var current: AppleSiliconGeneration {
        var size: Int = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else {
            return .unknown
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 else {
            return .unknown
        }
        let brand = buffer.withUnsafeBufferPointer { ptr -> String in
            ptr.baseAddress.map { String(cString: $0) } ?? ""
        }
        return detect(brandString: brand)
    }
}

public enum RuntimeSource: String, Codable, Sendable {
    case environment
    case bundled
    case downloaded
    case devHome
    case custom

    public var displayName: String {
        switch self {
        case .environment:
            return "BLACKWINE_RUNTIME"
        case .bundled:
            return L10n.t(en: "Bundled in BlackWine.app", es: "Incluido en BlackWine.app")
        case .downloaded:
            return L10n.t(en: "Downloaded by BlackWine", es: "Descargado en BlackWine")
        case .devHome:
            return L10n.t(en: "Local (~/.blackwine/runtime)", es: "Local (~/.blackwine/runtime)")
        case .custom:
            return L10n.t(en: "Custom folder", es: "Carpeta personalizada")
        }
    }
}

public enum EntitlementProbeResult: Equatable, Sendable {
    case ok(wineVersion: String)
    case blockedByAMFI(exitSignal: Int32)
    case failed(String)

    public var isOK: Bool {
        if case .ok = self { return true }
        return false
    }

    public var summary: String {
        switch self {
        case .ok(let version):
            return L10n.t(
                en: "Active (Wine \(version), native ARM64)",
                es: "Activo (Wine \(version), ARM64 nativo)"
            )
        case .blockedByAMFI(let sig):
            return L10n.t(
                en: "Blocked by macOS (signal \(sig)). Sign BlackWine Loader with Developer ID and provisioning profile (local dev: scripts/sign-local-loader.sh).",
                es: "Bloqueado por macOS (señal \(sig)). Firmá BlackWine Loader con Developer ID y su provisioning profile (dev local: scripts/sign-local-loader.sh)."
            )
        case .failed(let msg):
            return L10n.t(
                en: "Could not probe BlackWine loader: \(msg)",
                es: "Error al probar el cargador de BlackWine: \(msg)"
            )
        }
    }
}

/// Native ARM64 Wine 12 + FEX + DXMT Metal 4 runtime on disk.
public struct WineRuntime: Codable, Identifiable, Hashable, Sendable {
    public var id: String { wineBinary.path }
    public var source: RuntimeSource
    public var root: URL
    public var wineBinary: URL
    public var version: String?
    public var architectures: [HostArchitecture]
    public var hasFEXArm64EC: Bool
    public var hasFEXWoW64: Bool
    public var hasFEXOfflineCompiler: Bool
    public var hasDXMT: Bool
    public var hasDXMTD3D12: Bool
    public var hasMetal4: Bool
    public var hasWineMetalGL: Bool
    public var hasMSync: Bool
    public var hasGnuTLS: Bool
    public var hasFidelityFXStandIn: Bool
    public var hasStreamlineStandIn: Bool
    public var hasAlloyFrameGen: Bool
    public var hasWineMono: Bool
    public var hasWineGecko: Bool

    public init(
        source: RuntimeSource,
        root: URL,
        wineBinary: URL,
        version: String? = nil,
        architectures: [HostArchitecture] = [],
        hasFEXArm64EC: Bool = false,
        hasFEXWoW64: Bool = false,
        hasFEXOfflineCompiler: Bool = false,
        hasDXMT: Bool = false,
        hasDXMTD3D12: Bool = false,
        hasMetal4: Bool = false,
        hasWineMetalGL: Bool = false,
        hasMSync: Bool = false,
        hasGnuTLS: Bool = false,
        hasFidelityFXStandIn: Bool = false,
        hasStreamlineStandIn: Bool = false,
        hasAlloyFrameGen: Bool = false,
        hasWineMono: Bool = false,
        hasWineGecko: Bool = false
    ) {
        self.source = source
        self.root = root
        self.wineBinary = wineBinary
        self.version = version
        self.architectures = architectures
        self.hasFEXArm64EC = hasFEXArm64EC
        self.hasFEXWoW64 = hasFEXWoW64
        self.hasFEXOfflineCompiler = hasFEXOfflineCompiler
        self.hasDXMT = hasDXMT
        self.hasDXMTD3D12 = hasDXMTD3D12
        self.hasMetal4 = hasMetal4
        self.hasWineMetalGL = hasWineMetalGL
        self.hasMSync = hasMSync
        self.hasGnuTLS = hasGnuTLS
        self.hasFidelityFXStandIn = hasFidelityFXStandIn
        self.hasStreamlineStandIn = hasStreamlineStandIn
        self.hasAlloyFrameGen = hasAlloyFrameGen
        self.hasWineMono = hasWineMono
        self.hasWineGecko = hasWineGecko
    }

    public var isNativeArm64: Bool { architectures.contains(.arm64) }
    public var hasFEX: Bool { hasFEXArm64EC }
    public var wineserver: URL { root.appendingPathComponent("bin/wineserver") }
    public var aarch64UnixDir: URL { root.appendingPathComponent("lib/wine/aarch64-unix") }
    public var aarch64WindowsDir: URL { root.appendingPathComponent("lib/wine/aarch64-windows") }
    public var i386WindowsDir: URL { root.appendingPathComponent("lib/wine/i386-windows") }
    public var alloyFrameGenDylib: URL { root.appendingPathComponent("lib/frame-gen/libAlloyFrameGen.dylib") }

    public var displayName: String {
        let ver = version.map { "Wine \($0)" } ?? "Wine 12 ARM64"
        return "BlackWine Runtime · \(ver)"
    }
}

/// An isolated Windows container (Wine prefix) managed invisibly for the user.
public struct WinePrefix: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var path: URL
    public var runtimeID: String?
    public var createdAt: Date
    public var sharedWindows: Bool?

    public init(id: UUID = UUID(), name: String, path: URL, runtimeID: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.path = path
        self.runtimeID = runtimeID
        self.createdAt = createdAt
    }

    public var driveC: URL { path.appendingPathComponent("drive_c") }
    public var system32: URL { driveC.appendingPathComponent("windows/system32") }

    public func isInitialized(fileManager: FileManager = .default) -> Bool {
        fileManager.fileExists(atPath: path.appendingPathComponent("system.reg").path)
    }

    public func hasWineMonoSupport(fileManager: FileManager = .default) -> Bool {
        fileManager.fileExists(atPath: driveC.appendingPathComponent("windows/Microsoft.NET/Framework/v4.0.30319/mscorlib.dll").path)
    }

    /// Returns `true` when the prefix is initialized and the runtime's `wine.inf` timestamp
    /// differs from `.update-timestamp`, so Wine would otherwise run `wineboot --init` implicitly
    /// on the next app launch.
    public func needsRuntimeUpdate(for runtime: WineRuntime, fileManager: FileManager = .default) -> Bool {
        guard isInitialized(fileManager: fileManager) else { return false }
        let wineInf = runtime.root.appendingPathComponent("share/wine/wine.inf")
        guard let attrs = try? fileManager.attributesOfItem(atPath: wineInf.path),
              let modDate = attrs[.modificationDate] as? Date else {
            return false
        }
        let stampURL = path.appendingPathComponent(".update-timestamp")
        guard let raw = try? String(contentsOf: stampURL, encoding: .utf8) else {
            return true
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("disable") {
            return false
        }
        guard let recorded = UInt64(trimmed) else {
            return true
        }
        return UInt64(modDate.timeIntervalSince1970) != recorded
    }

    @discardableResult
    public func waitUntilInitialized(timeout: TimeInterval = 40, fileManager: FileManager = .default) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !isInitialized(fileManager: fileManager) {
            if Date() >= deadline { return false }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return true
    }
}
