// SPDX-License-Identifier: MIT

import Foundation

/// Embeds and recovers portable `StoreCodec.Record` provenance directly inside PNG (`iTXt`)
/// and JPEG (`COM`) containers without re-encoding pixels or creating sidecar files.
///
/// The metadata segment is inserted immediately after the format header (`IHDR` for PNG,
/// `SOI`/`APP0` for JPEG) so recovery reads only a bounded 64 KB file prefix even on large
/// images, and is consulted only when platform extended attributes are absent (for example
/// after copying a store through Dropbox, Google Drive, OneDrive, Git, or removable media).
public enum ImageMetadata {
    static let pngKeyword = Data("com.memorysynchub.universal-like-button.record".utf8)
    static let jpegPrefix = Data("ULB1:".utf8)
    static let maximumPayloadBytes = 60 * 1024
    static let readPrefixLimit = 64 * 1024

    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let pngIHDRType: [UInt8] = [0x49, 0x48, 0x44, 0x52] // "IHDR"
    private static let pngITXtType: [UInt8] = [0x69, 0x54, 0x58, 0x74] // "iTXt"
    private static let pngIENDType: [UInt8] = [0x49, 0x45, 0x4E, 0x44] // "IEND"

    /// Losslessly removes any embedded ULB provenance metadata (`iTXt` chunk in PNG or
    /// `ULB1:` `COM` segment in JPEG) without re-encoding image pixels. Leaves all other
    /// container metadata (such as ICC color profiles) and other formats untouched.
    public static func strippingULBRecord(from data: Data) -> Data {
        if data.count >= 33, data.starts(with: pngSignature) {
            return stripPNG(from: data) ?? data
        }
        if data.count >= 4, data[data.startIndex] == 0xFF, data[data.startIndex + 1] == 0xD8 {
            return stripJPEG(from: data) ?? data
        }
        return data
    }

    /// Embeds `record` losslessly into `data` when `typeIdentifier` and binary framing match
    /// a valid PNG or JPEG container. Returns `data` unchanged for other formats, oversized
    /// payloads, or truncated/malformed inputs.
    static func embedding(record: StoreCodec.Record, into data: Data, typeIdentifier: String) -> Data {
        guard let payload = try? StoreCodec.encoder.encode(record),
              !payload.isEmpty,
              payload.count <= maximumPayloadBytes
        else { return data }

        switch typeIdentifier {
        case "public.png":
            return embedPNG(payload: payload, into: data) ?? data
        case "public.jpeg":
            return embedJPEG(payload: payload, into: data) ?? data
        default:
            return data
        }
    }

    /// Reads an embedded `StoreCodec.Record` from a PNG or JPEG file using only a bounded prefix.
    static func readRecord(of file: URL) -> StoreCodec.Record? {
        let ext = file.pathExtension.lowercased()
        guard ext == "png" || ext == "jpg" || ext == "jpeg" || ext == "jpe" else { return nil }
        guard let prefix = try? VerifiedPath.localPrefix(file, count: readPrefixLimit), !prefix.isEmpty else {
            return nil
        }
        return readRecord(from: prefix)
    }

    /// Extracts an embedded `StoreCodec.Record` from raw PNG or JPEG bytes (or their leading prefix).
    static func readRecord(from data: Data) -> StoreCodec.Record? {
        if data.count >= 8, data.starts(with: pngSignature) {
            return extractPNG(from: data).flatMap { try? StoreCodec.decoder.decode(StoreCodec.Record.self, from: $0) }
        }
        if data.count >= 4, data[data.startIndex] == 0xFF, data[data.startIndex + 1] == 0xD8 {
            return extractJPEG(from: data).flatMap { try? StoreCodec.decoder.decode(StoreCodec.Record.self, from: $0) }
        }
        return nil
    }

    // MARK: - PNG (iTXt right after IHDR)

