// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Darwin
import Foundation
import IOKit.ps

public enum RequirementStatus: String, Codable, Sendable {
    case ok
    case warning
    case blocked
}

public struct RequirementItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let detail: String
    public let status: RequirementStatus

    public init(id: String, title: String, detail: String, status: RequirementStatus) {
        self.id = id
        self.title = title
        self.detail = detail
        self.status = status
    }
}

public struct SystemCheckReport: Equatable, Sendable {
    public let items: [RequirementItem]
    public let chipName: String
    public let ramGB: Int
    public let macOSVersion: String
    public let freeDiskGB: Double

    public var isBlocked: Bool {
        items.contains { $0.status == .blocked }
    }

    public var hasWarnings: Bool {
        items.contains { $0.status == .warning }
    }

    public init(
        items: [RequirementItem],
        chipName: String,
        ramGB: Int,
        macOSVersion: String,
        freeDiskGB: Double
    ) {
        self.items = items
        self.chipName = chipName
        self.ramGB = ramGB
        self.macOSVersion = macOSVersion
        self.freeDiskGB = freeDiskGB
    }
}

public enum SystemRequirements {
    public static let minimumMacOSMajor = 27
    public static let recommendedMemoryBytes: UInt64 = 15_000_000_000
    public static let minimumFreeDiskBytes: Int64 = 5_000_000_000

    public static func evaluate(
        isAppleSilicon: Bool,
        macOSMajor: Int,
        macOSMinor: Int,
        macOSPatch: Int,
        physicalMemoryBytes: UInt64,
        freeDiskBytes: Int64?,
        chipName: String,
        language: ResolvedLanguage? = nil
    ) -> SystemCheckReport {
        let ramGB = physicalMemoryBytes == 0
            ? 0
            : max(1, Int((Double(physicalMemoryBytes) / 1_073_741_824.0).rounded()))
        let macOSVersion = macOSPatch > 0
            ? "\(macOSMajor).\(macOSMinor).\(macOSPatch)"
            : "\(macOSMajor).\(macOSMinor)"
        let freeDiskGB = freeDiskBytes.map { Double($0) / 1_000_000_000.0 } ?? 0.0

        let archItem: RequirementItem
        if isAppleSilicon {
            let label = chipName.trimmingCharacters(in: .whitespacesAndNewlines)
            archItem = RequirementItem(
                id: "arch",
                title: L10n.t(en: "Apple Silicon processor", es: "Procesador Apple Silicon", language: language),
                detail: label.isEmpty
                    ? L10n.t(en: "Apple Silicon (native ARM64)", es: "Apple Silicon (ARM64 nativo)", language: language)
                    : L10n.t(en: "\(label) (native ARM64)", es: "\(label) (ARM64 nativo)", language: language),
                status: .ok
            )
        } else {
            archItem = RequirementItem(
                id: "arch",
                title: L10n.t(en: "Apple Silicon processor", es: "Procesador Apple Silicon", language: language),
                detail: L10n.t(
                    en: "BlackWine requires a Mac with Apple Silicon (M1 or newer). Intel Macs are not supported.",
                    es: "BlackWine requiere Mac con chip Apple Silicon (M1 o superior). Los equipos Intel no son compatibles.",
                    language: language
                ),
                status: .blocked
            )
        }

        let osItem: RequirementItem
        if macOSMajor >= minimumMacOSMajor {
            osItem = RequirementItem(
                id: "os",
                title: L10n.t(
                    en: "macOS \(minimumMacOSMajor).0 or later",
                    es: "macOS \(minimumMacOSMajor).0 o superior",
                    language: language
                ),
                detail: L10n.t(
                    en: "macOS \(macOSVersion) supported",
                    es: "macOS \(macOSVersion) compatible",
                    language: language
                ),
                status: .ok
            )
        } else {
            osItem = RequirementItem(
                id: "os",
                title: L10n.t(
                    en: "macOS \(minimumMacOSMajor).0 or later",
                    es: "macOS \(minimumMacOSMajor).0 o superior",
                    language: language
                ),
                detail: L10n.t(
                    en: "Your Mac is running macOS \(macOSVersion). BlackWine requires macOS \(minimumMacOSMajor).0 or later.",
                    es: "Tu Mac tiene macOS \(macOSVersion). BlackWine requiere macOS \(minimumMacOSMajor).0 o superior.",
                    language: language
                ),
                status: .blocked
            )
        }

        let memoryItem: RequirementItem
        if physicalMemoryBytes >= recommendedMemoryBytes {
            memoryItem = RequirementItem(
                id: "memory",
                title: L10n.t(en: "Unified memory", es: "Memoria unificada", language: language),
                detail: L10n.t(
                    en: "\(ramGB) GB unified memory",
                    es: "\(ramGB) GB de memoria unificada",
                    language: language
                ),
                status: .ok
            )
        } else {
            memoryItem = RequirementItem(
                id: "memory",
                title: L10n.t(en: "Unified memory", es: "Memoria unificada", language: language),
                detail: L10n.t(
                    en: "Your Mac has \(ramGB) GB: Windows apps and light games work, while modern games require 16 GB or more.",
                    es: "Tu Mac tiene \(ramGB) GB: apps de Windows y juegos livianos funcionan, pero juegos modernos requieren 16 GB o más.",
                    language: language
                ),
                status: .warning
            )
        }

        let diskItem: RequirementItem
        if let freeDiskBytes {
            let formattedEN = String(format: "%.1f GB free", freeDiskGB)
            let formattedES = String(format: "%.1f GB libres", freeDiskGB)
            if freeDiskBytes >= minimumFreeDiskBytes {
                diskItem = RequirementItem(
                    id: "disk",
                    title: L10n.t(en: "Free disk space", es: "Espacio libre en disco", language: language),
                    detail: L10n.t(en: formattedEN, es: formattedES, language: language),
                    status: .ok
                )
            } else {
                diskItem = RequirementItem(
                    id: "disk",
                    title: L10n.t(en: "Free disk space", es: "Espacio libre en disco", language: language),
                    detail: L10n.t(
                        en: "Only \(formattedEN) available. At least 5 GB of free space is required to install the engine and prefixes.",
                        es: "Solo hay \(formattedES). Se requieren al menos 5 GB libres para instalar el motor y los entornos.",
                        language: language
                    ),
                    status: .blocked
                )
            }
        } else {
            diskItem = RequirementItem(
                id: "disk",
                title: L10n.t(en: "Free disk space", es: "Espacio libre en disco", language: language),
                detail: L10n.t(
                    en: "Could not verify available disk space (at least 5 GB free is recommended).",
                    es: "No se pudo verificar el espacio disponible (se recomiendan al menos 5 GB libres).",
                    language: language
                ),
                status: .warning
            )
        }

        return SystemCheckReport(
            items: [archItem, osItem, memoryItem, diskItem],
            chipName: chipName,
            ramGB: ramGB,
            macOSVersion: macOSVersion,
            freeDiskGB: freeDiskGB
        )
    }

