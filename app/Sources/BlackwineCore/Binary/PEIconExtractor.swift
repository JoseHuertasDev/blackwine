// SPDX-License-Identifier: GPL-3.0-or-later
// Pure-Swift PE (.rsrc) icon extractor and macOS .icns encoder for blackwine.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct ExtractedIcon: Sendable {
    public let pngData: Data
    public let icnsData: Data
    public let width: Int
    public let height: Int
}

/// Extracts RT_GROUP_ICON / RT_ICON resources directly from Windows PE executables
/// and encodes macOS `.icns` + `.png` assets without external CLI tools.
public enum PEIconExtractor {
    private static let rtIcon: UInt32 = 3
    private static let rtGroupIcon: UInt32 = 14
    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    public static func extract(from executableURL: URL) throws -> ExtractedIcon {
        let data: Data
        do {
            data = try Data(contentsOf: executableURL, options: .mappedIfSafe)
        } catch {
            throw BlackwineError.iconExtractionFailed("No se pudo leer \(executableURL.lastPathComponent): \(error.localizedDescription)")
        }
        return try extract(fromPEData: data)
    }

    public static func extract(fromPEData data: Data) throws -> ExtractedIcon {
        guard let info = PEInspector.inspect(data: data) else {
            throw BlackwineError.iconExtractionFailed("Encabezado PE inválido.")
        }
        guard info.resourceDirectoryRVA != 0,
              let rsrcBase = info.fileOffset(forRVA: info.resourceDirectoryRVA) else {
            throw BlackwineError.iconExtractionFailed("El ejecutable no contiene tabla de recursos (.rsrc).")
        }

        let bytes = [UInt8](data)
        let typeEntries = readDirectoryEntries(bytes: bytes, rsrcBase: rsrcBase, dirRelOffset: 0)

        // Collect all RT_ICON leaves keyed by their integer resource ID.
        var iconPayloads: [UInt16: Data] = [:]
        if let iconType = typeEntries.first(where: { !$0.isNamed && $0.id == rtIcon && $0.isSubdirectory }) {
            let iconIDEntries = readDirectoryEntries(bytes: bytes, rsrcBase: rsrcBase, dirRelOffset: iconType.childOffset)
            for idEntry in iconIDEntries where !idEntry.isNamed {
                if let leaf = firstDataLeaf(bytes: bytes, rsrcBase: rsrcBase, entry: idEntry, depth: 0),
                   let payload = sliceDataEntry(bytes: bytes, info: info, leafOffset: leaf) {
                    iconPayloads[UInt16(truncatingIfNeeded: idEntry.id)] = payload
                }
            }
        }

        // Parse RT_GROUP_ICON groups (first group is Windows' primary application icon).
        var candidates: [(width: Int, height: Int, bitCount: Int, image: CGImage)] = []
        if let groupType = typeEntries.first(where: { !$0.isNamed && $0.id == rtGroupIcon && $0.isSubdirectory }) {
            let groupEntries = readDirectoryEntries(bytes: bytes, rsrcBase: rsrcBase, dirRelOffset: groupType.childOffset)
            for groupEntry in groupEntries.prefix(3) {
                guard let leaf = firstDataLeaf(bytes: bytes, rsrcBase: rsrcBase, entry: groupEntry, depth: 0),
                      let grpData = sliceDataEntry(bytes: bytes, info: info, leafOffset: leaf) else { continue }
                let decoded = decodeGroupIcon(grpData: grpData, iconPayloads: iconPayloads)
                if !decoded.isEmpty {
                    candidates = decoded
                    break
                }
            }
        }

        // Fallback if no RT_GROUP_ICON decoded: try raw RT_ICON payloads directly.
        if candidates.isEmpty {
            for payload in iconPayloads.values {
                if let cg = decodeRawIconPayload(payload, widthHint: 0, heightHint: 0, bitCountHint: 32) {
                    candidates.append((cg.width, cg.height, 32, cg))
                }
            }
        }

        guard let best = candidates.max(by: { lhs, rhs in
            let lArea = lhs.width * lhs.height
            let rArea = rhs.width * rhs.height
            if lArea != rArea { return lArea < rArea }
            return lhs.bitCount < rhs.bitCount
        }) else {
            throw BlackwineError.iconExtractionFailed("No se encontraron íconos decodificables en .rsrc.")
        }

        let png256 = try encodePNG(renderSquare(best.image, size: max(256, min(best.width, 512))))
        let icns = try encodeICNS(from: best.image)
        return ExtractedIcon(pngData: png256, icnsData: icns, width: best.image.width, height: best.image.height)
    }