    private static func embedPNG(payload: Data, into data: Data) -> Data? {
        let bytes = [UInt8](data)
        // Minimum valid PNG header: 8-byte signature + 25-byte IHDR (4 len + 4 type + 13 data + 4 crc).
        guard bytes.count >= 33,
              Array(bytes[0..<8]) == pngSignature,
              readBigEndianUInt32(bytes, at: 8) == 13,
              Array(bytes[12..<16]) == pngIHDRType
        else { return nil }

        // Build iTXt data: keyword \0 compressionFlag(0) compressionMethod(0) languageTag("") \0 translatedKeyword("") \0 utf8JSON
        var chunkData: [UInt8] = []
        chunkData.reserveCapacity(pngKeyword.count + 5 + payload.count)
        chunkData.append(contentsOf: pngKeyword)
        chunkData.append(0) // NUL terminator for keyword
        chunkData.append(0) // compression flag = 0 (uncompressed)
        chunkData.append(0) // compression method = 0
        chunkData.append(0) // empty language tag
        chunkData.append(0) // empty translated keyword
        chunkData.append(contentsOf: payload)

        let chunk = makePNGChunk(type: pngITXtType, data: chunkData)

        // Strip any existing ULB iTXt chunk right after IHDR so re-embedding stays idempotent.
        var tailStart = 33
        while tailStart + 12 <= bytes.count {
            let len = Int(readBigEndianUInt32(bytes, at: tailStart))
            guard len >= 0, tailStart + 12 + len <= bytes.count else { break }
            let type = Array(bytes[(tailStart + 4)..<(tailStart + 8)])
            if type == pngITXtType, isULBKeywordChunk(bytes, dataStart: tailStart + 8, length: len) {
                tailStart += 12 + len
                continue
            }
            break
        }

        var output = Data()
        output.reserveCapacity(33 + chunk.count + (bytes.count - tailStart))
        output.append(contentsOf: bytes[0..<33])
        output.append(contentsOf: chunk)
        output.append(contentsOf: bytes[tailStart..<bytes.count])
        return output
    }

    private static func extractPNG(from data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count >= 33,
              Array(bytes[0..<8]) == pngSignature,
              readBigEndianUInt32(bytes, at: 8) == 13,
              Array(bytes[12..<16]) == pngIHDRType
        else { return nil }

        var offset = 33
        while offset + 12 <= bytes.count {
            let lengthU32 = readBigEndianUInt32(bytes, at: offset)
            guard let length = Int(exactly: lengthU32), length >= 0, offset + 12 + length <= bytes.count else {
                return nil
            }
            let typeStart = offset + 4
            let dataStart = offset + 8
            let type = Array(bytes[typeStart..<(typeStart + 4)])
            if type == pngIENDType { return nil }
            if type == pngITXtType, isULBKeywordChunk(bytes, dataStart: dataStart, length: length) {
                // Verify CRC-32 before trusting payload.
                let expectedCRC = readBigEndianUInt32(bytes, at: dataStart + length)
                let computedCRC = crc32(bytes[typeStart..<(dataStart + length)])
                guard expectedCRC == computedCRC else { return nil }
                // Expect: keyword \0 0 0 \0 \0 payload
                let headerLen = pngKeyword.count + 5
                guard length > headerLen,
                      length - headerLen <= maximumPayloadBytes,
                      bytes[dataStart + pngKeyword.count] == 0,
                      bytes[dataStart + pngKeyword.count + 1] == 0,
                      bytes[dataStart + pngKeyword.count + 2] == 0
                else { return nil }
                // Skip language tag and translated keyword NUL terminators.
                var cursor = dataStart + pngKeyword.count + 3
                let end = dataStart + length
                guard let langEnd = bytes[cursor..<end].firstIndex(of: 0) else { return nil }
                cursor = langEnd + 1
                guard cursor < end, let translatedEnd = bytes[cursor..<end].firstIndex(of: 0) else { return nil }
                cursor = translatedEnd + 1
                guard cursor < end, end - cursor <= maximumPayloadBytes else { return nil }
                return Data(bytes[cursor..<end])
            }
            offset += 12 + length
        }
        return nil
    }

