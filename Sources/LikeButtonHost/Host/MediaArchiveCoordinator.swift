// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
import SafeFetch

/// Drains `PendingMediaQueue` outside the browser extension's native-messaging lifecycle,
/// upgrading link or text fallback placeholders to full downloaded media files with an extended
/// timeout while preserving original capture dates, provenance, and SSRF/CDN invariants.
package actor MediaArchiveCoordinator {
    package struct DrainReport: Sendable, Equatable {
        package var upgradedCount: Int = 0
        package var droppedCount: Int = 0
        package var deferredCount: Int = 0
        package var remainingCount: Int = 0
        /// Placeholders that now say their media could not be fetched.
        package var givenUpCount: Int = 0

        package init(
            upgradedCount: Int = 0,
            droppedCount: Int = 0,
            deferredCount: Int = 0,
            remainingCount: Int = 0,
            givenUpCount: Int = 0
        ) {
            self.upgradedCount = upgradedCount
            self.droppedCount = droppedCount
            self.deferredCount = deferredCount
            self.remainingCount = remainingCount
            self.givenUpCount = givenUpCount
        }
    }

    /// Minimum backoff delay before re-checking when a drain deferred due to an offline or moving store.
    package static let unavailableStoreRetryDelay: TimeInterval = 15

    private let queue: PendingMediaQueue
    private let downloader: MediaDownloader
    private let allowLoopback: Bool
    private let resolveStore: @Sendable (URL) -> ItemStore
    private let onItemsDidChange: @Sendable (URL, Reaction) -> Void
    private let receiptLog: CaptureReceiptLog?
    private let clock: @Sendable () -> Date
    private let wait: @Sendable (TimeInterval) async throws -> Void

    private var isDraining = false
    private var drainRequestedAgain = false
    private var lastDrainHadUnavailableDeferral = false
    /// The drain that runs when the next retry is due, if one is waiting.
    private var wake: Task<Void, Never>?

    package init(
        queue: PendingMediaQueue,
        downloader: MediaDownloader = .background,
        allowLoopback: Bool = ProcessInfo.processInfo.environment[MediaDownloader.allowLoopbackEnvironmentKey] == "1",
        resolveStore: @escaping @Sendable (URL) -> ItemStore = { directory in
            ItemStore(
                rootDirectory: directory
            )
        },
        onItemsDidChange: @escaping @Sendable (URL, Reaction) -> Void = { _, _ in },
        receiptLog: CaptureReceiptLog? = nil,
        clock: @escaping @Sendable () -> Date = { Date() },
        wait: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.queue = queue
        self.downloader = downloader
        self.allowLoopback = allowLoopback
        self.resolveStore = resolveStore
        self.onItemsDidChange = onItemsDidChange
        self.receiptLog = receiptLog
        self.clock = clock
        self.wait = wait
    }

    deinit {
        wake?.cancel()
    }

    /// Triggers an asynchronous drain if one is not already running; coalesces overlapping triggers.
    /// A job still waiting afterwards is drained again when its retry is due, so a download that
    /// failed is tried again on time rather than at the next save or launch.
    package func requestDrain(storePath: String? = nil) {
        if isDraining {
            drainRequestedAgain = true
            return
        }
        Task {
            _ = await self.drain(storePath: storePath, now: self.clock())
            self.wakeWhenDue(storePath: storePath)
        }
    }

    /// Forces a specific job (or every backed-off job of `storePath`) immediately due, bypassing
    /// exponential backoff, and starts draining right away.
    package func retryNow(jobID: String? = nil, storePath: String? = nil) {
        _ = try? queue.markDueNow(jobID: jobID, storePath: storePath, now: clock())
        requestDrain(storePath: storePath)
    }

    /// Stops waiting for the next retry; a later `requestDrain` waits again.
    package func stop() {
        wake?.cancel()
        wake = nil
    }

    /// When the earliest job of `storePath` still to be tried is next due, if any is.
    package func nextRetryDate(storePath: String? = nil) -> Date? {
        let normalizedStorePath = storePath.map {
            NativeMessagingHost.storePath(of: URL(fileURLWithPath: $0, isDirectory: true))
        }
        let lifetime = Int64((PendingMediaQueue.expirationInterval * 1000).rounded())
        return queue.jobs()
            .filter { job in
                job.attempts < PendingMediaQueue.maximumAttempts
                    && (normalizedStorePath == nil || job.storePath == normalizedStorePath)
                    && job.nextAttemptMilliseconds <= job.enqueuedAtMilliseconds.addingReportingOverflow(lifetime).partialValue
            }
            .map(\.nextAttemptMilliseconds)
            .min()
            .map(Date.fromUnixMilliseconds)
    }

    private func wakeWhenDue(storePath: String?) {
        wake?.cancel()
        wake = nil
        guard let due = nextRetryDate(storePath: storePath) else { return }
        let rawDelay = max(0, due.timeIntervalSince(clock()))
        let delay = lastDrainHadUnavailableDeferral ? max(Self.unavailableStoreRetryDelay, rawDelay) : rawDelay
        let wait = self.wait
        wake = Task { [weak self] in
            do { try await wait(delay) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.requestDrain(storePath: storePath)
        }
    }

    /// Processes all due jobs once, optionally scoped to a single `storePath`.
    package func drain(storePath: String? = nil, now: Date = Date()) async -> DrainReport {
        if isDraining {
            drainRequestedAgain = true
            return DrainReport(remainingCount: queue.jobs().count)
        }
        isDraining = true
        lastDrainHadUnavailableDeferral = false
        defer { isDraining = false }

        var report = DrainReport()
        repeat {
            drainRequestedAgain = false
            _ = try? queue.pruneExpired(now: now)
            let due = queue.dueJobs(storePath: storePath, now: now)
            for candidate in due {
                // Atomically claim the job under the queue file lock before downloading so two
                // overlapping coordinators (e.g. macOS app + CLI `drain-media`) never concurrently
                // process or double-append supplementary media.
                let claimed: PendingMediaJob
                do {
                    guard let leased = try queue.claimDueJob(jobID: candidate.id, now: now) else { continue }
                    claimed = leased
                } catch {
                    HostLog.error("Claiming pending media job failed: \(String(describing: error))")
                    continue
                }
                let outcome = await process(claimed, now: now)
                switch outcome {
                case .upgraded:
                    report.upgradedCount += 1
                case .dropped:
                    report.droppedCount += 1
                case .deferred:
                    report.deferredCount += 1
                case .deferredUnavailable:
                    lastDrainHadUnavailableDeferral = true
                    report.deferredCount += 1
                }
            }
            for job in queue.givenUpJobs(storePath: storePath) {
                if markGivenUp(job, now: now) { report.givenUpCount += 1 }
            }
        } while drainRequestedAgain

        report.remainingCount = queue.jobs().count
        return report
    }

    private enum JobOutcome {
        case upgraded
        case dropped
        case deferred
        case deferredUnavailable
    }

    /// The addresses (and their media kinds) of `job` that pass the checks a download is given,
    /// as the person may be shown them; none of a job whose entries were changed on disk.
    private func fetchableMissingMedia(of job: PendingMediaJob) -> (addresses: [URL], kinds: [String: String]) {
        let externalReaction = job.externalReactionRawValue.flatMap(ExternalReaction.init(rawValue:))
        guard job.externalReactionRawValue == nil || externalReaction != nil else { return ([], [:]) }
        var addresses: [URL] = []
        var kinds: [String: String] = [:]
        for entry in job.downloads {
            guard let download = entry.validatedDownload(expectedExternalReaction: externalReaction),
                  SafeAddressValidator.isAllowedAddress(
                      download.url, externalReaction: download.externalReaction, media: download.media,
                      allowLoopback: allowLoopback
                  )
            else { continue }
            let sanitized = DiscordAddress.sanitizingProvenanceURL(download.url)
            addresses.append(sanitized)
            kinds[sanitized.absoluteString] = download.media.rawValue
        }
        return (addresses, kinds)
    }

    /// Writes on the placeholder of a job given up on that its media could not be fetched,
    /// and forgets the job once that is done or cannot be: the placeholder is gone, or was
    /// changed since. A store not there for now, or being moved, is tried at a later drain.
    /// Returns whether the placeholder now says so.
    private func markGivenUp(_ job: PendingMediaJob, now: Date) -> Bool {
        let storeDirectory = URL(fileURLWithPath: job.storePath, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard !job.storePath.isEmpty,
              FileManager.default.fileExists(atPath: storeDirectory.path(percentEncoded: false), isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            if job.storePath.isEmpty { try? queue.forgetGivenUp(jobID: job.id, now: now) }
            return false
        }
        let store = resolveStore(storeDirectory)
        guard !store.isBeingMoved() else { return false }
        var reaction: Reaction?
        if let fingerprint = job.placeholderFingerprint {
            let missing = fetchableMissingMedia(of: job)
            do {
                reaction = try store.markMediaNotFetched(
                    job.placeholderItemIdentifier, reaction: job.reactionIdentifier, fingerprint: fingerprint,
                    addresses: missing.addresses, kinds: missing.kinds
                )
            } catch StoreError.beingMoved {
                return false
            } catch LocalFileReadError.datalessCloudFile {
                return false
            } catch {
                // Keep the terminal given-up entry queued so transient metadata write failures
                // never erase incomplete-save disclosure silently.
                HostLog.error("Marking media that could not be fetched failed: \(String(describing: error))")
                return false
            }
        }
        try? queue.forgetGivenUp(jobID: job.id, now: now)
        // Clear pending-media lifecycle disposition once terminal disclosure is settled.
        let lifecycle = CaptureLifecycleStore(storeRootDirectory: storeDirectory)
        if var existing = lifecycle.latestRecord(forItemUUID: nil, primaryItemID: job.placeholderItemIdentifier),
           existing.disposition == .pendingMedia
        {
            existing.disposition = .activePrimary
            existing.pendingMediaJobID = nil
            existing.updatedAt = now
            try? lifecycle.write(existing)
        }
        guard let reaction else { return false }
        onItemsDidChange(storeDirectory, reaction)
        return true
    }

    private func process(_ job: PendingMediaJob, now: Date) async -> JobOutcome {
        let claimToken = job.claimToken
        func releaseClaim(deferBy: TimeInterval? = nil) {
            if let claimToken {
                try? queue.releaseClaim(jobID: job.id, claimToken: claimToken, deferBy: deferBy, now: now)
            }
        }

        guard !job.storePath.isEmpty else {
            try? queue.remove(jobID: job.id, now: now)
            return .dropped
        }

        let storeDirectory = URL(fileURLWithPath: job.storePath, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: storeDirectory.path(percentEncoded: false), isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            // An unmounted external volume may return later; release claim with bounded backoff.
            releaseClaim(deferBy: Self.unavailableStoreRetryDelay)
            return .deferredUnavailable
        }

        let store = resolveStore(storeDirectory)
        if store.isBeingMoved() {
            releaseClaim(deferBy: Self.unavailableStoreRetryDelay)
            return .deferredUnavailable
        }

        guard let fingerprint = job.placeholderFingerprint,
              let placeholder = store.item(id: job.placeholderItemIdentifier),
              placeholder.reaction.id == job.reactionIdentifier
        else {
            try? queue.remove(jobID: job.id, now: now)
            return .dropped
        }
        do {
            let currentFingerprint = try store.placeholderFingerprint(of: placeholder.item)
            guard currentFingerprint == fingerprint else {
                try? queue.remove(jobID: job.id, now: now)
                return .dropped
            }
        } catch LocalFileReadError.datalessCloudFile, LocalFileReadError.timedOut {
            // Cloud-evicted or transiently unreadable placeholder is NOT gone; defer with backoff!
            releaseClaim(deferBy: Self.unavailableStoreRetryDelay)
            return .deferredUnavailable
        } catch where VerifiedPath.isMissingFileError(error) {
            try? queue.remove(jobID: job.id, now: now)
            return .dropped
        } catch {
            releaseClaim(deferBy: Self.unavailableStoreRetryDelay)
            return .deferredUnavailable
        }

        let externalReaction: ExternalReaction?
        let externalSubject: ExternalReaction.Subject?
        if let rawExternal = job.externalReactionRawValue {
            guard let parsedExternal = ExternalReaction(rawValue: rawExternal),
                  let subjectURL = job.subjectURL,
                  let validatedSubjectURL = BrowserCapturePlanner.webAddress(subjectURL.absoluteString),
                  let subject = parsedExternal.subject(at: validatedSubjectURL)
            else {
                try? queue.remove(jobID: job.id, now: now)
                return .dropped
            }
            externalReaction = parsedExternal
            externalSubject = subject
        } else {
            externalReaction = nil
            externalSubject = nil
        }

        var validatedDownloads: [BrowserMediaDownload] = []
        for entry in job.downloads where validatedDownloads.count < ExternalReaction.maximumCopyCount {
            guard let download = entry.validatedDownload(expectedExternalReaction: externalReaction),
                  SafeAddressValidator.isAllowedAddress(
                      download.url,
                      externalReaction: download.externalReaction,
                      media: download.media,
                      allowLoopback: allowLoopback
                  ),
                  !validatedDownloads.contains(where: { $0.url == download.url })
            else { continue }
            validatedDownloads.append(download)
        }

        guard !validatedDownloads.isEmpty else {
            try? queue.remove(jobID: job.id, now: now)
            return .dropped
        }

        let batch = await downloader.attachments(validatedDownloads)
        var downloadDirectories: [URL] = []
        defer {
            for directory in downloadDirectories {
                try? FileManager.default.removeItem(at: directory)
            }
            withExtendedLifetime(batch) {}
        }

        var captures: [Capture] = []
        var retryable: [PendingMediaJob.Download] = []
        var permanentlyRejected: [BrowserMediaDownload] = []
        var retryablePending: [PendingMediaJob.Download] = []
        let validatedTitle = job.title.flatMap(BrowserCapturePlanner.title)
        for (download, result) in zip(validatedDownloads, batch.outcomes) {
            switch result {
            case .succeeded(.image(let data, let typeIdentifier)):
                retryable.append(.init(download))
                if let externalSubject {
                    captures.append(
                        ExternalReaction.Copy.image(data, typeIdentifier: typeIdentifier, address: download.url)
                            .capture(of: externalSubject, titled: validatedTitle)
                    )
                } else {
                    captures.append(download.capture(data: data, typeIdentifier: typeIdentifier))
                }
            case .succeeded(.video(let file)):
                retryable.append(.init(download))
                downloadDirectories.append(file.deletingLastPathComponent())
                if let externalSubject {
                    captures.append(
                        ExternalReaction.Copy.video(file: file, address: download.url)
                            .capture(of: externalSubject, titled: validatedTitle)
                    )
                } else {
                    captures.append(download.capture(file: file))
                }
            case .retryableFailure:
                retryable.append(.init(download))
                retryablePending.append(.init(download))
            case .permanentRejection:
                permanentlyRejected.append(download)
            case .cancelled:
                break
            }
        }

        if Task.isCancelled || batch.outcomes.contains(where: \.isCancelled) {
            releaseClaim()
            return .deferred
        }
        guard !captures.isEmpty else {
            // Commit any newly permanent rejections before retaining only retryable downloads,
            // so mixed all-failed retry batches never drop permanent failures silently.
            if !permanentlyRejected.isEmpty && !retryablePending.isEmpty {
                let addresses = permanentlyRejected.map { DiscordAddress.sanitizingProvenanceURL($0.url) }
                let kinds = Dictionary(
                    permanentlyRejected.map { (DiscordAddress.sanitizingProvenanceURL($0.url).absoluteString, $0.media.rawValue) },
                    uniquingKeysWith: { first, _ in first }
                )
                _ = try? store.markMediaNotFetched(
                    job.placeholderItemIdentifier, reaction: job.reactionIdentifier, fingerprint: fingerprint,
                    addresses: addresses, kinds: kinds
                )
            }
            return reschedule(job, retaining: retryablePending, now: now)
        }

        if store.isBeingMoved() {
            releaseClaim(deferBy: Self.unavailableStoreRetryDelay)
            return .deferredUnavailable
        }

        // Fence publication against user dismissal or stolen lease while downloads were in flight.
        if let claimToken, !queue.hasValidClaim(jobID: job.id, claimToken: claimToken) {
            return .dropped
        }

        do {
            guard let upgraded = try store.upgradePlaceholderDetailed(
                job.placeholderItemIdentifier, reaction: job.reactionIdentifier, fingerprint: fingerprint,
                with: captures, method: job.method, externalReaction: externalReaction, application: job.application,
                date: Date.fromUnixMilliseconds(job.captureDateMilliseconds),
                replacesPlaceholder: job.replacesPlaceholder
            ) else {
                try? queue.remove(jobID: job.id, now: now)
                return .dropped
            }
            let anchorID = upgraded.anchorItem?.id ?? job.placeholderItemIdentifier
            let anchorFingerprint = upgraded.anchorFingerprint ?? fingerprint
            let combinedMissingAddresses = (upgraded.carriedMediaNotFetched ?? [])
                + permanentlyRejected.map { DiscordAddress.sanitizingProvenanceURL($0.url) }
            if !combinedMissingAddresses.isEmpty {
                var combinedKinds = upgraded.carriedMediaNotFetchedKinds ?? [:]
                for rejected in permanentlyRejected {
                    let sanitized = DiscordAddress.sanitizingProvenanceURL(rejected.url).absoluteString
                    combinedKinds[sanitized] = rejected.media.rawValue
                }
                _ = try? store.markMediaNotFetched(
                    anchorID, reaction: job.reactionIdentifier, fingerprint: anchorFingerprint,
                    addresses: combinedMissingAddresses, kinds: combinedKinds
                )
            }
            if !retryablePending.isEmpty {
                let continuation = PendingMediaJob(
                    id: job.id, captureID: job.captureID, storePath: job.storePath,
                    reactionIdentifier: job.reactionIdentifier,
                    placeholderItemIdentifier: anchorID, placeholderFingerprint: anchorFingerprint,
                    captureDateMilliseconds: job.captureDateMilliseconds, method: job.method,
                    externalReactionRawValue: job.externalReactionRawValue, subjectURL: job.subjectURL,
                    title: job.title, pageURL: job.pageURL, pageTitle: job.pageTitle, application: job.application,
                    product: job.product, downloads: job.downloads, replacesPlaceholder: false,
                    enqueuedAtMilliseconds: job.enqueuedAtMilliseconds,
                    attempts: job.attempts, nextAttemptMilliseconds: job.nextAttemptMilliseconds
                )
                _ = reschedule(continuation, retaining: retryablePending, replacingJobID: job.id, expectedOnDisk: job, now: now)
                if let anchor = upgraded.anchorItem {
                    try? CaptureLifecycleStore(storeRootDirectory: storeDirectory).markPendingMedia(
                        itemUUID: store.itemUUID(of: anchor),
                        primaryItemID: anchor.id,
                        reactionID: upgraded.reaction.id,
                        captureID: job.captureID ?? UUID(),
                        jobID: job.id,
                        externalReaction: job.externalReactionRawValue,
                        now: now
                    )
                }
            } else {
                do {
                    try queue.remove(jobID: job.id, now: now)
                } catch {
                    HostLog.error("Acknowledging background media upgrade failed: \(String(describing: error))")
                }
            }
            if let receiptLog {
                let uuids = upgraded.savedItems.compactMap { store.itemUUID(of: $0) }
                let bytes = upgraded.savedItems.reduce(Int64(0)) { sum, item in
                    let size = (try? FileManager.default.attributesOfItem(atPath: store.fileURL(of: item).nativePath)[.size] as? NSNumber)?.int64Value ?? 0
                    return sum + size
                }
                let kind: String = switch upgraded.savedItems.first?.payload {
                case .image: "image"
                case .file: "file"
                case .link: "link"
                case .text: "text"
                case nil: "item"
                }
                receiptLog.append(
                    CaptureReceipt(
                        captureID: job.captureID ?? UUID(),
                        timestamp: now,
                        method: job.method,
                        externalReaction: job.externalReactionRawValue,
                        reactionID: upgraded.reaction.id,
                        itemUUIDs: uuids,
                        itemKind: kind,
                        itemCount: upgraded.savedItems.count,
                        byteCount: bytes,
                        outcome: (combinedMissingAddresses.isEmpty && retryablePending.isEmpty) ? .upgradedFromQueue : .partialFailure,
                        omittedMediaCount: combinedMissingAddresses.count
                    ),
                    storeID: store.identity,
                    sessionKey: NativeMessagingHost.storePath(of: storeDirectory)
                )
            }
            onItemsDidChange(storeDirectory, upgraded.reaction)
            return .upgraded
        } catch StoreError.beingMoved {
            releaseClaim(deferBy: Self.unavailableStoreRetryDelay)
            return .deferredUnavailable
        } catch {
            HostLog.error("Saving background media upgrade failed: \(String(describing: error))")
            return reschedule(job, retaining: retryable, now: now)
        }
    }

    /// Keeps only viable attachments in a retry. The queue lock covers the read and
    /// replacement so a second coordinator cannot revive a completed or superseded job.
    private func reschedule(
        _ job: PendingMediaJob,
        retaining downloads: [PendingMediaJob.Download],
        replacingJobID: String? = nil,
        expectedOnDisk: PendingMediaJob? = nil,
        now: Date
    ) -> JobOutcome {
        let lookupID = replacingJobID ?? job.id
        let expected = expectedOnDisk ?? job
        do {
            return try FileLock.withLock(at: queue.lockURL) {
                guard let current = queue.jobs().first(where: { $0.id == lookupID }) else { return .dropped }
                guard current == expected else { return .deferred }
                if downloads == expected.downloads && job.placeholderItemIdentifier == expected.placeholderItemIdentifier
                    && job.replacesPlaceholder == expected.replacesPlaceholder
                {
                    return try queue.recordFailure(jobID: lookupID, now: now) ? .deferred : .dropped
                }
                let attempts = job.attempts + 1
                guard !downloads.isEmpty, attempts < PendingMediaQueue.maximumAttempts else {
                    if job.placeholderItemIdentifier != expected.placeholderItemIdentifier {
                        try queue.remove(jobID: lookupID, now: now)
                        try queue.enqueue(PendingMediaJob(
                            id: job.id, captureID: job.captureID, storePath: job.storePath,
                            reactionIdentifier: job.reactionIdentifier,
                            placeholderItemIdentifier: job.placeholderItemIdentifier,
                            placeholderFingerprint: job.placeholderFingerprint,
                            captureDateMilliseconds: job.captureDateMilliseconds, method: job.method,
                            externalReactionRawValue: job.externalReactionRawValue, subjectURL: job.subjectURL,
                            title: job.title, pageURL: job.pageURL, pageTitle: job.pageTitle, application: job.application,
                            product: job.product, downloads: downloads.isEmpty ? expected.downloads : downloads,
                            replacesPlaceholder: job.replacesPlaceholder,
                            enqueuedAtMilliseconds: job.enqueuedAtMilliseconds,
                            attempts: attempts, nextAttemptMilliseconds: job.nextAttemptMilliseconds
                        ), now: now)
                    }
                    try queue.giveUp(jobID: lookupID, now: now)
                    return .dropped
                }
                let delays = PendingMediaQueue.retryDelays
                let delay = delays[min(attempts - 1, delays.count - 1)]
                let nextAttempt = now.addingTimeInterval(delay).unixMilliseconds
                if job.placeholderItemIdentifier != expected.placeholderItemIdentifier {
                    try queue.remove(jobID: lookupID, now: now)
                }
                try queue.enqueue(PendingMediaJob(
                    id: job.id, captureID: job.captureID, storePath: job.storePath,
                    reactionIdentifier: job.reactionIdentifier,
                    placeholderItemIdentifier: job.placeholderItemIdentifier, placeholderFingerprint: job.placeholderFingerprint,
                    captureDateMilliseconds: job.captureDateMilliseconds, method: job.method,
                    externalReactionRawValue: job.externalReactionRawValue, subjectURL: job.subjectURL,
                    title: job.title, pageURL: job.pageURL, pageTitle: job.pageTitle, application: job.application,
                    product: job.product, downloads: downloads, replacesPlaceholder: job.replacesPlaceholder,
                    enqueuedAtMilliseconds: job.enqueuedAtMilliseconds,
                    attempts: attempts, nextAttemptMilliseconds: nextAttempt
                ), now: now)
                return .deferred
            }
        } catch {
            HostLog.error("Rescheduling pending media failed: \(String(describing: error))")
            return .deferred
        }
    }
}
