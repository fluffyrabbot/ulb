// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// One deferred media archival job written when an inline browser-extension fetch fails or times
/// out and falls back to a link or text placeholder in the store.
///
/// The queue file lives strictly outside the plain-folder store in the OS cache directory and is
/// treated as untrusted, disposable retry state: deleting or corrupting it loses zero saved data.
package struct PendingMediaJob: Codable, Sendable, Equatable {
    package struct Download: Codable, Sendable, Equatable {
        package let mediaRawValue: String
        package let url: URL
        package let title: String?
        package fileprivate(set) var pageURL: URL?
        package let pageTitle: String?
        package let externalReactionRawValue: String?
        package let product: ProductSnapshot?

        package init(
            mediaRawValue: String,
            url: URL,
            title: String? = nil,
            pageURL: URL? = nil,
            pageTitle: String? = nil,
            externalReactionRawValue: String? = nil,
            product: ProductSnapshot? = nil
        ) {
            self.mediaRawValue = mediaRawValue
            self.url = url
            self.title = title
            self.pageURL = pageURL.map(DiscordAddress.sanitizingProvenanceURL)
            self.pageTitle = pageTitle
            self.externalReactionRawValue = externalReactionRawValue
            self.product = product
        }

        package init(_ download: BrowserMediaDownload) {
            self.init(
                mediaRawValue: download.media.rawValue,
                url: download.url,
                title: download.title,
                pageURL: download.durablePageURL,
                pageTitle: download.pageTitle,
                externalReactionRawValue: download.externalReaction?.rawValue,
                product: download.product
            )
        }

        /// Re-validates the serialized download against `BrowserCapturePlanner` and external
        /// reaction CDN allowlists so tampered queue entries fail closed.
        package func validatedDownload(expectedExternalReaction: ExternalReaction?) -> BrowserMediaDownload? {
            guard let media = BrowserMedia(rawValue: mediaRawValue),
                  let validatedURL = BrowserCapturePlanner.webAddress(url.absoluteString),
                  !DiscordAddress.containsSignedAttachmentToken(validatedURL)
            else { return nil }
            let validatedPageURL = pageURL.flatMap { BrowserCapturePlanner.webAddress($0.absoluteString) }
                .map(DiscordAddress.sanitizingProvenanceURL)
            let validatedTitle = title.flatMap(BrowserCapturePlanner.title)
            let validatedPageTitle = pageTitle.flatMap(BrowserCapturePlanner.title)
            let validatedProduct = product?.sanitized()

            if let expectedExternalReaction {
                guard externalReactionRawValue == expectedExternalReaction.rawValue,
                      let allowedURL = expectedExternalReaction.copy(of: media, at: validatedURL)
                else { return nil }
                return BrowserMediaDownload(
                    media: media,
                    url: allowedURL,
                    title: validatedTitle,
                    pageURL: validatedPageURL,
                    pageTitle: validatedPageTitle,
                    externalReaction: expectedExternalReaction,
                    product: validatedProduct
                )
            }

            guard externalReactionRawValue == nil else { return nil }
            return BrowserMediaDownload(
                media: media,
                url: validatedURL,
                title: validatedTitle,
                pageURL: validatedPageURL,
                pageTitle: validatedPageTitle,
                externalReaction: nil,
                product: validatedProduct
            )
        }
    }

    package let id: String
    package let storePath: String
    package let reactionIdentifier: ReactionID
    package let placeholderItemIdentifier: ItemID
    package let placeholderFingerprint: ItemStore.PlaceholderFingerprint?
    package let captureDateMilliseconds: Int64
    package let method: Provenance.Method
    package let externalReactionRawValue: String?
    package let subjectURL: URL?
    package let title: String?
    package fileprivate(set) var pageURL: URL?
    package let pageTitle: String?
    package let application: SourceApplication?
    package let product: ProductSnapshot?
    package fileprivate(set) var downloads: [Download]
    package let enqueuedAtMilliseconds: Int64
    package var attempts: Int
    package var nextAttemptMilliseconds: Int64

    package init(
        id: String = UUID().uuidString,
        storePath: String,
        reactionIdentifier: ReactionID,
        placeholderItemIdentifier: ItemID,
        placeholderFingerprint: ItemStore.PlaceholderFingerprint? = nil,
        captureDateMilliseconds: Int64,
        method: Provenance.Method,
        externalReactionRawValue: String? = nil,
        subjectURL: URL? = nil,
        title: String? = nil,
        pageURL: URL? = nil,
        pageTitle: String? = nil,
        application: SourceApplication? = nil,
        product: ProductSnapshot? = nil,
        downloads: [Download],
        enqueuedAtMilliseconds: Int64,
        attempts: Int = 0,
        nextAttemptMilliseconds: Int64? = nil
    ) {
        self.id = id
        self.storePath = storePath
        self.reactionIdentifier = reactionIdentifier
        self.placeholderItemIdentifier = placeholderItemIdentifier
        self.placeholderFingerprint = placeholderFingerprint
        self.captureDateMilliseconds = captureDateMilliseconds
        self.method = method
        self.externalReactionRawValue = externalReactionRawValue
        self.subjectURL = subjectURL
        self.title = title
        self.pageURL = pageURL.map(DiscordAddress.sanitizingProvenanceURL)
        self.pageTitle = pageTitle
        self.application = application
        self.product = product
        self.downloads = downloads
        self.enqueuedAtMilliseconds = enqueuedAtMilliseconds
        self.attempts = attempts
        self.nextAttemptMilliseconds = nextAttemptMilliseconds ?? enqueuedAtMilliseconds
    }
}

