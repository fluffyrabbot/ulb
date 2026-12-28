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

        package init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            mediaRawValue = try container.decode(String.self, forKey: .mediaRawValue)
            url = try container.decode(URL.self, forKey: .url)
            title = try container.decodeIfPresent(String.self, forKey: .title)
            pageURL = (try container.decodeIfPresent(URL.self, forKey: .pageURL)).map(DiscordAddress.sanitizingProvenanceURL)
            pageTitle = try container.decodeIfPresent(String.self, forKey: .pageTitle)
            externalReactionRawValue = try container.decodeIfPresent(String.self, forKey: .externalReactionRawValue)
            product = try container.decodeIfPresent(ProductSnapshot.self, forKey: .product)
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
    /// Unified capture identity shared with `CaptureLifecycleStore` and `CaptureReceipt`.
    package let captureID: UUID?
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
    /// When `true` (default), successful background downloads replace and trash the placeholder
    /// item; when `false`, downloads are saved alongside the anchor item (e.g. partial failures
    /// or `keepsWords` posts whose `.txt` transcript is intentionally retained).
    package let replacesPlaceholder: Bool
    package let enqueuedAtMilliseconds: Int64
    package var attempts: Int
    package var nextAttemptMilliseconds: Int64
    /// Durable cross-process lease preventing overlapping coordinators from double-appending
    /// supplementary media or publishing a job after user dismissal.
    package var claimToken: UUID?
    package var claimExpiresAtMilliseconds: Int64?

    private enum CodingKeys: String, CodingKey {
        case id, captureID, storePath, reactionIdentifier, placeholderItemIdentifier, placeholderFingerprint
        case captureDateMilliseconds, method, externalReactionRawValue, subjectURL, title
        case pageURL, pageTitle, application, product, downloads, replacesPlaceholder
        case enqueuedAtMilliseconds, attempts, nextAttemptMilliseconds
        case claimToken, claimExpiresAtMilliseconds
    }

    package init(
        id: String = UUID().uuidString,
        captureID: UUID? = nil,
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
        replacesPlaceholder: Bool = true,
        enqueuedAtMilliseconds: Int64,
        attempts: Int = 0,
        nextAttemptMilliseconds: Int64? = nil,
        claimToken: UUID? = nil,
        claimExpiresAtMilliseconds: Int64? = nil
    ) {
        self.id = id
        self.captureID = captureID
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
        self.replacesPlaceholder = replacesPlaceholder
        self.enqueuedAtMilliseconds = enqueuedAtMilliseconds
        self.attempts = attempts
        self.nextAttemptMilliseconds = nextAttemptMilliseconds ?? enqueuedAtMilliseconds
        self.claimToken = claimToken
        self.claimExpiresAtMilliseconds = claimExpiresAtMilliseconds
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        captureID = try container.decodeIfPresent(UUID.self, forKey: .captureID)
        storePath = try container.decode(String.self, forKey: .storePath)
        reactionIdentifier = try container.decode(ReactionID.self, forKey: .reactionIdentifier)
        placeholderItemIdentifier = try container.decode(ItemID.self, forKey: .placeholderItemIdentifier)
        placeholderFingerprint = try container.decodeIfPresent(ItemStore.PlaceholderFingerprint.self, forKey: .placeholderFingerprint)
        captureDateMilliseconds = try container.decode(Int64.self, forKey: .captureDateMilliseconds)
        method = try container.decode(Provenance.Method.self, forKey: .method)
        externalReactionRawValue = try container.decodeIfPresent(String.self, forKey: .externalReactionRawValue)
        subjectURL = try container.decodeIfPresent(URL.self, forKey: .subjectURL)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        pageURL = (try container.decodeIfPresent(URL.self, forKey: .pageURL)).map(DiscordAddress.sanitizingProvenanceURL)
        pageTitle = try container.decodeIfPresent(String.self, forKey: .pageTitle)
        application = try container.decodeIfPresent(SourceApplication.self, forKey: .application)
        product = try container.decodeIfPresent(ProductSnapshot.self, forKey: .product)
        downloads = try container.decode([Download].self, forKey: .downloads)
        replacesPlaceholder = try container.decodeIfPresent(Bool.self, forKey: .replacesPlaceholder) ?? true
        enqueuedAtMilliseconds = try container.decode(Int64.self, forKey: .enqueuedAtMilliseconds)
        attempts = try container.decode(Int.self, forKey: .attempts)
        nextAttemptMilliseconds = try container.decode(Int64.self, forKey: .nextAttemptMilliseconds)
        claimToken = try container.decodeIfPresent(UUID.self, forKey: .claimToken)
        claimExpiresAtMilliseconds = try container.decodeIfPresent(Int64.self, forKey: .claimExpiresAtMilliseconds)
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
    /// The most jobs kept as given up, until their placeholders are marked.
    package static let maximumGivenUpCount = 100

    package let file: URL

    package init(file: URL) {
        self.file = file
    }

    package var lockURL: URL { LockedJSONFile.lockURL(for: file) }

    /// Legacy OS-cache location used by pre-M0 builds, consulted on read for seamless migration.
    package static func legacyCacheFile(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        StoreCatalogCache.defaultDirectory(environment: environment)
            .deletingLastPathComponent()
            .appending(path: "pending-media.json", directoryHint: .notDirectory)
    }

    /// Durable Application Support location for unresolved pending media jobs, or `nil` when disabled.
    /// Kept outside OS Caches so clearing or rebuilding caches never erases unresolved downloads.
    package static func defaultFile(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        if environment[disableEnvironmentKey] == "1" { return nil }
        return LockedJSONFile.defaultSupportFile(
            named: "pending-media.json",
            environmentKey: environmentKey,
            environment: environment
        )
    }

    /// Returns the default queue for `storeDirectory`, or `nil` when disabled or when
    /// `storeDirectory` lives inside a temporary directory (unless overridden via `environmentKey`).
    package static func defaultQueue(
        for storeDirectory: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> PendingMediaQueue? {
        if environment[disableEnvironmentKey] == "1" { return nil }
        return LockedJSONFile.defaultStoreScopedFile(
            for: storeDirectory,
            fileName: "pending-media.json",
            environmentKey: environmentKey,
            environment: environment
        ).map(PendingMediaQueue.init(file:))
    }

    /// Returns placeholder `ItemID`s with active pending media retries for `storeDirectory`.
    package static func pendingItemIDs(
        for storeDirectory: URL,
        queue: PendingMediaQueue? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Set<ItemID> {
        guard let resolved = queue ?? defaultQueue(for: storeDirectory, environment: environment) else {
            return []
        }
        let storePath = NativeMessagingHost.storePath(of: storeDirectory)
        return Set(resolved.jobs().filter { $0.storePath == storePath }.map(\.placeholderItemIdentifier))
    }

    /// Single-read snapshot of both active and given-up jobs for `storePath`.
    package func snapshot(storePath: String, now: Date = Date()) -> (active: [PendingMediaJob], givenUp: [PendingMediaJob]) {
        guard let entries = try? read() else { return ([], []) }
        let nowMs = now.unixMilliseconds
        var active: [PendingMediaJob] = []
        var givenUp = entries.givenUp.filter { $0.storePath == storePath }
        for job in entries.jobs where job.storePath == storePath {
            if Self.isExpired(job, nowMilliseconds: nowMs) || job.attempts >= Self.maximumAttempts {
                givenUp.append(job)
            } else {
                active.append(job)
            }
        }
        return (active, givenUp)
    }

    package enum RescheduleResult: Sendable, Equatable {
        case deferred
        case dropped
    }

    /// Atomically updates, retries, or gives up on `lookupID` inside a single locked read-modify-write,
    /// avoiding multi-pass read/remove/enqueue/giveUp I/O amplification.
    package func reschedule(
        jobID lookupID: String,
        expectedOnDisk expected: PendingMediaJob,
        updatedAnchorID: ItemID,
        updatedAnchorFingerprint: ItemStore.PlaceholderFingerprint?,
        replacesPlaceholder: Bool,
        retaining downloads: [PendingMediaJob.Download],
        now: Date = Date()
    ) throws -> RescheduleResult {
        try mutate(now: now) { entries in
            guard let index = entries.jobs.firstIndex(where: { $0.id == lookupID }) else {
                return .dropped
            }
            let current = entries.jobs[index]
            guard current == expected else { return .deferred }
            let nextAttempts = current.attempts + 1
            let changedAnchor = updatedAnchorID != expected.placeholderItemIdentifier
            if downloads.isEmpty || nextAttempts >= Self.maximumAttempts {
                if changedAnchor {
                    entries.jobs[index] = PendingMediaJob(
                        id: current.id, captureID: current.captureID, storePath: current.storePath,
                        reactionIdentifier: current.reactionIdentifier,
                        placeholderItemIdentifier: updatedAnchorID,
                        placeholderFingerprint: updatedAnchorFingerprint,
                        captureDateMilliseconds: current.captureDateMilliseconds, method: current.method,
                        externalReactionRawValue: current.externalReactionRawValue, subjectURL: current.subjectURL,
                        title: current.title, pageURL: current.pageURL, pageTitle: current.pageTitle,
                        application: current.application, product: current.product,
                        downloads: downloads.isEmpty ? expected.downloads : downloads,
                        replacesPlaceholder: replacesPlaceholder,
                        enqueuedAtMilliseconds: current.enqueuedAtMilliseconds,
                        attempts: nextAttempts, nextAttemptMilliseconds: current.nextAttemptMilliseconds
                    )
                }
                entries.giveUp(at: index)
                return .dropped
            }
            let delay = Self.retryDelays[min(nextAttempts - 1, Self.retryDelays.count - 1)]
            let nextAttemptMs = now.addingTimeInterval(delay).unixMilliseconds
            entries.jobs[index] = PendingMediaJob(
                id: current.id, captureID: current.captureID, storePath: current.storePath,
                reactionIdentifier: current.reactionIdentifier,
                placeholderItemIdentifier: updatedAnchorID,
                placeholderFingerprint: updatedAnchorFingerprint,
                captureDateMilliseconds: current.captureDateMilliseconds, method: current.method,
                externalReactionRawValue: current.externalReactionRawValue, subjectURL: current.subjectURL,
                title: current.title, pageURL: current.pageURL, pageTitle: current.pageTitle,
                application: current.application, product: current.product,
                downloads: downloads,
                replacesPlaceholder: replacesPlaceholder,
                enqueuedAtMilliseconds: current.enqueuedAtMilliseconds,
                attempts: nextAttempts, nextAttemptMilliseconds: nextAttemptMs
            )
            return .deferred
        }
    }

    private struct FileContents: Codable {
        var version: Int
        var jobs: [PendingMediaJob]
        /// Jobs given up on, kept until their placeholders say so. Absent from a file an
        /// earlier version wrote.
        var givenUp: [PendingMediaJob]

        init(version: Int, jobs: [PendingMediaJob], givenUp: [PendingMediaJob]) {
            self.version = version
            self.jobs = jobs
            self.givenUp = givenUp
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            jobs = try container.decode([PendingMediaJob].self, forKey: .jobs)
            givenUp = try container.decodeIfPresent([PendingMediaJob].self, forKey: .givenUp) ?? []
        }
    }

    /// The jobs and those given up on, as one change to the file sees and leaves them.
    private struct Entries {
        var jobs: [PendingMediaJob]
        var givenUp: [PendingMediaJob]

        /// Takes the job at `index` out of the queue as given up on: what it was to fetch could not be.
        mutating func giveUp(at index: Int) {
            givenUp.append(jobs.remove(at: index))
            if givenUp.count > PendingMediaQueue.maximumGivenUpCount {
                givenUp.removeFirst(givenUp.count - PendingMediaQueue.maximumGivenUpCount)
            }
        }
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
            return try read().jobs
        } catch {
            HostLog.error("Reading pending media queue failed: \(String(describing: error))")
            return []
        }
    }

    /// The jobs given up on whose placeholders do not say so yet, optionally of one store.
    package func givenUpJobs(storePath: String? = nil) -> [PendingMediaJob] {
        let normalizedStorePath = storePath.map {
            NativeMessagingHost.storePath(of: URL(fileURLWithPath: $0, isDirectory: true))
        }
        do {
            return try read().givenUp.filter { normalizedStorePath == nil || $0.storePath == normalizedStorePath }
        } catch {
            HostLog.error("Reading pending media queue failed: \(String(describing: error))")
            return []
        }
    }

    /// Forgets a job given up on, once its placeholder says so or cannot.
    package func forgetGivenUp(jobID: String, now: Date = Date()) throws {
        try mutate(now: now) { entries in
            entries.givenUp.removeAll { $0.id == jobID }
        }
    }

    /// Takes the job matching `jobID` out of the queue as given up on.
    package func giveUp(jobID: String, now: Date = Date()) throws {
        try mutate(now: now) { entries in
            if let index = entries.jobs.firstIndex(where: { $0.id == jobID }) { entries.giveUp(at: index) }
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
            if let claimExpires = job.claimExpiresAtMilliseconds, claimExpires > nowMilliseconds {
                return false
            }
            if let normalizedStorePath {
                return job.storePath == normalizedStorePath
            }
            return true
        }
    }

    /// Atomically claims `jobID` under the queue file lock with a bounded lease so two processes
    /// (e.g. macOS app + CLI `drain-media`) never concurrently process or double-append the same job.
    package func claimDueJob(
        jobID: String,
        leaseDuration: TimeInterval = 180,
        now: Date = Date()
    ) throws -> PendingMediaJob? {
        let nowMilliseconds = now.unixMilliseconds
        let leaseExpires = now.addingTimeInterval(max(10, leaseDuration)).unixMilliseconds
        return try mutate(now: now) { entries in
            guard let index = entries.jobs.firstIndex(where: { $0.id == jobID }) else { return nil }
            let job = entries.jobs[index]
            guard !Self.isExpired(job, nowMilliseconds: nowMilliseconds),
                  job.attempts < Self.maximumAttempts,
                  job.nextAttemptMilliseconds <= nowMilliseconds
            else { return nil }
            if let existingExpires = job.claimExpiresAtMilliseconds, existingExpires > nowMilliseconds {
                return nil
            }
            let token = UUID()
            entries.jobs[index].claimToken = token
            entries.jobs[index].claimExpiresAtMilliseconds = leaseExpires
            return entries.jobs[index]
        }
    }

    /// Returns whether `jobID` is still present in the queue with the exact `claimToken` (not dismissed or stolen).
    package func hasValidClaim(jobID: String, claimToken: UUID) -> Bool {
        jobs().contains { $0.id == jobID && $0.claimToken == claimToken }
    }

    /// Releases an active claim on `jobID` (optionally setting a future retry delay) if `claimToken` matches.
    package func releaseClaim(
        jobID: String,
        claimToken: UUID,
        deferBy: TimeInterval? = nil,
        now: Date = Date()
    ) throws {
        try mutate(now: now) { entries in
            guard let index = entries.jobs.firstIndex(where: { $0.id == jobID }),
                  entries.jobs[index].claimToken == claimToken
            else { return }
            entries.jobs[index].claimToken = nil
            entries.jobs[index].claimExpiresAtMilliseconds = nil
            if let deferBy, deferBy > 0 {
                let target = now.addingTimeInterval(deferBy).unixMilliseconds
                if target > entries.jobs[index].nextAttemptMilliseconds {
                    entries.jobs[index].nextAttemptMilliseconds = target
                }
            }
        }
    }

    /// Enqueues `job`, pruning expired entries, deduplicating by `(storePath, placeholderItemIdentifier)`,
    /// and enforcing `maximumJobCount`. Refuses to serialize signed Discord attachment URLs to disk.
    package func enqueue(_ job: PendingMediaJob, now: Date = Date()) throws {
        guard !job.downloads.isEmpty,
              !job.downloads.contains(where: { DiscordAddress.containsSignedAttachmentToken($0.url) })
        else { return }
        try mutate(now: now) { entries in
            if let existingIndex = entries.jobs.firstIndex(where: {
                $0.storePath == job.storePath && $0.placeholderItemIdentifier == job.placeholderItemIdentifier
            }) {
                entries.jobs[existingIndex] = job
            } else {
                entries.jobs.append(job)
            }
            while entries.jobs.count > Self.maximumJobCount {
                entries.giveUp(at: 0)
            }
        }
    }

    /// Removes the job matching `jobID` if present.
    package func remove(jobID: String, now: Date = Date()) throws {
        try mutate(now: now) { entries in
            entries.jobs.removeAll { $0.id == jobID }
        }
    }

    /// Resets `nextAttemptMilliseconds` to `now` for a specific job (or all backed-off jobs of
    /// `storePath`) so user-initiated Retry bypasses exponential backoff immediately without
    /// stealing an unexpired in-flight claim lease.
    @discardableResult
    package func markDueNow(
        jobID: String? = nil,
        storePath: String? = nil,
        now: Date = Date()
    ) throws -> Int {
        let nowMilliseconds = now.unixMilliseconds
        let normalizedStorePath = storePath.map {
            NativeMessagingHost.storePath(of: URL(fileURLWithPath: $0, isDirectory: true))
        }
        return try mutate(now: now) { entries in
            var updated = 0
            for index in entries.jobs.indices {
                let job = entries.jobs[index]
                if let jobID, job.id != jobID { continue }
                if let normalizedStorePath, job.storePath != normalizedStorePath { continue }
                guard !Self.isExpired(job, nowMilliseconds: nowMilliseconds),
                      job.attempts < Self.maximumAttempts
                else { continue }
                if let claimExpires = job.claimExpiresAtMilliseconds, claimExpires > nowMilliseconds {
                    continue
                }
                if job.nextAttemptMilliseconds > nowMilliseconds {
                    entries.jobs[index].nextAttemptMilliseconds = nowMilliseconds
                    updated += 1
                }
            }
            return updated
        }
    }

    /// Records a failed background attempt for `jobID`. Returns `true` if the job remains queued
    /// for a later retry, or `false` if it exceeded `maximumAttempts` and was given up on.
    @discardableResult
    package func recordFailure(jobID: String, now: Date = Date()) throws -> Bool {
        let nowMilliseconds = now.unixMilliseconds
        return try mutate(now: now) { entries in
            guard let index = entries.jobs.firstIndex(where: { $0.id == jobID }) else { return false }
            let nextAttemptCount = entries.jobs[index].attempts + 1
            if nextAttemptCount >= Self.maximumAttempts {
                entries.giveUp(at: index)
                return false
            }
            let delayIndex = min(nextAttemptCount - 1, Self.retryDelays.count - 1)
            let delayMilliseconds = Int64((Self.retryDelays[delayIndex] * 1000).rounded())
            entries.jobs[index].attempts = nextAttemptCount
            entries.jobs[index].nextAttemptMilliseconds = nowMilliseconds + delayMilliseconds
            entries.jobs[index].claimToken = nil
            entries.jobs[index].claimExpiresAtMilliseconds = nil
            return true
        }
    }

    /// Gives up on expired or exhausted jobs and returns the number given up on.
    @discardableResult
    package func pruneExpired(now: Date = Date()) throws -> Int {
        try mutate(now: now, prune: false) { entries in
            let before = entries.jobs.count
            Self.removeExpired(from: &entries, nowMilliseconds: now.unixMilliseconds)
            return before - entries.jobs.count
        }
    }

    private static func isExpired(_ job: PendingMediaJob, nowMilliseconds: Int64) -> Bool {
        let lifetimeMilliseconds = Int64((expirationInterval * 1000).rounded())
        let (elapsed, overflow) = nowMilliseconds.subtractingReportingOverflow(job.enqueuedAtMilliseconds)
        return overflow ? job.enqueuedAtMilliseconds < nowMilliseconds : elapsed > lifetimeMilliseconds
    }

    // Whichever process changes the file first gives up on a job past its time, and the
    // job is kept as given up on, so its placeholder comes to say so all the same.
    private static func removeExpired(from entries: inout Entries, nowMilliseconds: Int64) {
        for index in entries.jobs.indices.reversed()
        where isExpired(entries.jobs[index], nowMilliseconds: nowMilliseconds) || entries.jobs[index].attempts >= maximumAttempts {
            entries.giveUp(at: index)
        }
    }

    @discardableResult
    private func mutate<Result>(
        now: Date, prune: Bool = true, _ body: (inout Entries) -> Result
    ) throws -> Result {
        try VerifiedPath.ensureDirectory(file.deletingLastPathComponent(), create: true)
        return try FileLock.withLock(at: lockURL) {
            var entries = try read()
            if prune { Self.removeExpired(from: &entries, nowMilliseconds: now.unixMilliseconds) }
            let result = body(&entries)
            let encoded = try Self.makeEncoder().encode(
                FileContents(version: Self.currentVersion, jobs: entries.jobs, givenUp: entries.givenUp)
            )
            guard encoded.count <= Self.maximumFileBytes else { throw QueueError.byteBudgetExceeded }
            try VerifiedPath.write(encoded, to: file)
            return result
        }
    }

    private func read() throws -> Entries {
        do {
            let data = try VerifiedPath.localData(file, limit: Self.maximumFileBytes)
            let decoded = try StoreCodec.decoder.decode(FileContents.self, from: data)
            guard decoded.version == Self.currentVersion else { throw QueueError.unsupportedVersion(decoded.version) }
            return Entries(jobs: decoded.jobs, givenUp: decoded.givenUp)
        } catch where VerifiedPath.isMissingFileError(error) && !FileAvailability.hasCloudPlaceholder(for: file) {
            if let defaultLocation = Self.defaultFile(),
               StoreLocation.comparablePath(of: file) == StoreLocation.comparablePath(of: defaultLocation)
            {
                let legacy = Self.legacyCacheFile()
                if let legacyData = try? VerifiedPath.localData(legacy, limit: Self.maximumFileBytes),
                   let decoded = try? StoreCodec.decoder.decode(FileContents.self, from: legacyData),
                   decoded.version == Self.currentVersion
                {
                    return Entries(jobs: decoded.jobs, givenUp: decoded.givenUp)
                }
            }
            return Entries(jobs: [], givenUp: [])
        }
    }
}
