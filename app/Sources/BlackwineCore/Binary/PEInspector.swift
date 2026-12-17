// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Architecture of a Windows PE image from the COFF `Machine` field.
public enum PEMachine: String, Codable, Sendable {
    case x86 = "x86 (32-bit)"
    case x64 = "x86-64"
    case arm64 = "ARM64"
    case arm64ec = "ARM64EC"
    case unknown = "Desconocida"

    public init(rawMachine: UInt16) {
        switch rawMachine {
        case 0x014c: self = .x86
        case 0x8664: self = .x64
        case 0xaa64: self = .arm64
        case 0xa641: self = .arm64ec
        default: self = .unknown
        }
    }

    /// Wine 12 ARM64 + FEX natively supports ARM64, ARM64EC, x64 (via arm64ecfex) and x86 (via wow64fex).
    public var isSupportedByBlackwine: Bool {
        switch self {
        case .x86, .x64, .arm64, .arm64ec: return true
        case .unknown: return false
        }
    }

    public var usesFEX: Bool {
        self == .x86 || self == .x64
    }
}

public enum PESubsystem: String, Codable, Sendable {
    case gui = "GUI"
    case console = "Consola"
    case other = "Otro"
}

public struct PESection: Equatable, Sendable {
    public var name: String
    public var virtualSize: UInt32
    public var virtualAddress: UInt32
    public var rawSize: UInt32
    public var rawOffset: UInt32

    public func fileOffset(forRVA rva: UInt32) -> Int? {
        let span = max(virtualSize, rawSize)
        guard span > 0, rva >= virtualAddress, rva < virtualAddress &+ span else { return nil }
        let delta = rva - virtualAddress
        guard delta < rawSize else { return nil }
        return Int(rawOffset) + Int(delta)
    }
}

public struct PEInfo: Equatable, Sendable {
    public var machine: PEMachine
    public var is64BitImage: Bool
    public var isDLL: Bool
    public var subsystem: PESubsystem
    public var resourceDirectoryRVA: UInt32
    public var resourceDirectorySize: UInt32
    public var sections: [PESection]

    public func fileOffset(forRVA rva: UInt32) -> Int? {
        for section in sections {
            if let offset = section.fileOffset(forRVA: rva) { return offset }
        }
        return nil
    }
}

/// Reads PE headers and section tables without executing the binary.
public enum PEInspector {
    public static func inspect(_ url: URL) throws -> PEInfo {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw BlackwineError.executableNotFound(path: url.path)
        }
        defer { try? handle.close() }
        // 16 KB covers DOS stub, PE headers, and up to ~350 section headers.
        let data = (try? handle.read(upToCount: 16_384)) ?? Data()
        guard let info = inspect(data: data) else {
            throw BlackwineError.notAWindowsExecutable(path: url.lastPathComponent)
        }
        return info
    }

    public static func inspect(data: Data) -> PEInfo? {
        let bytes = [UInt8](data)
        guard bytes.count >= 0x40, bytes[0] == 0x4D, bytes[1] == 0x5A else { return nil } // "MZ"
        let peOffset = Int(readUInt32(bytes, 0x3C))
        guard peOffset > 0, peOffset + 24 + 96 <= bytes.count else { return nil }
        guard bytes[peOffset] == 0x50, bytes[peOffset + 1] == 0x45,
              bytes[peOffset + 2] == 0, bytes[peOffset + 3] == 0 else { return nil } // "PE\0\0"

        let coff = peOffset + 4
        let machine = PEMachine(rawMachine: readUInt16(bytes, coff))
        let sectionCount = Int(readUInt16(bytes, coff + 2))
        let optionalSize = Int(readUInt16(bytes, coff + 16))
        let characteristics = readUInt16(bytes, coff + 18)

        let optional = coff + 20
        guard optional + optionalSize <= bytes.count else { return nil }
        let magic = readUInt16(bytes, optional)
        guard magic == 0x10b || magic == 0x20b else { return nil }
        let is64 = magic == 0x20b

        let subsystemRaw = readUInt16(bytes, optional + 68)
        let subsystem: PESubsystem = subsystemRaw == 2 ? .gui : (subsystemRaw == 3 ? .console : .other)

        let ddCountOffset = optional + (is64 ? 108 : 92)
        let ddStart = optional + (is64 ? 112 : 96)
        var rsrcRVA: UInt32 = 0
        var rsrcSize: UInt32 = 0
        if ddCountOffset + 4 <= bytes.count {
            let numDD = Int(readUInt32(bytes, ddCountOffset))
            if numDD > 2, ddStart + 24 <= bytes.count {
                rsrcRVA = readUInt32(bytes, ddStart + 16)
                rsrcSize = readUInt32(bytes, ddStart + 20)
            }
        }

        let sectionTableStart = optional + optionalSize
        var sections: [PESection] = []
        sections.reserveCapacity(min(sectionCount, 128))
        for i in 0..<min(sectionCount, 128) {
            let s = sectionTableStart + i * 40
            guard s + 40 <= bytes.count else { break }
            let nameBytes = bytes[s..<(s + 8)].prefix(while: { $0 != 0 })
            let name = String(bytes: nameBytes, encoding: .ascii) ?? ""
            sections.append(PESection(
                name: name,
                virtualSize: readUInt32(bytes, s + 8),
                virtualAddress: readUInt32(bytes, s + 12),
                rawSize: readUInt32(bytes, s + 16),
                rawOffset: readUInt32(bytes, s + 20)
            ))
        }

        return PEInfo(
            machine: machine,
            is64BitImage: is64,
            isDLL: (characteristics & 0x2000) != 0,
            subsystem: subsystem,
            resourceDirectoryRVA: rsrcRVA,
            resourceDirectorySize: rsrcSize,
            sections: sections
        )
    }

    static func readUInt16(_ b: [UInt8], _ o: Int) -> UInt16 {
        UInt16(b[o]) | UInt16(b[o + 1]) << 8
    }

    static func readUInt32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24
    }
}