    public static func writeICNS(from executableURL: URL, to destinationURL: URL) throws -> ExtractedIcon {
        let extracted = try extract(from: executableURL)
        try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try extracted.icnsData.write(to: destinationURL, options: .atomic)
        return extracted
    }

    // MARK: - PE Resource Tree Parsing

    private struct ResourceDirEntry {
        let isNamed: Bool
        let id: UInt32
        let isSubdirectory: Bool
        let childOffset: Int
    }

    private static func readDirectoryEntries(bytes: [UInt8], rsrcBase: Int, dirRelOffset: Int) -> [ResourceDirEntry] {
        let base = rsrcBase + dirRelOffset
        guard base >= 0, base + 16 <= bytes.count else { return [] }
        let namedCount = Int(readUInt16(bytes, base + 12))
        let idCount = Int(readUInt16(bytes, base + 14))
        let total = min(namedCount + idCount, 512)
        var entries: [ResourceDirEntry] = []
        entries.reserveCapacity(total)
        for i in 0..<total {
            let off = base + 16 + i * 8
            guard off + 8 <= bytes.count else { break }
            let nameOrID = readUInt32(bytes, off)
            let dataOff = readUInt32(bytes, off + 4)
            entries.append(ResourceDirEntry(
                isNamed: (nameOrID & 0x8000_0000) != 0,
                id: nameOrID & 0x7FFF_FFFF,
                isSubdirectory: (dataOff & 0x8000_0000) != 0,
                childOffset: Int(dataOff & 0x7FFF_FFFF)
            ))
        }
        return entries
    }

    private static func firstDataLeaf(bytes: [UInt8], rsrcBase: Int, entry: ResourceDirEntry, depth: Int) -> Int? {
        guard depth < 4 else { return nil }
        if !entry.isSubdirectory {
            return rsrcBase + entry.childOffset
        }
        let children = readDirectoryEntries(bytes: bytes, rsrcBase: rsrcBase, dirRelOffset: entry.childOffset)
        for child in children {
            if let leaf = firstDataLeaf(bytes: bytes, rsrcBase: rsrcBase, entry: child, depth: depth + 1) {
                return leaf
            }
        }
        return nil
    }

    private static func sliceDataEntry(bytes: [UInt8], info: PEInfo, leafOffset: Int) -> Data? {
        guard leafOffset >= 0, leafOffset + 16 <= bytes.count else { return nil }
        let dataRVA = readUInt32(bytes, leafOffset)
        let dataSize = Int(readUInt32(bytes, leafOffset + 4))
        guard dataSize > 0, dataSize <= 32 * 1024 * 1024,
              let fileOff = info.fileOffset(forRVA: dataRVA),
              fileOff >= 0, fileOff + dataSize <= bytes.count else { return nil }
        return Data(bytes[fileOff..<(fileOff + dataSize)])
    }

    // MARK: - GRPICONDIR & ImageIO Decoding

    private static func decodeGroupIcon(
        grpData: Data,
        iconPayloads: [UInt16: Data]
    ) -> [(width: Int, height: Int, bitCount: Int, image: CGImage)] {
        let b = [UInt8](grpData)
        guard b.count >= 6 else { return [] }
        let idType = readUInt16(b, 2)
        let idCount = Int(readUInt16(b, 4))
        guard idType == 1, idCount > 0 else { return [] }

        var results: [(Int, Int, Int, CGImage)] = []
        for i in 0..<min(idCount, 64) {
            let off = 6 + i * 14
            guard off + 14 <= b.count else { break }
            let rawW = Int(b[off])
            let rawH = Int(b[off + 1])
            let w = rawW == 0 ? 256 : rawW
            let h = rawH == 0 ? 256 : rawH
            let bitCount = Int(readUInt16(b, off + 6))
            let iconID = readUInt16(b, off + 12)
            guard let payload = iconPayloads[iconID] else { continue }
            if let img = decodeRawIconPayload(payload, widthHint: rawW, heightHint: rawH, bitCountHint: bitCount) {
                results.append((max(w, img.width), max(h, img.height), bitCount, img))
            }
        }
        return results
    }

