// SPDX-License-Identifier: MIT

import Foundation

/// Shared JSON encoders/decoder, item metadata codecs, and bounded UTF-8 text readers.
package enum StoreCodec {
    #if canImport(Darwin)
    static let recordAttributeName = "com.memorysynchub.universal-like-button.record#S"
    #else
    static let recordAttributeName = "com.memorysynchub.universal-like-button.record"
    #endif
    static let recordVersion = 1
    static let textPreviewByteLimit = 4096
    static let maximumTextSize = 1024 * 1024

    struct Record: Codable, Equatable {
        var version: Int
        var captureDate: Int64
        var provenance: Provenance
        var linkURL: URL? = nil
        var itemUUID: UUID? = nil
    }

    struct ReactionRecord: Codable, Equatable {
        var version: Int
        var id: ReactionID
        var icon: ReactionIcon
        var external: String?
    }

    /// `.reaction-display.json`: supplementary display and custody metadata stored beside
    /// `.reaction.json` so older builds rewriting `.reaction.json` never drop these fields.
    /// Preserves unknown future keys on round-trip updates.
    struct ReactionDisplayRecord: Codable, Equatable {
        enum RawJSONValue: Codable, Equatable {
            case null
            case bool(Bool)
            case number(Double)
            case string(String)
            case array([RawJSONValue])
            case object([String: RawJSONValue])

            init(from decoder: Decoder) throws {
                let single = try decoder.singleValueContainer()
                if single.decodeNil() { self = .null }
                else if let value = try? single.decode(Bool.self) { self = .bool(value) }
                else if let value = try? single.decode(Double.self) { self = .number(value) }
                else if let value = try? single.decode(String.self) { self = .string(value) }
                else if let value = try? single.decode([RawJSONValue].self) { self = .array(value) }
                else if let value = try? single.decode([String: RawJSONValue].self) { self = .object(value) }
                else { throw DecodingError.dataCorruptedError(in: single, debugDescription: "Unsupported JSON value") }
            }

            func encode(to encoder: Encoder) throws {
                var single = encoder.singleValueContainer()
                switch self {
                case .null: try single.encodeNil()
                case .bool(let value): try single.encode(value)
                case .number(let value): try single.encode(value)
                case .string(let value): try single.encode(value)
                case .array(let value): try single.encode(value)
                case .object(let value): try single.encode(value)
                }
            }
        }

        private struct DynamicKey: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        var version: Int
        var detachOnly: Bool?
        var detached: Bool?
        var archiveOnly: Bool?
        var writeLayout: BucketWriteLayout?
        var readsRecursively: Bool?
        var namingPreset: BucketNamingPreset?
        var unknownFields: [String: RawJSONValue] = [:]

        private enum CodingKeys: String, CodingKey {
            case version, detachOnly, detached, archiveOnly, writeLayout, readsRecursively, namingPreset
        }

        init(
            version: Int,
            detachOnly: Bool? = nil,
            detached: Bool? = nil,
            archiveOnly: Bool? = nil,
            writeLayout: BucketWriteLayout? = nil,
            readsRecursively: Bool? = nil,
            namingPreset: BucketNamingPreset? = nil,
            unknownFields: [String: RawJSONValue] = [:]
        ) {
            self.version = version
            self.detachOnly = detachOnly
            self.detached = detached
            self.archiveOnly = archiveOnly
            self.writeLayout = writeLayout
            self.readsRecursively = readsRecursively
            self.namingPreset = namingPreset
            self.unknownFields = unknownFields
        }

        init(from decoder: Decoder) throws {
            let raw = try [String: RawJSONValue](from: decoder)
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            detachOnly = try container.decodeIfPresent(Bool.self, forKey: .detachOnly)
            detached = try container.decodeIfPresent(Bool.self, forKey: .detached)
            archiveOnly = try container.decodeIfPresent(Bool.self, forKey: .archiveOnly)
            writeLayout = try container.decodeIfPresent(BucketWriteLayout.self, forKey: .writeLayout)
            readsRecursively = try container.decodeIfPresent(Bool.self, forKey: .readsRecursively)
            namingPreset = try container.decodeIfPresent(BucketNamingPreset.self, forKey: .namingPreset)
            unknownFields = raw.filter { CodingKeys(rawValue: $0.key) == nil }
        }

        func encode(to encoder: Encoder) throws {
            var dynamic = encoder.container(keyedBy: DynamicKey.self)
            for (key, value) in unknownFields {
                if let codingKey = DynamicKey(stringValue: key) {
                    try dynamic.encode(value, forKey: codingKey)
                }
            }
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(version, forKey: .version)
            try container.encodeIfPresent(detachOnly, forKey: .detachOnly)
            try container.encodeIfPresent(detached, forKey: .detached)
            try container.encodeIfPresent(archiveOnly, forKey: .archiveOnly)
            try container.encodeIfPresent(writeLayout, forKey: .writeLayout)
            try container.encodeIfPresent(readsRecursively, forKey: .readsRecursively)
            try container.encodeIfPresent(namingPreset, forKey: .namingPreset)
        }
    }

    /// `.store.json`: what the store is, apart from its folder (`StoreID`).
    struct StoreRecord: Codable, Equatable {
        var version: Int
        var id: StoreID
    }

    struct ReactionGroupsRecord: Codable, Equatable {
        var version: Int
        var groups: [ReactionGroup]
    }

    package static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    package static let prettyEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    package static let prettyExportEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    package static let exportEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    package static let decoder = JSONDecoder()

    static func fileFingerprint(at file: URL) throws -> SnapshotEntryCache.FileFingerprint {
        guard let fingerprint = SnapshotEntryCache.FileFingerprint.of(file) else { throw CocoaError(.fileReadUnknown) }
        return fingerprint
    }

    static func readRecord(of file: URL) -> Record? {
        guard let data = try? VerifiedPath.withLocalFileAccess({ ExtendedAttribute.value(recordAttributeName, of: file) }) else { return nil }
        return try? decoder.decode(Record.self, from: data)
    }

    static func hasRecordAttribute(on file: URL) -> Bool {
        (try? VerifiedPath.withLocalFileAccess { ExtendedAttribute.value(recordAttributeName, of: file) }) != nil
    }

    static func writeMetadata(record: Record, on file: URL, allowLackOfRoom: Bool) throws {
        do {
            try ExtendedAttribute.set(recordAttributeName, to: encoder.encode(record), on: file)
        } catch ExtendedAttribute.Failure.lackOfRoom where allowLackOfRoom {
            // Keep content even when filesystem lacks extended-attribute room.
        }
        let whereFrom = [record.provenance.sourceURL, record.provenance.pageURL].compactMap { $0?.absoluteString }
        if !whereFrom.isEmpty { try? WhereFrom.write(whereFrom, on: file) }
    }

    static func provenanceFromWhereFrom(of file: URL) -> Provenance {
        let addresses = (try? VerifiedPath.withLocalFileAccess { WhereFrom.addresses(of: file) }) ?? []
        let urls = addresses.compactMap { WebURL(string: $0, trimWhitespace: true)?.url }
        return Provenance(method: nil, sourceURL: urls.first, pageURL: urls.dropFirst().first)
    }

    static func readUTF8Text(from file: URL, maxBytes: Int) -> String? {
        guard (0..<Int.max).contains(maxBytes), let data = try? VerifiedPath.localPrefix(file, count: maxBytes + 1)
        else { return nil }
        if data.count <= maxBytes { return String(data: data, encoding: .utf8) }
        return decodeUTF8Prefix(data.prefix(maxBytes))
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

enum StoreMetadataRead<Value> {
    case loaded(Value)
    case confirmedAbsent
    case unavailable
    case damaged
    case unsupported

    var value: Value? {
        if case .loaded(let value) = self { return value }
        return nil
    }

    /// The value a change starts from. A file in the cloud is asked for, and the change refused.
    func valueForMutation(at file: URL) throws -> Value? {
        switch self {
        case .loaded(let value): return value
        case .confirmedAbsent: return nil
        case .unavailable:
            FileAvailability.requestDownloadIfUbiquitous(file)
            throw StoreError.notDownloaded(file)
        case .damaged: throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: file])
        case .unsupported: throw CocoaError(.fileReadUnknown, userInfo: [
            NSURLErrorKey: file, NSLocalizedDescriptionKey: "Unsupported store metadata format."
        ])
        }
    }

    static func read(
        _ file: URL, isDataless: (URL) -> Bool, decode: (Data) -> Self
    ) -> Self {
        if isDataless(file) { return .unavailable }
        do {
            return decode(try VerifiedPath.localData(file, limit: StoreCodec.maximumTextSize))
        } catch CocoaError.fileReadTooLarge {
            return .damaged
        } catch where VerifiedPath.isMissingFileError(error) {
            let placeholder = FileAvailability.cloudPlaceholderURL(for: file)
            do {
                _ = try FileManager.default.attributesOfItem(atPath: placeholder.nativePath)
                return .unavailable
            } catch where VerifiedPath.isMissingFileError(error) {
                return .confirmedAbsent
            } catch {
                return .unavailable
            }
        } catch {
            return .unavailable
        }
    }
}