    private static func stripPNG(from data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count >= 33,
              Array(bytes[0..<8]) == pngSignature,
              readBigEndianUInt32(bytes, at: 8) == 13,
              Array(bytes[12..<16]) == pngIHDRType
        else { return nil }

        var output = Data()
        output.reserveCapacity(bytes.count)
        output.append(contentsOf: bytes[0..<33])
        var offset = 33
        var removedAny = false

        while offset + 12 <= bytes.count {
            let lengthU32 = readBigEndianUInt32(bytes, at: offset)
            guard let length = Int(exactly: lengthU32), length >= 0, offset + 12 + length <= bytes.count else {
                return nil
            }
            let chunkEnd = offset + 12 + length
            let type = Array(bytes[(offset + 4)..<(offset + 8)])
            if type == pngITXtType, isULBKeywordChunk(bytes, dataStart: offset + 8, length: length) {
                removedAny = true
            } else {
                output.append(contentsOf: bytes[offset..<chunkEnd])
            }
            offset = chunkEnd
            if type == pngIENDType {
                if offset < bytes.count {
                    output.append(contentsOf: bytes[offset..<bytes.count])
                }
                break
            }
        }
        return removedAny ? output : data
    }

    private static func isULBKeywordChunk(_ bytes: [UInt8], dataStart: Int, length: Int) -> Bool {
        guard length > pngKeyword.count else { return false }
        for index in 0..<pngKeyword.count {
            if bytes[dataStart + index] != pngKeyword[index] { return false }
        }
        return bytes[dataStart + pngKeyword.count] == 0
    }

    private static func makePNGChunk(type: [UInt8], data: [UInt8]) -> [UInt8] {
        var chunk: [UInt8] = []
        chunk.reserveCapacity(12 + data.count)
        appendBigEndianUInt32(UInt32(data.count), to: &chunk)
        chunk.append(contentsOf: type)
        chunk.append(contentsOf: data)
        let crc = crc32(chunk[4..<chunk.count])
        appendBigEndianUInt32(crc, to: &chunk)
        return chunk
    }

    // MARK: - JPEG (COM segment right after SOI / JFIF APP0)

    private static func embedJPEG(payload: Data, into data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF else { return nil }
        let segmentPayloadLength = jpegPrefix.count + payload.count
        // JPEG segment length includes the 2 length bytes and must fit in UInt16.
        guard segmentPayloadLength + 2 <= Int(UInt16.max) else { return nil }

        // Place immediately after leading JFIF APP0 (0xFFE0) if present, else right after SOI (offset 2).
        var insertOffset = 2
        if bytes.count >= 6, bytes[2] == 0xFF, bytes[3] == 0xE0 {
            let app0Length = Int(readBigEndianUInt16(bytes, at: 4))
            if app0Length >= 2, 4 + app0Length <= bytes.count {
                insertOffset = 4 + app0Length
            }
        }

        // Skip any existing ULB COM segment at insertOffset so re-embedding is idempotent.
        var tailStart = insertOffset
        while tailStart + 4 <= bytes.count, bytes[tailStart] == 0xFF, bytes[tailStart + 1] == 0xFE {
            let segLength = Int(readBigEndianUInt16(bytes, at: tailStart + 2))
            guard segLength >= 2, tailStart + 2 + segLength <= bytes.count else { break }
            let bodyStart = tailStart + 4
            let bodyLength = segLength - 2
            if bodyLength >= jpegPrefix.count,
               Array(bytes[bodyStart..<(bodyStart + jpegPrefix.count)]) == [UInt8](jpegPrefix)
            {
                tailStart += 2 + segLength
                continue
            }
            break
        }

        var segment: [UInt8] = [0xFF, 0xFE]
        let totalLength = UInt16(segmentPayloadLength + 2)
        segment.append(UInt8((totalLength >> 8) & 0xFF))
        segment.append(UInt8(totalLength & 0xFF))
        segment.append(contentsOf: jpegPrefix)
        segment.append(contentsOf: payload)

        var output = Data()
        output.reserveCapacity(insertOffset + segment.count + (bytes.count - tailStart))
        output.append(contentsOf: bytes[0..<insertOffset])
        output.append(contentsOf: segment)
        output.append(contentsOf: bytes[tailStart..<bytes.count])
        return output
    }