/// Process- and thread-safe persistent retry queue for detached background media archival.
///
/// Serialized with kernel advisory locks (`FileLock`) and atomic `O_NOFOLLOW` `0o600` writes
/// (`VerifiedPath`), bounded in entry count, byte size, retry attempts, and wall-clock lifetime.
package struct PendingMediaQueue: Sendable {
    package static let disableEnvironmentKey = "LIKE_BUTTON_DISABLE_PENDING_MEDIA_QUEUE"
    package static let environmentKey = "LIKE_BUTTON_PENDING_MEDIA_QUEUE_FILE"
    package static let currentVersion = 1
    package static let maximumJobCount = 500
    package static let maximumAttempts = 3
    package static let maximumFileBytes = 4 * 1024 * 1024
    package static let expirationInterval: TimeInterval = 24 * 60 * 60
    package static let retryDelays: [TimeInterval] = [15, 60, 300]

    package let file: URL

    package init(file: URL) {
        self.file = file
    }

    package var lockURL: URL {
        file.deletingLastPathComponent().appending(path: ".\(file.lastPathComponent).lock")
    }

    /// Default OS-cache location for the pending media queue, or `nil` when disabled.
    package static func defaultFile(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        if environment[disableEnvironmentKey] == "1" { return nil }
        if let explicit = environment[environmentKey], !explicit.isEmpty {
            return URL(fileURLWithPath: explicit, isDirectory: false)
        }
        return StoreCatalogCache.defaultDirectory(environment: environment)
            .deletingLastPathComponent()
            .appending(path: "pending-media.json", directoryHint: .notDirectory)
    }

    /// Returns the default queue for `storeDirectory`, or `nil` when disabled or when
    /// `storeDirectory` lives inside a temporary directory (unless overridden via `environmentKey`).
    package static func defaultQueue(
        for storeDirectory: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> PendingMediaQueue? {
        if environment[disableEnvironmentKey] == "1" { return nil }
        if let explicit = environment[environmentKey], !explicit.isEmpty {
            return PendingMediaQueue(file: URL(fileURLWithPath: explicit, isDirectory: false))
        }
        let storePath = StoreLocation.comparablePath(of: storeDirectory.resolvingSymlinksInPath())
        if StoreCatalogCache.isTemporaryDirectoryPath(storePath, environment: environment) {
            return nil
        }
        return defaultFile(environment: environment).map(PendingMediaQueue.init(file:))
    }

    private struct FileContents: Codable {
        var version: Int
        var jobs: [PendingMediaJob]
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    package enum QueueError: Error, Equatable {
        case unsupportedVersion(Int)
        case byteBudgetExceeded
    }

    /// Returns persisted jobs for display and scheduling. A failed read prevents all mutations.
    package func jobs() -> [PendingMediaJob] {
        do {
            return try read()
        } catch {
            HostLog.error("Reading pending media queue failed: \(String(describing: error))")
            return []
        }
    }

    /// Returns jobs eligible for processing at `now`, optionally filtered to one store path.
    package func dueJobs(storePath: String? = nil, now: Date = Date()) -> [PendingMediaJob] {
        let nowMilliseconds = now.unixMilliseconds
        let normalizedStorePath = storePath.map {
            NativeMessagingHost.storePath(of: URL(fileURLWithPath: $0, isDirectory: true))
        }
        return jobs().filter { job in
            guard !Self.isExpired(job, nowMilliseconds: nowMilliseconds),
                  job.attempts < Self.maximumAttempts,
                  job.nextAttemptMilliseconds <= nowMilliseconds
            else { return false }
            if let normalizedStorePath {
                return job.storePath == normalizedStorePath
            }
            return true
        }
    }

    /// Enqueues `job`, pruning expired entries, deduplicating by `(storePath, placeholderItemIdentifier)`,
    /// and enforcing `maximumJobCount`. Refuses to serialize signed Discord attachment URLs to disk.
    package func enqueue(_ job: PendingMediaJob, now: Date = Date()) throws {
        guard !job.downloads.isEmpty,
              !job.downloads.contains(where: { DiscordAddress.containsSignedAttachmentToken($0.url) })
        else { return }
        try mutate(now: now) { entries in
            if let existingIndex = entries.firstIndex(where: {
                $0.storePath == job.storePath && $0.placeholderItemIdentifier == job.placeholderItemIdentifier
            }) {
                entries[existingIndex] = job
            } else {
                entries.append(job)
            }
            if entries.count > Self.maximumJobCount {
                entries.removeFirst(entries.count - Self.maximumJobCount)
            }
        }
    }

    /// Removes the job matching `jobID` if present.
    package func remove(jobID: String, now: Date = Date()) throws {
        try mutate(now: now) { entries in
            entries.removeAll { $0.id == jobID }
        }
    }

    /// Records a failed background attempt for `jobID`. Returns `true` if the job remains queued
    /// for a later retry, or `false` if it exceeded `maximumAttempts` and was removed.
    @discardableResult
    package func recordFailure(jobID: String, now: Date = Date()) throws -> Bool {
        let nowMilliseconds = now.unixMilliseconds
        return try mutate(now: now) { entries in
            guard let index = entries.firstIndex(where: { $0.id == jobID }) else { return false }
            let nextAttemptCount = entries[index].attempts + 1
            if nextAttemptCount >= Self.maximumAttempts {
                entries.remove(at: index)
                return false
            }
            let delayIndex = min(nextAttemptCount - 1, Self.retryDelays.count - 1)
            let delayMilliseconds = Int64((Self.retryDelays[delayIndex] * 1000).rounded())
            entries[index].attempts = nextAttemptCount
            entries[index].nextAttemptMilliseconds = nowMilliseconds + delayMilliseconds
            return true
        }
    }

    /// Removes expired or exhausted jobs and returns the number dropped.
    @discardableResult
    package func pruneExpired(now: Date = Date()) throws -> Int {
        try mutate(now: now, prune: false) { entries in
            let before = entries.count
            Self.removeExpired(from: &entries, nowMilliseconds: now.unixMilliseconds)
            return before - entries.count
        }
    }

    private static func isExpired(_ job: PendingMediaJob, nowMilliseconds: Int64) -> Bool {
        let lifetimeMilliseconds = Int64((expirationInterval * 1000).rounded())
        let (elapsed, overflow) = nowMilliseconds.subtractingReportingOverflow(job.enqueuedAtMilliseconds)
        return overflow ? job.enqueuedAtMilliseconds < nowMilliseconds : elapsed > lifetimeMilliseconds
    }

    private static func removeExpired(from entries: inout [PendingMediaJob], nowMilliseconds: Int64) {
        entries.removeAll { isExpired($0, nowMilliseconds: nowMilliseconds) || $0.attempts >= maximumAttempts }
    }

    @discardableResult
    private func mutate<Result>(
        now: Date, prune: Bool = true, _ body: (inout [PendingMediaJob]) -> Result
    ) throws -> Result {
        try VerifiedPath.ensureDirectory(file.deletingLastPathComponent(), create: true)
        return try FileLock.withLock(at: lockURL) {
            var entries = try read()
            if prune { Self.removeExpired(from: &entries, nowMilliseconds: now.unixMilliseconds) }
            let result = body(&entries)
            for index in entries.indices {
                entries[index].pageURL = entries[index].pageURL.map(DiscordAddress.sanitizingProvenanceURL)
                for download in entries[index].downloads.indices {
                    let pageURL = entries[index].downloads[download].pageURL
                    entries[index].downloads[download].pageURL = pageURL.map(DiscordAddress.sanitizingProvenanceURL)
                }
            }
            let encoded = try Self.makeEncoder().encode(FileContents(version: Self.currentVersion, jobs: entries))
            guard encoded.count <= Self.maximumFileBytes else { throw QueueError.byteBudgetExceeded }
            try VerifiedPath.write(encoded, to: file)
            return result
        }
    }

    private func read() throws -> [PendingMediaJob] {
        do {
            let data = try VerifiedPath.localData(file, limit: Self.maximumFileBytes)
            let decoded = try JSONDecoder().decode(FileContents.self, from: data)
            guard decoded.version == Self.currentVersion else { throw QueueError.unsupportedVersion(decoded.version) }
            return decoded.jobs
        } catch where VerifiedPath.isMissingFileError(error) && !FileAvailability.hasCloudPlaceholder(for: file) {
            return []
        }
    }
}
