// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore

/// The bounds on what one share may bring in: through Services on the Mac, and through the
/// Share extension on iOS.
public enum ShareLimits {
    public static let maximumAttachments = 16
    public static let maximumImageBytes = 64 << 20
    public static let maximumTotalBytes = 64 << 20
    public static let maximumTextBytes = 1 << 20
    public static let maximumImageDimension = 16_384
    public static let maximumImagePixelCount = 64_000_000
    public static let maximumImageFrameCount = 512
}

/// Why an attachment of a share was left out before it could be saved.
public enum ShareExtractionFailure: Error, LocalizedError, Sendable, Equatable {
    case fileUnreadable
    case payloadTooLarge
    case providerTimedOut

    public var errorDescription: String? {
        switch self {
        case .fileUnreadable:
            "An attachment could not be read."
        case .payloadTooLarge:
            "An attachment exceeded the share size or image limits."
        case .providerTimedOut:
            "A shared attachment timed out before loading."
        }
    }
}

/// What is left of a share's byte limit, and what was left out of it.
public struct ShareBudget: Sendable {
    public private(set) var remainingBytes: Int
    public private(set) var rejectedCount = 0
    public private(set) var firstRejection: ShareExtractionFailure?

    public init(maximumBytes: Int = ShareLimits.maximumTotalBytes) {
        remainingBytes = max(0, maximumBytes)
    }

    /// Takes `byteCount` from what is left. A reader takes no more than is left.
    public mutating func consume(_ byteCount: Int) {
        precondition(byteCount >= 0 && byteCount <= remainingBytes, "A share took more than its limit left.")
        remainingBytes -= byteCount
    }

    public mutating func reject(_ failure: ShareExtractionFailure) {
        rejectedCount += 1
        if firstRejection == nil { firstRejection = failure }
    }
}

/// A directory under the temporary directory that a share's files are copied into, so that
/// they outlive the share's own copies and are removed once the batch is saved.
public struct ShareStaging: Sendable {
    static let directoryPrefix = "ulb-share-"

    public let directory: URL

    public init() {
        directory = FileManager.default.temporaryDirectory
            .appending(path: Self.directoryPrefix + UUID().uuidString, directoryHint: .isDirectory)
    }

    /// Copies the regular file at `source` in, following no link and keeping its extended
    /// attributes, or refuses it when it is over `maximumBytes`. Each file gets a directory of
    /// its own, so two files of one name are both kept.
    public func stage(_ source: URL, maximumBytes: Int) -> Result<(url: URL, byteCount: Int), ShareExtractionFailure> {
        guard source.isFileURL else { return .failure(.fileUnreadable) }
        guard maximumBytes > 0 else { return .failure(.payloadTooLarge) }
        let accessed = source.startAccessingSecurityScopedResource()
        defer {
            if accessed { source.stopAccessingSecurityScopedResource() }
        }
        let slot = directory.appending(path: String(UUID().uuidString.prefix(8)), directoryHint: .isDirectory)
        let name = source.lastPathComponent.isEmpty ? "Item" : source.lastPathComponent
        do {
            return .success(try VerifiedPath.stageRegularFile(source, into: slot, fileName: name, maximumBytes: maximumBytes))
        } catch let error as POSIXError where error.code == .EFBIG {
            return .failure(.payloadTooLarge)
        } catch {
            return .failure(.fileUnreadable)
        }
    }

    /// Removes the directory and whatever was staged in it.
    public func discard() {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// The payloads read from one share, with the directory their staged files are in, and how
/// many attachments were left out and why the first was.
public struct StagedShareBatch: Sendable, Equatable {
    public var payloads: [SharePayload]
    public let stagingDirectory: URL?
    public var rejectedCount: Int
    public var firstRejection: ShareExtractionFailure?

    public init(
        payloads: [SharePayload],
        stagingDirectory: URL? = nil,
        rejectedCount: Int = 0,
        firstRejection: ShareExtractionFailure? = nil
    ) {
        self.payloads = payloads
        self.stagingDirectory = stagingDirectory
        self.rejectedCount = rejectedCount
        self.firstRejection = firstRejection
    }

    public init(payloads: [SharePayload], budget: ShareBudget, stagingDirectory: URL?) {
        self.init(
            payloads: payloads,
            stagingDirectory: stagingDirectory,
            rejectedCount: budget.rejectedCount,
            firstRejection: budget.firstRejection
        )
    }

    /// Removes the staged files, and only a directory made by `ShareStaging`.
    public func cleanup() {
        guard let stagingDirectory else { return }
        let temporaryDirectory = FileManager.default.temporaryDirectory.standardizedFileURL
        let candidate = stagingDirectory.standardizedFileURL
        guard candidate.deletingLastPathComponent() == temporaryDirectory,
              candidate.lastPathComponent.hasPrefix(ShareStaging.directoryPrefix)
        else { return }
        try? FileManager.default.removeItem(at: candidate)
    }
}