    private static func extractJPEG(from data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
        var offset = 2
        while offset + 2 <= bytes.count {
            // Skip fill 0xFF bytes per JPEG marker syntax.
            while offset < bytes.count, bytes[offset] == 0xFF { offset += 1 }
            guard offset < bytes.count else { return nil }
            let marker = bytes[offset]
            offset += 1

            // Stop at Start of Scan (0xDA) or End of Image (0xD9).
            if marker == 0xDA || marker == 0xD9 { return nil }
            // Standalone markers without length field (RST0-RST7, TEM, SOI).
            if (0xD0...0xD8).contains(marker) || marker == 0x01 { continue }

            guard offset + 2 <= bytes.count else { return nil }
            let segLength = Int(readBigEndianUInt16(bytes, at: offset))
            guard segLength >= 2, offset + segLength <= bytes.count else { return nil }
            let bodyStart = offset + 2
            let bodyLength = segLength - 2

            if marker == 0xFE, bodyLength > jpegPrefix.count,
               bodyLength - jpegPrefix.count <= maximumPayloadBytes,
               Array(bytes[bodyStart..<(bodyStart + jpegPrefix.count)]) == [UInt8](jpegPrefix)
            {
                return Data(bytes[(bodyStart + jpegPrefix.count)..<(bodyStart + bodyLength)])
            }
            offset += segLength
        }
        return nil
    }

    private static func stripJPEG(from data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }

        var output = Data()
        output.reserveCapacity(bytes.count)
        output.append(contentsOf: bytes[0..<2])
        var offset = 2
        var removedAny = false

        while offset < bytes.count {
            let segmentStart = offset
            guard bytes[offset] == 0xFF else {
                output.append(contentsOf: bytes[offset..<bytes.count])
                break
            }
            while offset < bytes.count, bytes[offset] == 0xFF { offset += 1 }
            guard offset < bytes.count else {
                output.append(contentsOf: bytes[segmentStart..<bytes.count])
                break
            }
            let marker = bytes[offset]
            offset += 1

            // Start of Scan (0xDA) or End of Image (0xD9): copy rest verbatim.
            if marker == 0xDA || marker == 0xD9 {
                output.append(contentsOf: bytes[segmentStart..<bytes.count])
                break
            }
            // Standalone markers without length field.
            if (0xD0...0xD8).contains(marker) || marker == 0x01 {
                output.append(contentsOf: bytes[segmentStart..<offset])
                continue
            }
            guard offset + 2 <= bytes.count else { return nil }
            let segLength = Int(readBigEndianUInt16(bytes, at: offset))
            guard segLength >= 2, offset + segLength <= bytes.count else { return nil }
            let bodyStart = offset + 2
            let bodyLength = segLength - 2
            let segmentEnd = offset + segLength

            if marker == 0xFE,
               bodyLength >= jpegPrefix.count,
               Array(bytes[bodyStart..<(bodyStart + jpegPrefix.count)]) == [UInt8](jpegPrefix)
            {
                removedAny = true
            } else {
                output.append(contentsOf: bytes[segmentStart..<segmentEnd])
            }
            offset = segmentEnd
        }
        return removedAny ? output : data
    }

    // MARK: - Binary Helpers & IEEE CRC-32

    private static func readBigEndianUInt16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
    }

    private static func readBigEndianUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func appendBigEndianUInt32(_ value: UInt32, to buffer: inout [UInt8]) {
        buffer.append(UInt8((value >> 24) & 0xFF))
        buffer.append(UInt8((value >> 16) & 0xFF))
        buffer.append(UInt8((value >> 8) & 0xFF))
        buffer.append(UInt8(value & 0xFF))
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        var c = UInt32(index)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    private static func crc32(_ slice: ArraySlice<UInt8>) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in slice {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}