    public static func current(
        at url: URL = AppSettings.supportDirectory,
        language: ResolvedLanguage? = nil
    ) -> SystemCheckReport {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return evaluate(
            isAppleSilicon: detectAppleSilicon(),
            macOSMajor: os.majorVersion,
            macOSMinor: os.minorVersion,
            macOSPatch: os.patchVersion,
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
            freeDiskBytes: availableDiskBytes(at: url),
            chipName: readCPUBrandString(),
            language: language
        )
    }

    private static func detectAppleSilicon() -> Bool {
        var arm64: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.optional.arm64", &arm64, &size, nil, 0) == 0 {
            return arm64 == 1
        }
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    private static func readCPUBrandString() -> String {
        var size: Int = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else {
            return AppleSiliconGeneration.current.displayName
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 else {
            return AppleSiliconGeneration.current.displayName
        }
        let brand = buffer.withUnsafeBufferPointer { ptr -> String in
            ptr.baseAddress.map { String(cString: $0) } ?? ""
        }.trimmingCharacters(in: .whitespacesAndNewlines)
        return brand.isEmpty ? AppleSiliconGeneration.current.displayName : brand
    }

    private static func availableDiskBytes(at url: URL) -> Int64? {
        let fm = FileManager.default
        var probe = url.standardizedFileURL
        while !fm.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { break }
            probe = parent
        }
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]
        guard let values = try? probe.resourceValues(forKeys: keys) else {
            return nil
        }
        if let important = values.volumeAvailableCapacityForImportantUsage, important >= 0 {
            return important
        }
        if let regular = values.volumeAvailableCapacity, regular >= 0 {
            return Int64(regular)
        }
        return nil
    }
}