    private static func decodeRawIconPayload(
        _ payload: Data,
        widthHint: Int,
        heightHint: Int,
        bitCountHint: Int
    ) -> CGImage? {
        if payload.count >= 8, payload.prefix(8).elementsEqual(pngSignature) {
            return decodeImageData(payload)
        }
        // Wrap raw DIB (BITMAPINFOHEADER + XOR/AND masks) in a single-entry .ico container
        // so macOS ImageIO decodes all bit depths (1/4/8/24/32-bit) with native transparency.
        var ico = Data(capacity: 22 + payload.count)
        let size32 = UInt32(payload.count)
        let offset32: UInt32 = 22
        let wByte = UInt8(truncatingIfNeeded: widthHint)
        let hByte = UInt8(truncatingIfNeeded: heightHint)
        let bits16 = UInt16(truncatingIfNeeded: bitCountHint)

        // ICONDIR (6 bytes)
        ico.append(contentsOf: [0, 0, 1, 0, 1, 0])
        // ICONDIRENTRY (16 bytes)
        ico.append(wByte)
        ico.append(hByte)
        ico.append(0) // bColorCount
        ico.append(0) // bReserved
        ico.append(contentsOf: [1, 0]) // wPlanes
        ico.append(contentsOf: [UInt8(bits16 & 0xFF), UInt8(bits16 >> 8)])
        ico.append(contentsOf: [
            UInt8(size32 & 0xFF), UInt8((size32 >> 8) & 0xFF),
            UInt8((size32 >> 16) & 0xFF), UInt8((size32 >> 24) & 0xFF)
        ])
        ico.append(contentsOf: [
            UInt8(offset32 & 0xFF), UInt8((offset32 >> 8) & 0xFF),
            UInt8((offset32 >> 16) & 0xFF), UInt8((offset32 >> 24) & 0xFF)
        ])
        ico.append(payload)
        return decodeImageData(ico)
    }

    private static func decodeImageData(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    // MARK: - ICNS & PNG Encoding

    public static func encodeICNS(from image: CGImage) throws -> Data {
        // Modern PNG-backed macOS ICNS chunks supported by Finder, Dock, Spotlight, and Launchpad.
        let slots: [(fourCC: String, size: Int)] = [
            ("ic07", 128),
            ("ic08", 256),
            ("ic09", 512),
            ("ic10", 1024),
        ]
        var body = Data()
        for slot in slots {
            let scaled = renderSquare(image, size: slot.size)
            let png = try encodePNG(scaled)
            let chunkLen = UInt32(8 + png.count)
            body.append(contentsOf: slot.fourCC.utf8)
            body.append(contentsOf: bigEndianBytes(chunkLen))
            body.append(png)
        }
        let totalLen = UInt32(8 + body.count)
        var icns = Data(capacity: Int(totalLen))
        icns.append(contentsOf: "icns".utf8)
        icns.append(contentsOf: bigEndianBytes(totalLen))
        icns.append(body)
        return icns
    }

    public static func renderSquare(_ image: CGImage, size: Int) -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return image
        }
        ctx.interpolationQuality = .high
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        let scale = min(CGFloat(size) / max(w, 1), CGFloat(size) / max(h, 1))
        let drawW = w * scale
        let drawH = h * scale
        let rect = CGRect(
            x: (CGFloat(size) - drawW) / 2,
            y: (CGFloat(size) - drawH) / 2,
            width: drawW,
            height: drawH
        )
        ctx.draw(image, in: rect)
        return ctx.makeImage() ?? image
    }

    public static func encodePNG(_ image: CGImage) throws -> Data {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            throw BlackwineError.iconExtractionFailed("No se pudo inicializar el codificador PNG.")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw BlackwineError.iconExtractionFailed("Falló la codificación PNG.")
        }
        return out as Data
    }

    private static func readUInt16(_ b: [UInt8], _ o: Int) -> UInt16 {
        UInt16(b[o]) | UInt16(b[o + 1]) << 8
    }

    private static func readUInt32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24
    }

    private static func bigEndianBytes(_ v: UInt32) -> [UInt8] {
        [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }
}
