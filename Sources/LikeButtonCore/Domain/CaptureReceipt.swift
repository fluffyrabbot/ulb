// SPDX-License-Identifier: MIT

import Foundation

/// Privacy-projected record of a single capture, upgrade, import summary, or failure.
///
/// Stores strictly opaque identifiers, counts, byte sizes, and fixed outcome/error enums —
/// never filenames (which can embed copied clipboard text), raw clipboard contents, localized
/// OS error strings, or signed Discord CDN tokens (`ex`/`is`/`hm`).
public struct CaptureReceipt: Codable, Equatable, Identifiable, Sendable {
    public enum Outcome: String, Codable, Sendable, Equatable {
        case saved
        case upgradedFromQueue = "upgraded-from-queue"
        case queuedMedia = "queued-media"
        case partialFailure = "partial-failure"
        case linkFallback = "link-fallback"
        case duplicateSkipped = "duplicate-skipped"
        case superseded
        case importedSummary = "imported-summary"
        case failed
    }

    public enum ErrorCategory: String, Codable, Sendable, Equatable {
        case storeMissing = "store-missing"
        case storeBeingMoved = "store-being-moved"
        case permissionDenied = "permission-denied"
        case mediaUnavailable = "media-unavailable"
        case notRecorded = "not-recorded"
        case storageFull = "storage-full"
        case ioError = "io-error"
        case unknown

        /// Classifies an arbitrary thrown error into a fixed, non-PII error category.
        public static func classify(_ error: any Error) -> ErrorCategory {
            if let storeError = error as? StoreError {
                switch storeError {
                case .beingMoved: return .storeBeingMoved
                case .notDownloaded: return .ioError
                default: return .ioError
                }
            }
            let nsError = error as NSError
            if nsError.domain == NSPOSIXErrorDomain {
                switch Int32(nsError.code) {
                case EACCES, EPERM: return .permissionDenied
                case ENOSPC, EDQUOT: return .storageFull
                case ENOENT: return .storeMissing
                default: return .ioError
                }
            }
            if nsError.domain == NSCocoaErrorDomain {
                switch nsError.code {
                case CocoaError.fileWriteNoPermission.rawValue, CocoaError.fileReadNoPermission.rawValue:
                    return .permissionDenied
                case CocoaError.fileWriteOutOfSpace.rawValue:
                    return .storageFull
                case CocoaError.fileNoSuchFile.rawValue, CocoaError.fileReadNoSuchFile.rawValue:
                    return .storeMissing
                default:
                    return .ioError
                }
            }
            return .unknown
        }

        public var summary: String {
            switch self {
            case .storeMissing: "Archive folder is unavailable."
            case .storeBeingMoved: "Archive folder is being moved."
            case .permissionDenied: "Folder permission denied."
            case .mediaUnavailable: "Media could not be downloaded."
            case .notRecorded: "Site recording is turned off."
            case .storageFull: "Not enough disk space."
            case .ioError: "Could not write to the archive folder."
            case .unknown: "Capture could not be completed."
            }
        }
    }

    public static let currentVersion = 1

    public let id: UUID
    /// Optional unified capture identity correlating initial capture, pending retry,
    /// deferred media upgrade, and lifecycle records.
    public let captureID: UUID?
    public let timestampMilliseconds: Int64
    public let method: Provenance.Method
    public let externalReaction: String?
    public let reactionID: ReactionID
    public var itemUUIDs: [UUID]
    public let itemKind: String
    public var itemCount: Int
    public let byteCount: Int64
    public let outcome: Outcome
    public let omittedMediaCount: Int
    public let skippedCount: Int
    public let errorCode: ErrorCategory?

    public var timestamp: Date {
        Date.fromUnixMilliseconds(timestampMilliseconds)
    }

    public init(
        id: UUID = UUID(),
        captureID: UUID? = nil,
        timestamp: Date = Date(),
        method: Provenance.Method,
        externalReaction: String? = nil,
        reactionID: ReactionID,
        itemUUIDs: [UUID] = [],
        itemKind: String,
        itemCount: Int,
        byteCount: Int64 = 0,
        outcome: Outcome,
        omittedMediaCount: Int = 0,
        skippedCount: Int = 0,
        errorCode: ErrorCategory? = nil
    ) {
        self.id = id
        self.captureID = captureID
        self.timestampMilliseconds = timestamp.unixMilliseconds
        self.method = method
        self.externalReaction = externalReaction
        self.reactionID = reactionID
        self.itemUUIDs = Array(itemUUIDs.prefix(16))
        self.itemKind = itemKind
        self.itemCount = max(0, itemCount)
        self.byteCount = max(0, byteCount)
        self.outcome = outcome
        self.omittedMediaCount = max(0, omittedMediaCount)
        self.skippedCount = max(0, skippedCount)
        self.errorCode = errorCode
    }
}
