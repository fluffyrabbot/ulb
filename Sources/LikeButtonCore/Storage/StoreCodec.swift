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

    /// `.store.json`: what the store is, apart from its folder (`StoreID`).
    struct StoreRecord: Codable, Equatable {
        var version: Int
        var id: StoreID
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

    static func fileFingerprint(at file: URL) throws -> SnapshotEntryCache.FileFingerprint {
        #if os(Windows)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.nativePath)
        guard let size = attributes[.size] as? NSNumber, let modified = attributes[.modificationDate] as? Date else {
            throw CocoaError(.fileReadUnknown)
        }
        return SnapshotEntryCache.FileFingerprint(
            deviceID: 0, inode: 0, fileSize: size.int64Value,
            mtimeNs: Int64(modified.timeIntervalSince1970 * 1_000_000_000), ctimeNs: 0
        )
        #else
        guard let fingerprint = SnapshotEntryCache.FileFingerprint.of(file) else { throw CocoaError(.fileReadUnknown) }
        return fingerprint
        #endif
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