public enum MacConditions {
    public struct ConditionNotice: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        public let detail: String
        public let isWarning: Bool

        public init(id: String, title: String, detail: String, isWarning: Bool) {
            self.id = id
            self.title = title
            self.detail = detail
            self.isWarning = isWarning
        }
    }

    public static func evaluate(
        thermal: ProcessInfo.ThermalState,
        lowPowerMode: Bool,
        onBattery: Bool,
        refreshRate: Int,
        language: ResolvedLanguage? = nil
    ) -> [ConditionNotice] {
        var notices: [ConditionNotice] = []

        switch thermal {
        case .critical:
            notices.append(ConditionNotice(
                id: "thermal",
                title: L10n.t(en: "Critical thermal throttling", es: "Temperatura crítica", language: language),
                detail: L10n.t(
                    en: "macOS is reducing clock speeds due to extreme heat. Close background apps or let your Mac cool down.",
                    es: "macOS está reduciendo frecuencias por calor extremo. Cerrá apps en segundo plano o dejá enfriar tu Mac.",
                    language: language
                ),
                isWarning: true
            ))
        case .serious:
            notices.append(ConditionNotice(
                id: "thermal",
                title: L10n.t(en: "Elevated temperature", es: "Temperatura elevada", language: language),
                detail: L10n.t(
                    en: "Your Mac is throttling performance due to heat. Ensure good airflow to avoid FPS drops.",
                    es: "Tu Mac está limitando potencia por temperatura. Asegurá buena ventilación para evitar caídas de FPS.",
                    language: language
                ),
                isWarning: true
            ))
        case .nominal, .fair:
            break
        @unknown default:
            break
        }

        if lowPowerMode {
            notices.append(ConditionNotice(
                id: "low_power",
                title: L10n.t(en: "Low Power Mode is enabled", es: "Modo de bajo consumo activo", language: language),
                detail: L10n.t(
                    en: "Low Power Mode caps CPU, GPU, and display refresh rate. Turn it off in System Settings > Battery for peak performance.",
                    es: "Limita CPU, GPU y tasa de refresco. Desactivalo en Ajustes del Sistema > Batería para obtener máximo rendimiento.",
                    language: language
                ),
                isWarning: true
            ))
        }

        if onBattery {
            notices.append(ConditionNotice(
                id: "battery",
                title: L10n.t(en: "Running on battery", es: "Usando batería", language: language),
                detail: L10n.t(
                    en: "Plugging in your charger sustains peak performance in demanding games and prevents rapid battery drain.",
                    es: "Conectar el cargador mantiene el rendimiento sostenido en juegos exigentes y evita descargas rápidas.",
                    language: language
                ),
                isWarning: false
            ))
        }

        if refreshRate > 0 && refreshRate < 50 {
            notices.append(ConditionNotice(
                id: "refresh_rate",
                title: L10n.t(en: "Display at \(refreshRate) Hz", es: "Pantalla a \(refreshRate) Hz", language: language),
                detail: L10n.t(
                    en: "The current display is set to \(refreshRate) Hz, capping maximum smoothness at \(refreshRate) FPS.",
                    es: "La pantalla actual opera a \(refreshRate) Hz, lo que limita la fluidez máxima a \(refreshRate) FPS.",
                    language: language
                ),
                isWarning: false
            ))
        }

        return notices
    }

    public static func current(language: ResolvedLanguage? = nil) -> [ConditionNotice] {
        let info = ProcessInfo.processInfo
        return evaluate(
            thermal: info.thermalState,
            lowPowerMode: info.isLowPowerModeEnabled,
            onBattery: isRunningOnBattery(),
            refreshRate: currentRefreshRate(),
            language: language
        )
    }

    public static func isRunningOnBattery() -> Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sourceType = IOPSGetProvidingPowerSourceType(snapshot)?.takeRetainedValue() as String? else {
            return false
        }
        return sourceType == kIOPSBatteryPowerValue
    }

    public static func currentRefreshRate() -> Int {
        guard let mode = CGDisplayCopyDisplayMode(CGMainDisplayID()) else {
            return 60
        }
        let rounded = Int(mode.refreshRate.rounded())
        return rounded > 0 ? rounded : 60
    }
}
