// SPDX-License-Identifier: MIT

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

extension ItemRepository {
    @discardableResult
    func save(
        _ capture: Capture,
        reaction: Reaction,
        verifiedReaction: Reaction? = nil,
        method: Provenance.Method?,
        externalReaction: ExternalReaction? = nil,
        application: SourceApplication? = nil,
        date: Date = Date()
    ) throws -> Item {
        try lock.ensureNotBeingMoved()
        return try lock.withStagingDirectory { staging in
            let staged = try stage(capture, method: method, externalReaction: externalReaction, application: application,
                                   date: date, in: staging)
            return try lock.withLock {
                let current: Reaction
                if let verifiedReaction,
                   reactions.reactionRecord(of: reactions.folder(of: verifiedReaction))?.id == reaction.id {
                    current = verifiedReaction
                } else {
                    current = try reactions.currentReaction(reaction.id, among: reactions.reactions())
                }
                return try item(at: place(staged, into: current), reaction: current)
            }
        }
    }

    @discardableResult
    func saveOfflineSnapshot(
        markdown: String,
        for item: Item,
        date: Date = Date()
    ) throws -> Item {
        guard case .link(let linkURL) = item.payload else {
            throw CocoaError(.fileWriteUnsupportedScheme)
        }
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedDescriptionKey: "No readable page text was available to save."
            ])
        }
        let payloadData = Data(markdown.utf8)
        guard payloadData.count <= StoreCodec.maximumTextSize else {
            throw CocoaError(.fileWriteOutOfSpace, userInfo: [
                NSLocalizedDescriptionKey: "Offline snapshot exceeds the maximum supported size."
            ])
        }
        try lock.ensureNotBeingMoved()
        let baseTitle = item.provenance.title
            ?? item.provenance.pageTitle
            ?? linkURL.host()
            ?? "Snapshot"
        let record = StoreCodec.Record(
            version: StoreCodec.recordVersion,
            captureDate: date.unixMilliseconds,
            provenance: Provenance(
                method: .offlineSnapshot,
                externalReaction: nil,
                application: item.provenance.application,
                sourceURL: linkURL,
                title: item.provenance.title ?? item.provenance.pageTitle,
                pageURL: item.provenance.pageURL,
                pageTitle: item.provenance.pageTitle,
                product: item.provenance.product
            ),
            linkURL: linkURL,
            itemUUID: UUID()
        )
        return try lock.withStagingDirectory { staging in
            let file = staging.appending(path: "snapshot.md")
            try VerifiedPath.write(payloadData, to: file)
            try StoreCodec.writeMetadata(record: record, on: file, allowLackOfRoom: true)
            let titleOnly = Self.fileNameSafe(baseTitle)
            let stem = "\(Self.datePrefix(of: date)) \(titleOnly)"
            let staged = StagedItem(
                file: file,
                fileExtension: "md",
                stem: stem,
                date: date,
                titleOnly: titleOnly,
                siteHost: Item.site(of: linkURL),
                subjectIdentifier: Self.subjectIdentifier(for: [linkURL]),
                originalFileStem: nil
            )
            return try lock.withLock {
                let current = try reactions.currentReaction(item.reactionIdentifier, among: reactions.reactions())
                return try self.item(at: place(staged, into: current), reaction: current)
            }
        }
    }

    @discardableResult
    func saveBoundedHTMLSnapshot(
        html: Data,
        sourceURL: URL,
        title: String? = nil,
        reaction: Reaction,
        method: Provenance.Method? = .browserExtension,
        application: SourceApplication? = nil,
        date: Date = Date()
    ) throws -> (item: Item, omittedResourceCount: Int) {
        let bounded = try InertWebArchiveExtractor.sanitizeBoundedHTML(
            html,
            sourceURL: sourceURL,
            title: title
        )
        try lock.ensureNotBeingMoved()
        let effectiveTitle = bounded.extracted.title
            ?? title
            ?? sourceURL.host()
            ?? "Page Snapshot"
        let record = StoreCodec.Record(
            version: StoreCodec.recordVersion,
            captureDate: date.unixMilliseconds,
            provenance: Provenance(
                method: method,
                externalReaction: nil,
                application: application,
                sourceURL: sourceURL,
                title: effectiveTitle,
                pageURL: sourceURL,
                pageTitle: effectiveTitle
            ),
            linkURL: sourceURL,
            itemUUID: UUID()
        )
        let saved: Item = try lock.withStagingDirectory { staging in
            let file = staging.appending(path: "snapshot.html")
            try VerifiedPath.write(bounded.sanitizedHTML, to: file)
            try StoreCodec.writeMetadata(record: record, on: file, allowLackOfRoom: true)
            let safeTitle = Self.fileNameSafe(effectiveTitle)
            let stem = "\(Self.datePrefix(of: date)) \(safeTitle)"
            let staged = StagedItem(
                file: file,
                fileExtension: "html",
                stem: stem,
                date: date,
                titleOnly: safeTitle,
                siteHost: Item.site(of: sourceURL),
                subjectIdentifier: Self.subjectIdentifier(for: [sourceURL]),
                originalFileStem: nil
            )
            return try lock.withLock {
                let current = try reactions.currentReaction(reaction.id, among: reactions.reactions())
                return try self.item(at: place(staged, into: current), reaction: current)
            }
        }
        return (saved, bounded.omittedResourceCount)
    }

    func existingOfflineSnapshot(for item: Item) -> Item? {
        guard case .link(let linkURL) = item.payload else { return nil }
        let targetCanonical = ImportDeduplicator.canonicalURLString(for: linkURL)
        return (try? lock.withLock {
            guard let reaction = reactions.reactions().first(where: { $0.id == item.reactionIdentifier }) else {
                return nil
            }
            let entries = readEntries(for: [reaction])
            return entries.first(where: { entry in
                entry.item.provenance.method == .offlineSnapshot
                    && (entry.item.provenance.sourceURL ?? entry.item.provenance.pageURL)
                        .map(ImportDeduplicator.canonicalURLString(for:)) == targetCanonical
            })?.item
        }) ?? nil
    }

    struct StagedItem {
        let file: URL
        let fileExtension: String
        let stem: String
        let date: Date
        let titleOnly: String
        let siteHost: String?
        let subjectIdentifier: String?
        let originalFileStem: String?
    }

    func stage(
        _ capture: Capture, method: Provenance.Method?, externalReaction: ExternalReaction?,
        application: SourceApplication?, date: Date, in staging: URL
    ) throws -> StagedItem {
        var record = StoreCodec.Record(
            version: StoreCodec.recordVersion,
            captureDate: date.unixMilliseconds,
            provenance: Provenance(
                method: method,
                externalReaction: externalReaction?.rawValue,
                application: application,
                sourceURL: capture.sourceURL,
                title: capture.title,
                pageURL: capture.pageURL,
                pageTitle: capture.pageTitle,
                product: capture.product?.sanitized()
            ),
            itemUUID: UUID()
        )
        let (file, fileExtension, stagedLinkURL) = try stage(capture.content, record: &record, in: staging)
        record.linkURL = stagedLinkURL
        try StoreCodec.writeMetadata(record: record, on: file, allowLackOfRoom: true)
        let titleOnly = Self.title(of: capture)
        let urls = [capture.pageURL, capture.sourceURL, stagedLinkURL].compactMap { $0 }
        let siteHost = urls.lazy.compactMap(Item.site(of:)).first
        let subjectID = Self.subjectIdentifier(for: urls)
        let originalStem: String?
        switch capture.content {
        case .file(let sourceFile):
            originalStem = sourceFile.deletingPathExtension().lastPathComponent
        case .image:
            originalStem = capture.sourceURL?.deletingPathExtension().lastPathComponent
        case .link, .text:
            originalStem = nil
        }
        return StagedItem(
            file: file,
            fileExtension: fileExtension,
            stem: "\(Self.datePrefix(of: date)) \(titleOnly)",
            date: date,
            titleOnly: titleOnly,
            siteHost: siteHost,
            subjectIdentifier: subjectID,
            originalFileStem: originalStem
        )
    }

    func place(_ staged: StagedItem, into reaction: Reaction) throws -> URL {
        let baseFolder = reactions.folder(of: reaction)
        let targetDirectory: URL
        switch reaction.writeLayout {
        case .flat:
            targetDirectory = baseFolder
        case .yearMonth:
            targetDirectory = baseFolder.appending(
                path: Self.yearMonthFolderName(of: staged.date),
                directoryHint: .isDirectory
            )
            try VerifiedPath.ensureDirectory(targetDirectory, create: true)
        case .bySite:
            targetDirectory = baseFolder.appending(
                path: Self.siteFolderName(for: staged.siteHost),
                directoryHint: .isDirectory
            )
            try VerifiedPath.ensureDirectory(targetDirectory, create: true)
        }

        let effectiveStem: String
        switch reaction.namingPreset {
        case .standard:
            effectiveStem = staged.stem
        case .dateAndSiteID:
            let datePart = Self.datePrefix(of: staged.date)
            if let siteHost = staged.siteHost, let subjectID = staged.subjectIdentifier {
                let safeSite = Self.fileNameSafe(WebURL.canonicalSiteHost(siteHost))
                let safeID = Self.fileNameSafe(subjectID)
                effectiveStem = "\(datePart) \(safeSite) \(safeID)"
            } else if let siteHost = staged.siteHost {
                let safeSite = Self.fileNameSafe(WebURL.canonicalSiteHost(siteHost))
                effectiveStem = "\(datePart) \(safeSite) \(staged.titleOnly)"
            } else {
                effectiveStem = staged.stem
            }
        case .preserveOriginalFileName:
            if let original = staged.originalFileStem.map(Self.fileNameSafe), !original.isEmpty {
                effectiveStem = original
            } else {
                effectiveStem = staged.stem
            }
        }

        return try UniqueNameAllocator.place(
            staged.file, in: targetDirectory, stem: effectiveStem, fileExtension: staged.fileExtension,
            coordinate: FileAvailability.isUbiquitous(rootDirectory)
        )
    }

    private static func yearMonthFolderName(of date: Date) -> String {
        let components = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        let year = padded(components.year ?? 0, width: 4)
        let month = padded(components.month ?? 0, width: 2)
        return "\(year)-\(month)"
    }

    private static func siteFolderName(for host: String?) -> String {
        guard let host, !host.isEmpty else { return "Local" }
        let canonical = WebURL.canonicalSiteHost(host)
        let safe = fileNameSafe(canonical)
        return safe.isEmpty ? "Local" : safe
    }

    private static func subjectIdentifier(for urls: [URL]) -> String? {
        for url in urls {
            if let matched = ExternalSiteDescriptor.subject(at: url, namingOnlyItsOwnPage: false) {
                return matched.subject.key.replacingOccurrences(of: "/", with: "-")
            }
        }
        return nil
    }

    func placeholderFingerprint(of item: Item) throws -> ItemStore.PlaceholderFingerprint {
        let file = try validatedFileURL(of: item)
        guard !isFileDataless(file) else { throw LocalFileReadError.datalessCloudFile }
        let before = try StoreCodec.fileFingerprint(at: file)
        let bytes = try VerifiedPath.localPrefix(file, count: StoreCodec.maximumTextSize)
        guard try StoreCodec.fileFingerprint(at: file).matchesContentIdentity(of: before) else {
            throw CocoaError(.fileReadUnknown)
        }
        // Content identity (device, inode, size, mtime) plus bounded content digest catches
        // replacements and content edits while tolerating metadata/Finder-tag writes that bump ctime.
        let digest = bytes.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01b3 }
        return ItemStore.PlaceholderFingerprint(file: before, contentDigest: digest)
    }

    func withStagedCaptures<Value>(
        _ captures: [Capture], method: Provenance.Method, externalReaction: ExternalReaction?,
        application: SourceApplication?, date: Date, _ body: ([StagedItem]) throws -> Value
    ) throws -> Value {
        try lock.withStagingDirectory { staging in
            let staged = try captures.enumerated().map { index, capture in
                let directory = staging.appending(component: String(index))
                try VerifiedPath.createDirectory(directory)
                return try stage(capture, method: method, externalReaction: externalReaction, application: application,
                                 date: date, in: directory)
            }
            return try body(staged)
        }
    }

    /// Publishes a batch under the caller's store lock, rolling back only the files it placed.
    func publish<Value>(
        _ staged: [StagedItem], into reaction: Reaction, finishing: ([URL]) throws -> Value
    ) throws -> Value {
        var published: [(file: URL, original: URL, fingerprint: SnapshotEntryCache.FileFingerprint?)] = []
        do {
            for entry in staged {
                let file = try place(entry, into: reaction)
                published.append((file, entry.file, try? StoreCodec.fileFingerprint(at: file)))
            }
            return try finishing(published.map(\.file))
        } catch {
            var rollbackFailure: (any Error)?
            for (file, original, fingerprint) in published.reversed() {
                do {
                    guard let fingerprint, try StoreCodec.fileFingerprint(at: file) == fingerprint else {
                        throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: file])
                    }
                    try FileManager.default.renameWithoutReplacing(file, to: original)
                } catch {
                    rollbackFailure = rollbackFailure ?? error
                }
            }
            if let rollbackFailure { throw rollbackFailure }
            throw error
        }
    }

    func upgradePlaceholder(
        _ identifier: ItemID, reaction reactionIdentifier: ReactionID, fingerprint: ItemStore.PlaceholderFingerprint,
        with captures: [Capture], method: Provenance.Method, externalReaction: ExternalReaction?,
        application: SourceApplication?, date: Date, replacesPlaceholder: Bool = true
    ) throws -> Reaction? {
        try upgradePlaceholderDetailed(
            identifier, reaction: reactionIdentifier, fingerprint: fingerprint, with: captures,
            method: method, externalReaction: externalReaction, application: application,
            date: date, replacesPlaceholder: replacesPlaceholder
        )?.reaction
    }

    func upgradePlaceholderDetailed(
        _ identifier: ItemID, reaction reactionIdentifier: ReactionID, fingerprint: ItemStore.PlaceholderFingerprint,
        with captures: [Capture], method: Provenance.Method, externalReaction: ExternalReaction?,
        application: SourceApplication?, date: Date, replacesPlaceholder: Bool = true
    ) throws -> ItemStore.PlaceholderUpgradeResult? {
        guard !captures.isEmpty else { return nil }
        try lock.ensureNotBeingMoved()
        return try withStagedCaptures(captures, method: method, externalReaction: externalReaction,
                                      application: application, date: date) { staged in
            try lock.withLock {
                guard let found = item(id: identifier), found.reaction.id == reactionIdentifier,
                      (try? placeholderFingerprint(of: found.item)) == fingerprint else { return nil }
                if replacesPlaceholder {
                    switch found.item.payload {
                    case .link, .text: break
                    case .file, .image: return nil
                    }
                }
                let placeholder = try validatedFileURL(of: found.item)
                let carriedMissing = found.item.provenance.mediaNotFetched
                let carriedKinds = found.item.provenance.mediaNotFetchedKinds
                return try publish(staged, into: found.reaction) { placedFiles in
                    guard (try? placeholderFingerprint(of: found.item)) == fingerprint else {
                        throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: placeholder])
                    }
                    let savedItems = try placedFiles.map { try self.item(at: $0, reaction: found.reaction) }
                    if replacesPlaceholder {
                        _ = try moveToTrash(placeholder)
                        do {
                            _ = try FileManager.default.attributesOfItem(atPath: placeholder.nativePath)
                            throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: placeholder])
                        } catch where VerifiedPath.isMissingFileError(error) { }
                    }
                    // Keep durable capture lifecycle records unified across deferred media upgrades.
                    let lifecycle = CaptureLifecycleStore(storeRootDirectory: rootDirectory)
                    let existingRecord = lifecycle.latestRecord(
                        forItemUUID: itemUUID(of: found.item),
                        primaryItemID: found.item.id
                    )
                    let sharedCaptureID = existingRecord?.captureID ?? UUID()
                    let externalKey = existingRecord?.subjectKey
                        ?? (externalReaction.flatMap { ext in ExternalReaction.recordedSubject(of: found.item)?.subject.key })
                    if replacesPlaceholder, var replaced = existingRecord {
                        replaced.disposition = .withdrawnLocal
                        replaced.pendingMediaJobID = nil
                        replaced.updatedAt = Date()
                        try? lifecycle.write(replaced)
                    } else if var retained = existingRecord {
                        retained.disposition = .activePrimary
                        retained.pendingMediaJobID = nil
                        retained.updatedAt = Date()
                        try? lifecycle.write(retained)
                    }
                    for saved in savedItems {
                        _ = try? lifecycle.registerPrimaryMember(
                            captureID: sharedCaptureID,
                            itemUUID: itemUUID(of: saved),
                            primaryItemID: saved.id,
                            reactionID: found.reaction.id,
                            externalReaction: externalReaction?.rawValue ?? existingRecord?.externalReaction,
                            subjectKey: externalKey,
                            reactionGeneration: existingRecord?.reactionGeneration,
                            disposition: .activePrimary,
                            now: date
                        )
                    }
                    let anchorItem = replacesPlaceholder ? savedItems.first : found.item
                    let anchorFingerprint = anchorItem.flatMap { try? self.placeholderFingerprint(of: $0) }
                    return ItemStore.PlaceholderUpgradeResult(
                        reaction: found.reaction,
                        savedItems: savedItems,
                        anchorItem: anchorItem,
                        anchorFingerprint: anchorFingerprint,
                        carriedMediaNotFetched: replacesPlaceholder ? carriedMissing : nil,
                        carriedMediaNotFetchedKinds: replacesPlaceholder ? carriedKinds : nil
                    )
                }
            }
        }
    }

    func markMediaNotFetched(
        _ identifier: ItemID, reaction reactionIdentifier: ReactionID, fingerprint: ItemStore.PlaceholderFingerprint,
        addresses: [URL], kinds: [String: String]? = nil, omittedCount: Int? = nil
    ) throws -> Reaction? {
        let validAddresses = Provenance.webAddresses(addresses)
        let validOmittedCount = Provenance.sanitizedMediaNotFetchedCount(omittedCount)
        guard validAddresses != nil || validOmittedCount != nil else { return nil }
        try lock.ensureNotBeingMoved()
        return try lock.withLock {
            guard let found = item(id: identifier), found.reaction.id == reactionIdentifier,
                  (try? placeholderFingerprint(of: found.item)) == fingerprint else { return nil }
            let file = try validatedFileURL(of: found.item)
            // Written beside the file, as its identifier is: its bytes stay as they were saved.
            var record = StoreCodec.readRecord(of: file) ?? StoreCodec.Record(
                version: StoreCodec.recordVersion,
                captureDate: found.item.captureDate.unixMilliseconds,
                provenance: found.item.provenance,
                linkURL: {
                    if case .link(let url) = found.item.payload { return url }
                    return nil
                }()
            )
            if let validAddresses {
                let mergedAddresses = Provenance.webAddresses((record.provenance.mediaNotFetched ?? []) + validAddresses)
                record.provenance.mediaNotFetched = mergedAddresses
                var mergedKinds = record.provenance.mediaNotFetchedKinds ?? [:]
                for (address, kind) in kinds ?? [:] { mergedKinds[address] = kind }
                record.provenance.mediaNotFetchedKinds = Provenance.sanitizedMediaKinds(mergedKinds, for: mergedAddresses)
            }
            if let validOmittedCount {
                let currentCount = record.provenance.mediaNotFetchedCount ?? 0
                record.provenance.mediaNotFetchedCount = Provenance.sanitizedMediaNotFetchedCount(
                    max(currentCount, validOmittedCount)
                )
            }
            try ExtendedAttribute.set(StoreCodec.recordAttributeName, to: StoreCodec.encoder.encode(record), on: file)
            return found.reaction
        }
    }

    func stage(_ content: Capture.Content, record: inout StoreCodec.Record, in staging: URL) throws -> (URL, String, URL?) {
        switch content {
        case .image(let data, let typeIdentifier):
            let fileExtension = ImageFormat.filenameExtension(ofTypeIdentifier: typeIdentifier) ?? "image"
            let file = staging.appending(path: "item.\(fileExtension)")
            let enriched = ImageMetadata.embedding(record: record, into: data, typeIdentifier: typeIdentifier)
            try VerifiedPath.write(enriched, to: file)
            return (file, fileExtension, nil)

        case .file(let url):
            try VerifiedPath.validate(url)
            try VerifiedPath.ensureDirectory(url.deletingLastPathComponent())
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
            else { throw StoreError.fileNotFound(url) }
            if isDirectory.boolValue {
                try VerifiedPath.ensureDirectory(url)
                return try stage(.link(url), record: &record, in: staging)
            }
            guard VerifiedPath.isComponent(url.lastPathComponent) else { throw CocoaError(.fileReadInvalidFileName) }
            let file = staging.appending(path: url.lastPathComponent)
            try VerifiedPath.copyEntry(url, to: file)
            if LinkFile.isLink(filenameExtension: file.pathExtension), LinkFile.url(in: file) == nil {
                throw CocoaError(.fileReadCorruptFile)
            }
            shareStorage(ofStaged: file, in: staging)
            return (file, Self.fileNameSafe(url.pathExtension), nil)

        case .link(let url):
            record.linkURL = url
            let file = staging.appending(path: "item.\(LinkFile.filenameExtension)")
            try VerifiedPath.write(LinkFile.contents(linkingTo: url, record: record), to: file)
            return (file, LinkFile.filenameExtension, url)

        case .text(let text):
            let file = staging.appending(path: "item.txt")
            try VerifiedPath.write(Data(text.utf8), to: file)
            return (file, "txt", nil)
        }
    }

}
