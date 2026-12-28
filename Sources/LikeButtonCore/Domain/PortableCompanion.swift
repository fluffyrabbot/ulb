// SPDX-License-Identifier: MIT

import Foundation

/// Portable `<fileName>.ulb.json` companion schema preserving full ULB provenance, capture
/// membership, failed-member dispositions, and SHA-256 integrity across filesystems that
/// strip extended attributes (exFAT, FAT32, SMB, zip/tar exports).
///
/// Guarantees:
/// - Joint 255-byte filename budget (`budgetedFileName`) so both `<fileName>` and
///   `<fileName>.ulb.json` remain valid on macOS, Linux, and Windows.
/// - Explicit conflict detection against extended-attribute / embedded image records
///   (never silently overwriting either source).
public struct PortableCompanion: Codable, Sendable, Equatable {
    public static let schemaVersion = 1
    public static let fileSuffix = ".ulb.json"
    public static let maximumCompanionBytes = 2 * 1024 * 1024

    public struct FailedMemberDisposition: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable, Equatable {
            case permanent
            case retryable
        }

        public var mediaKind: String?
        public var disposition: Kind
        public var sourceURL: URL?
        public var omittedCount: Int?

        public init(
            mediaKind: String? = nil,
            disposition: Kind,
            sourceURL: URL? = nil,
            omittedCount: Int? = nil
        ) {
            self.mediaKind = mediaKind
            self.disposition = disposition
            self.sourceURL = sourceURL
            self.omittedCount = omittedCount
        }
    }

    enum MetadataResolution: Sendable, Equatable {
        case none
        case recordOnly(StoreCodec.Record)
        case companionOnly(PortableCompanion)
        case consistent(record: StoreCodec.Record, companion: PortableCompanion)
        case conflict(record: StoreCodec.Record, companion: PortableCompanion, differences: [String])

        var hasConflict: Bool {
            if case .conflict = self { return true }
            return false
        }

        var conflictDetails: [String] {
            if case .conflict(_, _, let differences) = self { return differences }
            return []
        }
    }

    public var schemaVersion: Int
    public var captureID: UUID?
    public var memberID: UUID?
    public var itemUUID: UUID?
    public var captureDateMs: Int64
    public var sourceDateMs: Int64?
    public var provenance: Provenance
    public var linkURL: URL?
    public var mediaKind: String?
    public var failedMembers: [FailedMemberDisposition]?
    /// Exact filename of the sibling media/payload file this companion belongs to.
    public var associatedFileName: String
    /// Raw SHA-256 hex digest of the exact stored payload bytes.
    public var rawSHA256: String?
    /// Logical ULB `ContentDigest` hex (stripping ULB-embedded image chunks).
    public var logicalContentSHA256: String?
    /// Optional raw SHA-256 captured at original acquisition prior to any metadata embedding.
    public var originalAcquisitionSHA256: String?

    public init(
        schemaVersion: Int = PortableCompanion.schemaVersion,
        captureID: UUID? = nil,
        memberID: UUID? = nil,
        itemUUID: UUID? = nil,
        captureDateMs: Int64,
        sourceDateMs: Int64? = nil,
        provenance: Provenance,
        linkURL: URL? = nil,
        mediaKind: String? = nil,
        failedMembers: [FailedMemberDisposition]? = nil,
        associatedFileName: String,
        rawSHA256: String? = nil,
        logicalContentSHA256: String? = nil,
        originalAcquisitionSHA256: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.captureID = captureID
        self.memberID = memberID
        self.itemUUID = itemUUID
        self.captureDateMs = captureDateMs
        self.sourceDateMs = sourceDateMs
        self.provenance = provenance
        self.linkURL = linkURL
        self.mediaKind = mediaKind
        self.failedMembers = failedMembers
        self.associatedFileName = associatedFileName
        self.rawSHA256 = rawSHA256
        self.logicalContentSHA256 = logicalContentSHA256
        self.originalAcquisitionSHA256 = originalAcquisitionSHA256
    }

    public var captureDate: Date {
        Date.fromUnixMilliseconds(captureDateMs)
    }

    /// Companion filename for `payloadFileName` (`"<payloadFileName>.ulb.json"`).
    public static func companionFileName(for payloadFileName: String) -> String {
        "\(payloadFileName)\(fileSuffix)"
    }

    /// Returns true if `fileName` ends with the reserved `.ulb.json` companion suffix.
    public static func isCompanionFileName(_ fileName: String) -> Bool {
        fileName.lowercased().hasSuffix(fileSuffix)
    }

    /// Allocates a filename under the joint 255-byte `PortableFileName` limit reserving space for
    /// `.ulb.json` so both `<fileName>` and `<fileName>.ulb.json` are valid on all filesystems.
    public static func budgetedFileName(
        stem: String,
        suffix: String = "",
        fileExtension: String
    ) -> String {
        PortableFileName.name(
            stem: stem,
            suffix: suffix,
            fileExtension: fileExtension,
            reservedTrailingUTF8Bytes: fileSuffix.utf8.count
        )
    }

    /// Decodes and validates a `.ulb.json` companion payload already read into memory.
    package static func decode(from data: Data) -> PortableCompanion? {
        guard data.count <= maximumCompanionBytes,
              let decoded = try? StoreCodec.decoder.decode(PortableCompanion.self, from: data),
              decoded.schemaVersion == schemaVersion,
              !decoded.associatedFileName.isEmpty,
              VerifiedPath.isComponent(decoded.associatedFileName)
        else { return nil }
        return decoded
    }

    /// Reads and validates a `.ulb.json` companion file without following symlinks or faulting cloud files.
    public static func read(from url: URL) -> PortableCompanion? {
        guard !FileAvailability.isDataless(url),
              !FileAvailability.hasCloudPlaceholder(for: url),
              let data = try? VerifiedPath.localData(url, limit: maximumCompanionBytes)
        else { return nil }
        return decode(from: data)
    }

    /// Writes `companion` atomically to `<payloadURL>.ulb.json` (`O_NOFOLLOW`, `0o600`), validating
    /// joint 255-byte filename limits and association matching.
    @discardableResult
    public static func write(_ companion: PortableCompanion, alongside payloadURL: URL) throws -> URL {
        let siblingName = payloadURL.lastPathComponent
        let targetName = companionFileName(for: siblingName)
        guard targetName.utf8.count <= PortableFileName.maximumFileNameUTF8Bytes,
              VerifiedPath.isComponent(targetName),
              PortableFileName.composed(companion.associatedFileName) == PortableFileName.composed(siblingName)
        else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let targetURL = payloadURL.deletingLastPathComponent()
            .appending(path: targetName, directoryHint: .notDirectory)
        let data = try StoreCodec.prettyExportEncoder.encode(companion)
        try VerifiedPath.write(data, to: targetURL)
        return targetURL
    }

    /// Compares a file's extended-attribute / embedded `StoreCodec.Record` against its sibling
    /// `.ulb.json` companion, surfacing every disagreement explicitly without silent overwrite.
    static func resolve(
        record: StoreCodec.Record?,
        companion: PortableCompanion?,
        expectedFileName: String
    ) -> MetadataResolution {
        switch (record, companion) {
        case (nil, nil):
            return .none
        case (let record?, nil):
            return .recordOnly(record)
        case (nil, let companion?):
            if PortableFileName.composed(companion.associatedFileName) != PortableFileName.composed(expectedFileName) {
                return .none
            }
            return .companionOnly(companion)
        case (let record?, let companion?):
            var differences: [String] = []
            if PortableFileName.composed(companion.associatedFileName) != PortableFileName.composed(expectedFileName) {
                differences.append("associatedFileName ('\(companion.associatedFileName)' vs '\(expectedFileName)')")
            }
            if let rUUID = record.itemUUID, let cUUID = companion.itemUUID, rUUID != cUUID {
                differences.append("itemUUID (\(rUUID.uuidString) vs \(cUUID.uuidString))")
            }
            if record.captureDate != companion.captureDateMs {
                differences.append("captureDate (\(record.captureDate) vs \(companion.captureDateMs))")
            }
            if record.linkURL != companion.linkURL {
                differences.append("linkURL")
            }
            if record.provenance != companion.provenance {
                differences.append("provenance")
            }
            if differences.isEmpty {
                return .consistent(record: record, companion: companion)
            }
            return .conflict(record: record, companion: companion, differences: differences)
        }
    }
}
