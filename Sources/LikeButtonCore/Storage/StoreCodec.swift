import Foundation

/// Shared JSON encoders/decoder, item metadata codecs, and bounded UTF-8 text readers.
package enum StoreCodec {
    static let legacyRecordAttributeName = "com.memorysynchub.universal-like-button.record"
    #if canImport(Darwin)
    static let recordAttributeName = "com.memorysynchub.universal-like-button.record#S"
    #else
    static let recordAttributeName = legacyRecordAttributeName
    #endif
    static var recordAttributeNames: [String] {
        #if canImport(Darwin)
        [recordAttributeName, legacyRecordAttributeName]
        #else
        [recordAttributeName]
        #endif
    }
    static let recordVersion = 1
    static let textPreviewByteLimit = 4096
    static let maximumTextSize = 1024 * 1024

    struct Record: Codable, Equatable {
        var version: Int
        var captureDate: Int64
        var provenance: Provenance
    }

    struct ReactionRecord: Codable, Equatable {
        var version: Int
        var id: ReactionID
        var icon: ReactionIcon
        var external: String?
    }

    struct ReactionGroupsRecord: Codable, Equatable {
        var version: Int
        var groups: [ReactionGroup]
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static let prettyEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    static let exportEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    static let decoder = JSONDecoder()

    static func readRecord(of file: URL) -> Record? {
        if let data = ExtendedAttribute.value(recordAttributeName, of: file) {
            return try? decoder.decode(Record.self, from: data)
        }
        guard legacyRecordAttributeName != recordAttributeName,
              let legacyData = ExtendedAttribute.value(legacyRecordAttributeName, of: file)
        else { return nil }
        return try? decoder.decode(Record.self, from: legacyData)
    }

    static func hasRecordAttribute(on file: URL) -> Bool {
        recordAttributeNames.contains { ExtendedAttribute.value($0, of: file) != nil }
    }

    static func writeMetadata(record: Record, on file: URL, allowOnlyLackOfRoom: Bool) throws {
        do {
            try ExtendedAttribute.set(recordAttributeName, to: encoder.encode(record), on: file)
        } catch ExtendedAttribute.Failure.lackOfRoom where allowOnlyLackOfRoom {
            // Keep content even when filesystem lacks extended-attribute room.
        } catch {
            if allowOnlyLackOfRoom { throw error }
        }
        let whereFrom = [record.provenance.sourceURL, record.provenance.pageURL].compactMap { $0?.absoluteString }
        if !whereFrom.isEmpty { try? WhereFrom.write(whereFrom, on: file) }
    }

    static func provenanceFromWhereFrom(of file: URL) -> Provenance {
        let urls = WhereFrom.addresses(of: file).compactMap { URL(string: $0) }
        return Provenance(method: nil, sourceURL: urls.first, pageURL: urls.dropFirst().first)
    }

    static func readUTF8Text(from file: URL, maxBytes: Int) -> String? {
        guard maxBytes >= 0, let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        do {
            guard let data = try handle.read(upToCount: maxBytes + 1) else {
                return ""
            }
            if data.count <= maxBytes {
                return String(data: data, encoding: .utf8)
            }
            return decodeUTF8Prefix(data.prefix(maxBytes))
        } catch {
            return nil
        }
    }

    private static func decodeUTF8Prefix(_ data: Data) -> String? {
        guard !data.isEmpty else { return "" }
        if let text = String(data: data, encoding: .utf8) { return text }
        let tail = Array(data.suffix(4))
        var continuationCount = 0
        for byte in tail.reversed() {
            if (byte & 0xC0) == 0x80 {
                continuationCount += 1
            } else {
                let expectedLength: Int
                if (byte & 0x80) == 0 {
                    expectedLength = 1
                } else if (byte & 0xE0) == 0xC0 {
                    expectedLength = 2
                } else if (byte & 0xF0) == 0xE0 {
                    expectedLength = 3
                } else if (byte & 0xF8) == 0xF0 {
                    expectedLength = 4
                } else {
                    return nil
                }
                let partialLength = 1 + continuationCount
                if partialLength < expectedLength, data.count >= partialLength {
                    return String(data: data.dropLast(partialLength), encoding: .utf8)
                }
                return nil
            }
        }
        return nil
    }
}
