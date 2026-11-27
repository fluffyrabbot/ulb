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

        package init(
            upgradedCount: Int = 0,
            droppedCount: Int = 0,
            deferredCount: Int = 0,
            remainingCount: Int = 0
        ) {
            self.upgradedCount = upgradedCount
            self.droppedCount = droppedCount
            self.deferredCount = deferredCount
            self.remainingCount = remainingCount
        }
    }

    private let queue: PendingMediaQueue
    private let downloader: MediaDownloader
    private let allowLoopback: Bool
    private let resolveStore: @Sendable (URL) -> ItemStore
    private let onItemsDidChange: @Sendable (URL, Reaction) -> Void

    private var isDraining = false
    private var drainRequestedAgain = false

    package init(
        queue: PendingMediaQueue,
        downloader: MediaDownloader = .background,
        allowLoopback: Bool = ProcessInfo.processInfo.environment[MediaDownloader.allowLoopbackEnvironmentKey] == "1",
        resolveStore: @escaping @Sendable (URL) -> ItemStore = { directory in
            ItemStore(
                rootDirectory: directory,
                catalogCacheFile: StoreCatalogCache.defaultFile(for: directory)
            )
        },
        onItemsDidChange: @escaping @Sendable (URL, Reaction) -> Void = { _, _ in }
    ) {
        self.queue = queue
        self.downloader = downloader
        self.allowLoopback = allowLoopback
        self.resolveStore = resolveStore
        self.onItemsDidChange = onItemsDidChange
    }

    /// Triggers an asynchronous drain if one is not already running; coalesces overlapping triggers.
    package func requestDrain(storePath: String? = nil) {
        if isDraining {
            drainRequestedAgain = true
            return
        }
        Task {
            _ = await self.drain(storePath: storePath)
        }
    }

    /// Processes all due jobs once, optionally scoped to a single `storePath`.
    package func drain(storePath: String? = nil, now: Date = Date()) async -> DrainReport {
        if isDraining {
            drainRequestedAgain = true
            return DrainReport(remainingCount: queue.jobs().count)
        }
        isDraining = true
        defer { isDraining = false }

        var report = DrainReport()
        repeat {
            drainRequestedAgain = false
            _ = try? queue.pruneExpired(now: now)
            let due = queue.dueJobs(storePath: storePath, now: now)
            for job in due {
                let outcome = await process(job, now: now)
                switch outcome {
                case .upgraded:
                    report.upgradedCount += 1
                case .dropped:
                    report.droppedCount += 1
                case .deferred:
                    report.deferredCount += 1
                }
            }
        } while drainRequestedAgain

        report.remainingCount = queue.jobs().count
        return report
    }

    private enum JobOutcome {
        case upgraded
        case dropped
        case deferred
    }

    private func process(_ job: PendingMediaJob, now: Date) async -> JobOutcome {
        guard !job.storePath.isEmpty else {
            try? queue.remove(jobID: job.id, now: now)
            return .dropped
        }

        let storeDirectory = URL(fileURLWithPath: job.storePath, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: storeDirectory.path(percentEncoded: false), isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            // An unmounted external volume may return later; leave until expiration.
            return .deferred
        }

        let store = resolveStore(storeDirectory)
        if store.isBeingMoved() {
            return .deferred
        }

        guard let existingPlaceholder = verifiedPlaceholder(for: job, in: store) else {
            try? queue.remove(jobID: job.id, now: now)
            return .dropped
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

        let fetched = await fetchMedia(validatedDownloads)
        var downloadDirectories: [URL] = []
        defer {
            for directory in downloadDirectories {
                try? FileManager.default.removeItem(at: directory)
            }
        }

        var captures: [Capture] = []
        let validatedTitle = job.title.flatMap(BrowserCapturePlanner.title)
        for (download, result) in zip(validatedDownloads, fetched) {
            switch result {
            case .image(let data, let typeIdentifier):
                if let externalSubject {
                    captures.append(
                        ExternalReaction.Copy.image(data, typeIdentifier: typeIdentifier, address: download.url)
                            .capture(of: externalSubject, titled: validatedTitle)
                    )
                } else {
                    captures.append(download.capture(data: data, typeIdentifier: typeIdentifier))
                }
            case .video(let file):
                downloadDirectories.append(file.deletingLastPathComponent())
                if let externalSubject {
                    captures.append(
                        ExternalReaction.Copy.video(file: file, address: download.url)
                            .capture(of: externalSubject, titled: validatedTitle)
                    )
                } else {
                    captures.append(download.capture(file: file))
                }
            case nil:
                break
            }
        }

        guard !captures.isEmpty else {
            let retained = (try? queue.recordFailure(jobID: job.id, now: now)) ?? false
            return retained ? .deferred : .dropped
        }

        if store.isBeingMoved() {
            return .deferred
        }

        // Re-verify placeholder right before committing so an item deleted or moved while
        // downloading is never resurrected.
        guard let currentPlaceholder = verifiedPlaceholder(for: job, in: store) else {
            try? queue.remove(jobID: job.id, now: now)
            return .dropped
        }

        let originalDate = Date.fromUnixMilliseconds(job.captureDateMilliseconds)
        var savedItems: [Item] = []
        do {
            for capture in captures {
                let saved = try store.save(
                    capture,
                    reaction: currentPlaceholder.reaction,
                    method: job.method,
                    externalReaction: externalReaction,
                    application: job.application,
                    date: originalDate
                )
                savedItems.append(saved)
            }
        } catch {
            for partial in savedItems {
                try? FileManager.default.removeItem(at: store.fileURL(of: partial))
            }
            HostLog.error("Saving background media upgrade failed: \(String(describing: error))")
            let retained = (try? queue.recordFailure(jobID: job.id, now: now)) ?? false
            return retained ? .deferred : .dropped
        }

        _ = try? store.remove(currentPlaceholder.item)
        try? queue.remove(jobID: job.id, now: now)
        onItemsDidChange(storeDirectory, existingPlaceholder.reaction)
        return .upgraded
    }

    private func verifiedPlaceholder(
        for job: PendingMediaJob,
        in store: ItemStore
    ) -> (item: Item, reaction: Reaction, fileSize: Int?)? {
        guard let found = store.item(id: job.placeholderItemIdentifier),
              found.reaction.id == job.reactionIdentifier
        else { return nil }
        switch found.item.payload {
        case .link, .text:
            break
        case .image, .file:
            return nil
        }
        let delta = abs(found.item.captureDate.unixMilliseconds - job.captureDateMilliseconds)
        guard delta <= 1_000 else { return nil }
        return found
    }

    private func fetchMedia(_ downloads: [BrowserMediaDownload]) async -> [DownloadedMedia?] {
        let downloader = downloader
        return await withTaskGroup(of: (Int, DownloadedMedia?).self) { group in
            for (index, download) in downloads.enumerated() {
                group.addTask { (index, await downloader.fetch(download)) }
            }
            var results = [DownloadedMedia?](repeating: nil, count: downloads.count)
            for await (index, result) in group {
                results[index] = result
            }
            return results
        }
    }
}
