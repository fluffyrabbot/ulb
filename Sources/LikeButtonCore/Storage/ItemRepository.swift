// SPDX-License-Identifier: MIT

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Reads and writes stored items inside reaction folders, using a per-store stat-validated
/// in-memory entry cache to avoid re-reading unchanged files across snapshots.
package struct ItemRepository: Sendable {
    static let maximumTitleLength = 80

    let rootDirectory: URL
    let lock: StoreLock
    let reactions: ReactionRepository
    let moveToTrash: @Sendable (URL) throws -> URL?
    let isFileDataless: @Sendable (URL) -> Bool
    let usesDefaultDatalessCheck: Bool
    let snapshotCache: SnapshotEntryCache
    let rootAuthorization: RootAuthorization

    init(
        rootDirectory: URL,
        lock: StoreLock,
        reactions: ReactionRepository,
        moveToTrash: @escaping @Sendable (URL) throws -> URL?,
        isFileDataless: @escaping @Sendable (URL) -> Bool = FileAvailability.isDataless,
        usesDefaultDatalessCheck: Bool = false,
        snapshotCache: SnapshotEntryCache = SnapshotEntryCache(),
        rootAuthorization: RootAuthorization = .primaryOnly
    ) {
        self.rootDirectory = rootDirectory
        self.lock = lock
        self.reactions = reactions
        self.moveToTrash = moveToTrash
        self.isFileDataless = isFileDataless
        self.usesDefaultDatalessCheck = usesDefaultDatalessCheck
        self.snapshotCache = snapshotCache
        self.rootAuthorization = rootAuthorization
    }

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

    private func stage(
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

    private func place(_ staged: StagedItem, into reaction: Reaction) throws -> URL {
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

    struct PlaceholderUpgradeResult: Sendable {
        let reaction: Reaction
        let savedItems: [Item]
        let anchorItem: Item?
        let anchorFingerprint: ItemStore.PlaceholderFingerprint?
        let carriedMediaNotFetched: [URL]?
        let carriedMediaNotFetchedKinds: [String: String]?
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
    ) throws -> PlaceholderUpgradeResult? {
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
                    return PlaceholderUpgradeResult(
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

    private func stage(_ content: Capture.Content, record: inout StoreCodec.Record, in staging: URL) throws -> (URL, String, URL?) {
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

    func items() throws -> [Item] {
        readEntries(for: reactions.reactions()).map(\.item)
    }

    func readEntries(for reactionList: [Reaction]) -> [(item: Item, fileSize: Int?, modificationDate: Date?, isDataless: Bool, rawSearchableText: String, foldedSearchableText: String)] {
        var unreadableFolders: [String: String] = [:]
        return readEntries(for: reactionList, unreadableFolders: &unreadableFolders)
    }

    /// The items of `reactionList`'s folders (plus any active mounted `library` projections),
    /// recording unreadable primary folders in `unreadableFolders`, mounted root coverage
    /// statuses in `mountedRootCoverages`, and nested primary truncation in `primaryTruncatedCount`.
    func readEntries(
        for reactionList: [Reaction],
        unreadableFolders: inout [String: String],
        mountedRootCoverages: inout [RootCoverage],
        primaryTruncatedCount: inout Int
    ) -> [(item: Item, fileSize: Int?, modificationDate: Date?, isDataless: Bool, rawSearchableText: String, foldedSearchableText: String)] {
        let (revision, cachedEntries) = snapshotCache.snapshotEntries()
        var updatedPrimaryEntries: [SnapshotEntryCache.Key: SnapshotEntryCache.Entry] = [:]
        updatedPrimaryEntries.reserveCapacity(cachedEntries.count)
        var entries: [(item: Item, fileSize: Int?, modificationDate: Date?, isDataless: Bool, rawSearchableText: String, foldedSearchableText: String)] = []
        entries.reserveCapacity(cachedEntries.count)
        var didChangePrimary = false
        var remainingSidecarBudget = SidecarOverlayReader.defaultScanBudgetBytes

        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        let isUbiquitous = FileAvailability.isUbiquitous(rootDirectory)
        if !isUbiquitous {
            let fileManager = FileManager.default
            for reaction in reactionList {
                let folder: URL
                do {
                    folder = try reactions.checkedFolder(of: reaction)
                } catch {
                    unreadableFolders[reaction.folderName] = Self.reason(error)
                    continue
                }
                if reaction.readsRecursively {
                    readRecursivePrimaryReaction(
                        reaction: reaction,
                        folder: folder,
                        cachedEntries: cachedEntries,
                        remainingSidecarBudget: &remainingSidecarBudget,
                        unreadableFolders: &unreadableFolders,
                        primaryTruncatedCount: &primaryTruncatedCount,
                        didChangePrimary: &didChangePrimary,
                        updatedPrimaryEntries: &updatedPrimaryEntries,
                        entries: &entries
                    )
                    continue
                }
                var folderEntries: [(name: String, url: URL, stat: SnapshotEntryCache.FileStat, isDataless: Bool)] = []
                do {
                    try fileManager.forEachVisibleEntry(in: folder) { name, info in
                        let fileStat = SnapshotEntryCache.FileStat.from(info)
                        let url = folder.appending(path: name, directoryHint: fileStat.isDirectory ? .isDirectory : .notDirectory)
                        let isDataless = usesDefaultDatalessCheck ? fileStat.hasDatalessFlag : isFileDataless(url)
                        folderEntries.append((name: name, url: url, stat: fileStat, isDataless: isDataless))
                    }
                } catch {
                    unreadableFolders[reaction.folderName] = Self.reason(error)
                    continue
                }

                let sidecars = SidecarOverlayReader.resolveDirectory(
                    entries: folderEntries,
                    remainingBudgetBytes: &remainingSidecarBudget
                )
                let companions = Self.resolveCompanions(in: folderEntries)
                for candidate in folderEntries
                    where !sidecars.hiddenSidecarNames.contains(candidate.name)
                    && !companions.hiddenCompanionNames.contains(candidate.name)
                {
                    let key = SnapshotEntryCache.Key(
                        partition: .primary,
                        reactionID: reaction.id,
                        folderName: reaction.folderName,
                        fileName: candidate.name
                    )
                    let expectedSidecars = (sidecars.candidateFingerprintsByMediaName[candidate.name] ?? [])
                        + (companions.fingerprintsByPayloadName[candidate.name].map { [$0] } ?? [])

                    if let cached = cachedEntries[key],
                       cached.fingerprint == candidate.stat.fingerprint,
                       cached.isDataless == candidate.isDataless,
                       cached.sidecarFingerprints == expectedSidecars
                    {
                        entries.append((cached.item, cached.fileSize, cached.modificationDate, cached.isDataless, cached.rawSearchableText, cached.foldedSearchableText))
                        updatedPrimaryEntries[key] = cached
                        continue
                    }

                    let overlay = sidecars.overlaysByMediaName[candidate.name]
                    let companion = companions.companionsByPayloadName[candidate.name]
                    let finderTags = candidate.isDataless ? [] : FinderTagStore.readTagNames(of: candidate.url)
                    if let metadata = try? PlatformFileMetadata.of(candidate.url, isFileDataless: { _ in candidate.isDataless }),
                       let entry = try? itemEntry(
                           at: candidate.url,
                           relativeComponents: [candidate.name],
                           metadata: metadata,
                           reaction: reaction,
                           sidecar: overlay,
                           finderTags: finderTags,
                           companion: companion
                       )
                    {
                        didChangePrimary = true
                        let cachedEntry = SnapshotEntryCache.Entry(
                            fingerprint: candidate.stat.fingerprint,
                            isDataless: entry.isDataless,
                            item: entry.item,
                            fileSize: entry.fileSize,
                            modificationDate: entry.modificationDate,
                            rawSearchableText: entry.rawSearchableText,
                            sidecarFingerprints: expectedSidecars
                        )
                        entries.append((cachedEntry.item, cachedEntry.fileSize, cachedEntry.modificationDate, cachedEntry.isDataless, cachedEntry.rawSearchableText, cachedEntry.foldedSearchableText))
                        updatedPrimaryEntries[key] = cachedEntry
                    }
                }
            }
            let previousPrimaryCount = cachedEntries.keys.count { $0.partition == .primary }
            if updatedPrimaryEntries.count != previousPrimaryCount { didChangePrimary = true }
            snapshotCache.replaceAll(with: updatedPrimaryEntries, from: revision, changed: didChangePrimary)
        } else {
            readUbiquitousPrimaryEntries(
                for: reactionList,
                cachedEntries: cachedEntries,
                revision: revision,
                remainingSidecarBudget: &remainingSidecarBudget,
                unreadableFolders: &unreadableFolders,
                primaryTruncatedCount: &primaryTruncatedCount,
                entries: &entries
            )
        }
        #else
        readUbiquitousPrimaryEntries(
            for: reactionList,
            cachedEntries: cachedEntries,
            revision: revision,
            remainingSidecarBudget: &remainingSidecarBudget,
            unreadableFolders: &unreadableFolders,
            primaryTruncatedCount: &primaryTruncatedCount,
            entries: &entries
        )
        #endif

        // Scan mounted external roots on isolated per-binding I/O lanes outside the primary store lock.
        let authSnapshot = rootAuthorization.snapshot()
        let mountedBindings = authSnapshot.bindings
        if !mountedBindings.isEmpty {
            let reactionsByID = Dictionary(reactionList.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            readMountedEntries(
                bindings: mountedBindings,
                reactionsByID: reactionsByID,
                cachedEntries: cachedEntries,
                remainingSidecarBudget: &remainingSidecarBudget,
                mountedRootCoverages: &mountedRootCoverages,
                entries: &entries
            )
        }
        let activeMountedPartitions = Set(mountedBindings.map(\.partitionKey))
        snapshotCache.pruneOrphanedMountedPartitions(keeping: activeMountedPartitions)

        entries.sort { left, right in (left.item.captureDate, left.item.id) > (right.item.captureDate, right.item.id) }
        return entries
    }

    func readEntries(
        for reactionList: [Reaction],
        unreadableFolders: inout [String: String],
        mountedRootCoverages: inout [RootCoverage]
    ) -> [(item: Item, fileSize: Int?, modificationDate: Date?, isDataless: Bool, rawSearchableText: String, foldedSearchableText: String)] {
        var primaryTruncatedCount = 0
        return readEntries(
            for: reactionList,
            unreadableFolders: &unreadableFolders,
            mountedRootCoverages: &mountedRootCoverages,
            primaryTruncatedCount: &primaryTruncatedCount
        )
    }

    func readEntries(
        for reactionList: [Reaction], unreadableFolders: inout [String: String]
    ) -> [(item: Item, fileSize: Int?, modificationDate: Date?, isDataless: Bool, rawSearchableText: String, foldedSearchableText: String)] {
        var coverages: [RootCoverage] = []
        var primaryTruncatedCount = 0
        return readEntries(
            for: reactionList,
            unreadableFolders: &unreadableFolders,
            mountedRootCoverages: &coverages,
            primaryTruncatedCount: &primaryTruncatedCount
        )
    }

    private func readRecursivePrimaryReaction(
        reaction: Reaction,
        folder: URL,
        cachedEntries: [SnapshotEntryCache.Key: SnapshotEntryCache.Entry],
        remainingSidecarBudget: inout Int,
        unreadableFolders: inout [String: String],
        primaryTruncatedCount: inout Int,
        didChangePrimary: inout Bool,
        updatedPrimaryEntries: inout [SnapshotEntryCache.Key: SnapshotEntryCache.Entry],
        entries: inout [(item: Item, fileSize: Int?, modificationDate: Date?, isDataless: Bool, rawSearchableText: String, foldedSearchableText: String)]
    ) {
        let datalessChecker: (@Sendable (URL) -> Bool)? = usesDefaultDatalessCheck ? nil : isFileDataless
        let walked = DirectoryWalker.walk(
            rootDirectory: folder,
            relativePrefix: [],
            bindingID: nil,
            options: DirectoryWalker.Options(maxDepth: DirectoryWalker.defaultMaxDepth, filesOnly: false),
            isFileDataless: datalessChecker
        )
        if !walked.isComplete {
            if walked.coverageStatus == .truncated {
                primaryTruncatedCount += walked.truncatedEntryCount
            } else {
                unreadableFolders[reaction.folderName] = walked.errorReason ?? "Folder could not be read."
                return
            }
        }
        var entriesByParent: [String: [DirectoryWalker.Entry]] = [:]
        for walkedEntry in walked.entries {
            let parent = walkedEntry.relativeComponents.dropLast().joined(separator: "/")
            entriesByParent[parent, default: []].append(walkedEntry)
        }
        for parent in entriesByParent.keys.sorted() {
            guard let group = entriesByParent[parent] else { continue }
            let sidecarInputs = group.map {
                (name: $0.relativeComponents.last ?? "", url: $0.url, stat: $0.stat, isDataless: $0.isDataless)
            }
            let sidecars = SidecarOverlayReader.resolveDirectory(
                entries: sidecarInputs,
                remainingBudgetBytes: &remainingSidecarBudget
            )
            let companions = Self.resolveCompanions(in: sidecarInputs)
            for walkedEntry in group {
                guard let leafName = walkedEntry.relativeComponents.last,
                      !sidecars.hiddenSidecarNames.contains(leafName),
                      !companions.hiddenCompanionNames.contains(leafName)
                else { continue }
                let locator = ItemLocator.primary(
                    reactionFolder: reaction.folderName,
                    relativeComponents: walkedEntry.relativeComponents
                )
                let key = SnapshotEntryCache.Key(
                    partition: .primary,
                    reactionID: reaction.id,
                    folderName: reaction.folderName,
                    fileName: locator.relativePath
                )
                let expectedSidecars = (sidecars.candidateFingerprintsByMediaName[leafName] ?? [])
                    + (companions.fingerprintsByPayloadName[leafName].map { [$0] } ?? [])

                if let cached = cachedEntries[key],
                   cached.fingerprint == walkedEntry.stat.fingerprint,
                   cached.isDataless == walkedEntry.isDataless,
                   cached.sidecarFingerprints == expectedSidecars
                {
                    entries.append((cached.item, cached.fileSize, cached.modificationDate, cached.isDataless, cached.rawSearchableText, cached.foldedSearchableText))
                    updatedPrimaryEntries[key] = cached
                    continue
                }
                let overlay = sidecars.overlaysByMediaName[leafName]
                let companion = companions.companionsByPayloadName[leafName]
                let finderTags = walkedEntry.isDataless ? [] : FinderTagStore.readTagNames(of: walkedEntry.url)
                if let metadata = try? PlatformFileMetadata.of(walkedEntry.url, isFileDataless: { _ in walkedEntry.isDataless }),
                   let entry = try? itemEntry(
                       at: walkedEntry.url,
                       relativeComponents: walkedEntry.relativeComponents,
                       metadata: metadata,
                       reaction: reaction,
                       sidecar: overlay,
                       finderTags: finderTags,
                       companion: companion
                   )
                {
                    didChangePrimary = true
                    let cachedEntry = SnapshotEntryCache.Entry(
                        fingerprint: walkedEntry.stat.fingerprint,
                        isDataless: entry.isDataless,
                        item: entry.item,
                        fileSize: entry.fileSize,
                        modificationDate: entry.modificationDate,
                        rawSearchableText: entry.rawSearchableText,
                        sidecarFingerprints: expectedSidecars
                    )
                    entries.append((cachedEntry.item, cachedEntry.fileSize, cachedEntry.modificationDate, cachedEntry.isDataless, cachedEntry.rawSearchableText, cachedEntry.foldedSearchableText))
                    updatedPrimaryEntries[key] = cachedEntry
                }
            }
        }
    }

    private func readUbiquitousPrimaryEntries(
        for reactionList: [Reaction],
        cachedEntries: [SnapshotEntryCache.Key: SnapshotEntryCache.Entry],
        revision: UInt64,
        remainingSidecarBudget: inout Int,
        unreadableFolders: inout [String: String],
        primaryTruncatedCount: inout Int,
        entries: inout [(item: Item, fileSize: Int?, modificationDate: Date?, isDataless: Bool, rawSearchableText: String, foldedSearchableText: String)]
    ) {
        var updatedPrimaryEntries: [SnapshotEntryCache.Key: SnapshotEntryCache.Entry] = [:]
        updatedPrimaryEntries.reserveCapacity(cachedEntries.count)
        var didChange = false
        for reaction in reactionList {
            let folder: URL
            do {
                folder = try reactions.checkedFolder(of: reaction)
            } catch {
                unreadableFolders[reaction.folderName] = Self.reason(error)
                continue
            }
            if reaction.writeLayout.requiresRecursiveRead {
                readRecursivePrimaryReaction(
                    reaction: reaction,
                    folder: folder,
                    cachedEntries: cachedEntries,
                    remainingSidecarBudget: &remainingSidecarBudget,
                    unreadableFolders: &unreadableFolders,
                    primaryTruncatedCount: &primaryTruncatedCount,
                    didChangePrimary: &didChange,
                    updatedPrimaryEntries: &updatedPrimaryEntries,
                    entries: &entries
                )
                continue
            }
            let visibleItems: [VisibleItemEntry]
            do {
                visibleItems = try listVisibleItems(of: reaction)
            } catch {
                unreadableFolders[reaction.folderName] = Self.reason(error)
                continue
            }

            let folderEntries: [(name: String, url: URL, stat: SnapshotEntryCache.FileStat, isDataless: Bool)] = visibleItems.compactMap { visible in
                guard let stat = SnapshotEntryCache.FileStat.of(visible.url) else { return nil }
                return (visible.url.lastPathComponent, visible.url, stat, visible.metadata.isDataless)
            }
            let sidecars = SidecarOverlayReader.resolveDirectory(
                entries: folderEntries,
                remainingBudgetBytes: &remainingSidecarBudget
            )
            let companions = Self.resolveCompanions(in: folderEntries)

            for visible in visibleItems {
                let name = visible.url.lastPathComponent
                if sidecars.hiddenSidecarNames.contains(name) || companions.hiddenCompanionNames.contains(name) { continue }
                let key = SnapshotEntryCache.Key(
                    partition: .primary,
                    reactionID: reaction.id,
                    folderName: reaction.folderName,
                    fileName: name
                )
                let expectedSidecars = (sidecars.candidateFingerprintsByMediaName[name] ?? [])
                    + (companions.fingerprintsByPayloadName[name].map { [$0] } ?? [])
                let fingerprint = SnapshotEntryCache.FileFingerprint.of(visible.url)
                if let fingerprint,
                   let cached = cachedEntries[key],
                   cached.fingerprint == fingerprint,
                   cached.isDataless == visible.metadata.isDataless,
                   cached.sidecarFingerprints == expectedSidecars
                {
                    entries.append((cached.item, cached.fileSize, cached.modificationDate, cached.isDataless, cached.rawSearchableText, cached.foldedSearchableText))
                    updatedPrimaryEntries[key] = cached
                    continue
                }

                let overlay = sidecars.overlaysByMediaName[name]
                let companion = companions.companionsByPayloadName[name]
                let finderTags = visible.metadata.isDataless ? [] : FinderTagStore.readTagNames(of: visible.url)
                if let entry = try? itemEntry(
                    at: visible.url,
                    relativeComponents: [name],
                    metadata: visible.metadata,
                    reaction: reaction,
                    sidecar: overlay,
                    finderTags: finderTags,
                    companion: companion
                ) {
                    didChange = true
                    let raw = entry.rawSearchableText
                    let folded = SearchTextFolding.fold(raw)
                    entries.append((entry.item, entry.fileSize, entry.modificationDate, entry.isDataless, raw, folded))
                    if let fingerprint {
                        updatedPrimaryEntries[key] = SnapshotEntryCache.Entry(
                            fingerprint: fingerprint,
                            isDataless: entry.isDataless,
                            item: entry.item,
                            fileSize: entry.fileSize,
                            modificationDate: entry.modificationDate,
                            rawSearchableText: raw,
                            foldedSearchableText: folded,
                            sidecarFingerprints: expectedSidecars
                        )
                    }
                }
            }
        }
        let previousPrimaryCount = cachedEntries.keys.count { $0.partition == .primary }
        if updatedPrimaryEntries.count != previousPrimaryCount { didChange = true }
        snapshotCache.replaceAll(with: updatedPrimaryEntries, from: revision, changed: didChange)
    }

    private func readMountedEntries(
        bindings: [MountedRootBinding],
        reactionsByID: [ReactionID: Reaction],
        cachedEntries: [SnapshotEntryCache.Key: SnapshotEntryCache.Entry],
        remainingSidecarBudget: inout Int,
        mountedRootCoverages: inout [RootCoverage],
        entries: inout [(item: Item, fileSize: Int?, modificationDate: Date?, isDataless: Bool, rawSearchableText: String, foldedSearchableText: String)]
    ) {
        let datalessChecker: (@Sendable (URL) -> Bool)? = usesDefaultDatalessCheck ? nil : isFileDataless

        for binding in bindings {
            let (currentRevision, _) = snapshotCache.snapshotEntries()
            // Probe root availability, readability, and expected volume identity on isolated I/O lane.
            let preflight: (status: RootCoverageStatus, reason: String?) = {
                do {
                    return try RootIOExecutor.shared.perform(for: binding.bindingID) {
                        do {
                            try VerifiedPath.ensureDirectory(binding.rootDirectory)
                        } catch let posix as POSIXError {
                            switch posix.code {
                            case .EACCES, .EPERM: return (.denied, Self.reason(posix))
                            case .ENOENT, .ENOTDIR, .ESTALE, .ENXIO, .ETIMEDOUT: return (.unavailable, Self.reason(posix))
                            default: return (.failed, Self.reason(posix))
                            }
                        } catch {
                            let ns = error as NSError
                            if ns.domain == NSCocoaErrorDomain, ns.code == CocoaError.fileReadNoPermission.rawValue {
                                return (.denied, Self.reason(error))
                            }
                            if VerifiedPath.isMissingFileError(error) {
                                return (.unavailable, Self.reason(error))
                            }
                            return (.failed, Self.reason(error))
                        }
                        if let expectedVolume = binding.expectedVolumeIdentity,
                           let currentVolume = PhysicalVolumeIdentity.of(binding.rootDirectory),
                           currentVolume != expectedVolume
                        {
                            return (.replaced, "Mounted folder volume identity changed since adoption.")
                        }
                        return (.current, nil)
                    }
                } catch {
                    return (.unavailable, error.localizedDescription)
                }
            }()

            if preflight.status != .current {
                mountedRootCoverages.append(RootCoverage(
                    bindingID: binding.bindingID,
                    bindingGeneration: binding.generation,
                    kind: binding.capabilities.kind,
                    status: preflight.status,
                    reason: preflight.reason
                ))
                // Preserve cached partition entries when root is unavailable/denied/replaced.
                snapshotCache.reconcilePartition(
                    binding.partitionKey,
                    coverage: preflight.status,
                    updates: [:],
                    from: currentRevision
                )
                continue
            }

            var partitionUpdates: [SnapshotEntryCache.Key: SnapshotEntryCache.Entry] = [:]
            var bindingStatus: RootCoverageStatus = .current
            var bindingReason: String?
            var totalTruncated = 0

            for projection in binding.projections {
                guard let reaction = reactionsByID[projection.reactionID] else { continue }
                let walkRoot: URL
                let relativePrefix: [String]
                let filesOnly: Bool
                switch projection.scope {
                case .entireTree:
                    walkRoot = binding.rootDirectory
                    relativePrefix = []
                    filesOnly = false
                case .topLevelFilesOnly:
                    walkRoot = binding.rootDirectory
                    relativePrefix = []
                    filesOnly = true
                case .subdirectory(let components):
                    var target = binding.rootDirectory
                    for component in components {
                        target = target.appending(path: component, directoryHint: .isDirectory)
                    }
                    walkRoot = target
                    relativePrefix = components
                    filesOnly = false
                }

                let walked = DirectoryWalker.walk(
                    rootDirectory: walkRoot,
                    relativePrefix: relativePrefix,
                    bindingID: binding.bindingID,
                    options: DirectoryWalker.Options(maxDepth: binding.maxDepth, filesOnly: filesOnly),
                    isFileDataless: datalessChecker
                )
                totalTruncated += walked.truncatedEntryCount
                if !walked.isComplete {
                    if bindingStatus == .current || walked.coverageStatus == .denied || walked.coverageStatus == .unavailable {
                        bindingStatus = walked.coverageStatus
                        bindingReason = walked.errorReason
                    }
                }

                // Group walked entries by parent relative directory for per-directory sidecar resolution.
                var entriesByParent: [String: [DirectoryWalker.Entry]] = [:]
                for walkedEntry in walked.entries {
                    let parent = walkedEntry.relativeComponents.dropLast().joined(separator: "/")
                    entriesByParent[parent, default: []].append(walkedEntry)
                }

                var hitIOFailure = false
                for parent in entriesByParent.keys.sorted() {
                    guard let group = entriesByParent[parent] else { continue }
                    let currentBudget = remainingSidecarBudget
                    let directoryOutcome: (
                        entries: [(SnapshotEntryCache.Key, SnapshotEntryCache.Entry)],
                        remainingBudget: Int
                    )
                    do {
                        directoryOutcome = try RootIOExecutor.shared.perform(for: binding.bindingID) {
                            var localBudget = currentBudget
                            let sidecarInputs = group.map {
                                (name: $0.relativeComponents.last ?? "", url: $0.url, stat: $0.stat, isDataless: $0.isDataless)
                            }
                            let sidecars = SidecarOverlayReader.resolveDirectory(
                                entries: sidecarInputs,
                                remainingBudgetBytes: &localBudget
                            )
                            let companions = Self.resolveCompanions(in: sidecarInputs)
                            var builtForDirectory: [(SnapshotEntryCache.Key, SnapshotEntryCache.Entry)] = []
                            builtForDirectory.reserveCapacity(group.count)

                            for walkedEntry in group {
                                guard let leafName = walkedEntry.relativeComponents.last,
                                      !sidecars.hiddenSidecarNames.contains(leafName),
                                      !companions.hiddenCompanionNames.contains(leafName)
                                else { continue }

                                let locator = ItemLocator.mounted(
                                    reactionFolder: reaction.folderName,
                                    bindingID: binding.bindingID,
                                    relativeComponents: walkedEntry.relativeComponents
                                )
                                let key = SnapshotEntryCache.Key(
                                    partition: binding.partitionKey,
                                    reactionID: reaction.id,
                                    folderName: reaction.folderName,
                                    fileName: locator.relativePath
                                )
                                let expectedSidecars = (sidecars.candidateFingerprintsByMediaName[leafName] ?? [])
                                    + (companions.fingerprintsByPayloadName[leafName].map { [$0] } ?? [])

                                if let cached = cachedEntries[key],
                                   cached.fingerprint == walkedEntry.stat.fingerprint,
                                   cached.isDataless == walkedEntry.isDataless,
                                   cached.sidecarFingerprints == expectedSidecars
                                {
                                    builtForDirectory.append((key, cached))
                                    continue
                                }

                                let overlay = sidecars.overlaysByMediaName[leafName]
                                let finderTags = walkedEntry.isDataless ? [] : FinderTagStore.readTagNames(of: walkedEntry.url)
                                if let metadata = try? PlatformFileMetadata.of(walkedEntry.url, isFileDataless: { _ in walkedEntry.isDataless }),
                                   let built = try? mountedItemEntry(
                                       at: walkedEntry.url,
                                       locator: locator,
                                       metadata: metadata,
                                       reaction: reaction,
                                       sidecar: overlay,
                                       finderTags: finderTags
                                   )
                                {
                                    let cachedEntry = SnapshotEntryCache.Entry(
                                        fingerprint: walkedEntry.stat.fingerprint,
                                        isDataless: built.isDataless,
                                        item: built.item,
                                        fileSize: built.fileSize,
                                        modificationDate: built.modificationDate,
                                        rawSearchableText: built.rawSearchableText,
                                        sidecarFingerprints: expectedSidecars
                                    )
                                    builtForDirectory.append((key, cachedEntry))
                                }
                            }
                            return (builtForDirectory, localBudget)
                        }
                    } catch {
                        bindingStatus = .unavailable
                        bindingReason = error.localizedDescription
                        hitIOFailure = true
                        break
                    }
                    remainingSidecarBudget = directoryOutcome.remainingBudget
                    for (key, cachedEntry) in directoryOutcome.entries {
                        entries.append((cachedEntry.item, cachedEntry.fileSize, cachedEntry.modificationDate, cachedEntry.isDataless, cachedEntry.rawSearchableText, cachedEntry.foldedSearchableText))
                        partitionUpdates[key] = cachedEntry
                    }
                }
                if hitIOFailure { break }
            }

            snapshotCache.reconcilePartition(
                binding.partitionKey,
                coverage: bindingStatus,
                updates: partitionUpdates,
                from: currentRevision
            )
            mountedRootCoverages.append(RootCoverage(
                bindingID: binding.bindingID,
                bindingGeneration: binding.generation,
                kind: binding.capabilities.kind,
                status: bindingStatus,
                reason: bindingReason,
                truncatedEntryCount: totalTruncated
            ))
        }
    }

    private func listVisibleItems(of reaction: Reaction) throws -> [VisibleItemEntry] {
        try FileManager.default.listVisibleItemEntries(in: reactions.folder(of: reaction), isFileDataless: isFileDataless)
            .filter { !Self.isHiddenItem($0.url) }
    }

    /// Why a folder could not be read, in the system's words.
    static func reason(_ error: any Error) -> String {
        let error = error as NSError
        if error.domain == NSPOSIXErrorDomain, let code = Int32(exactly: error.code) {
            return String(cString: strerror(code))
        }
        return error.localizedDescription
    }

    func itemFiles(of reaction: Reaction) -> [URL] {
        if reaction.readsRecursively {
            let walked = DirectoryWalker.walk(
                rootDirectory: reactions.folder(of: reaction),
                bindingID: nil,
                options: DirectoryWalker.Options(maxDepth: DirectoryWalker.defaultMaxDepth, filesOnly: false),
                isFileDataless: usesDefaultDatalessCheck ? nil : isFileDataless
            )
            return walked.entries.map(\.url)
        }
        return FileManager.default.visibleEntries(of: reactions.folder(of: reaction), properties: PlatformFileMetadata.itemResourceKeys)
            .filter { !Self.isHiddenItem($0) }
    }

    /// Enumerates every item to relocate out of `reaction`, failing closed if the walk was
    /// truncated by depth limits or encountered unreadable subdirectories so un-enumerated
    /// descendants can never be trashed when retiring the folder.
    func itemFilesForRelocation(of reaction: Reaction) throws -> [URL] {
        let folder = try reactions.checkedFolder(of: reaction)
        if reaction.readsRecursively {
            let walked = DirectoryWalker.walk(
                rootDirectory: folder,
                bindingID: nil,
                options: DirectoryWalker.Options(maxDepth: DirectoryWalker.defaultMaxDepth, filesOnly: false),
                isFileDataless: usesDefaultDatalessCheck ? nil : isFileDataless
            )
            guard walked.isComplete else {
                throw StoreError.incompleteEnumeration(
                    walked.errorReason ?? "Reaction folder '\(reaction.folderName)' could not be completely enumerated."
                )
            }
            return walked.entries.map(\.url)
        }
        return try listVisibleItems(of: reaction).map(\.url)
    }

    /// Removes empty organizational subdirectories left inside `reaction` after relocating items.
    /// Directories that still contain hidden dotfiles, symlinks, or un-moved files fail
    /// `deleteEmptyDirectory` and remain intact so `isPhysicallyEmpty` refuses to trash the folder.
    func pruneEmptyNestedSubdirectories(in reaction: Reaction) {
        guard reaction.readsRecursively else { return }
        let root = reactions.folder(of: reaction)
        var directories: [(url: URL, depth: Int)] = []
        func collect(_ dir: URL, depth: Int) {
            let children = FileManager.default.visibleDirectoryEntries(of: dir)
            for child in children where !child.url.lastPathComponent.hasPrefix(".") && child.isDirectory && !child.isPackage {
                directories.append((child.url, depth))
                if depth < DirectoryWalker.defaultMaxDepth {
                    collect(child.url, depth: depth + 1)
                }
            }
        }
        collect(root, depth: 1)
        for entry in directories.sorted(by: { $0.depth > $1.depth }) {
            try? VerifiedPath.deleteEmptyDirectory(entry.url)
        }
    }

    /// Known ULB/OS metadata filenames permitted inside an otherwise empty reaction folder.
    private static let permittedEmptyFolderMetadataNames: Set<String> = [
        ".", "..",
        ReactionRepository.reactionRecordFileName,
        ReactionRepository.reactionImageFileName,
        ReactionRepository.reactionDisplayFileName,
        ".DS_Store",
    ]

    /// Returns `true` strictly when every physical directory entry (including hidden dotfiles,
    /// `UF_HIDDEN`, symlinks, and non-component names) is absent or a recognized ULB metadata file.
    /// Throws on unreadable directories so unreadability is never mistaken for emptiness.
    func isPhysicallyEmpty(of reaction: Reaction) throws -> Bool {
        let folder = try reactions.checkedFolder(of: reaction)
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        let descriptor: Int32
        do {
            descriptor = try VerifiedPath.directory(folder, readable: true)
        } catch let error as POSIXError where error.code == .ENOENT {
            return true
        } catch where VerifiedPath.isMissingFileError(error) {
            return true
        }
        guard let stream = fdopendir(descriptor) else {
            let code = errno
            close(descriptor)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        defer { closedir(stream) }
        while let entry = readdir(stream) {
            guard let name = withUnsafeBytes(of: &entry.pointee.d_name, {
                String(validatingCString: $0.baseAddress!.assumingMemoryBound(to: CChar.self))
            }) else {
                return false
            }
            if !Self.permittedEmptyFolderMetadataNames.contains(name) {
                return false
            }
        }
        return true
        #else
        do {
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.nativePath)
            return names.allSatisfy { Self.permittedEmptyFolderMetadataNames.contains($0) }
        } catch where VerifiedPath.isMissingFileError(error) {
            return true
        }
        #endif
    }

    func itemCount(of reaction: Reaction) throws -> Int {
        let folder = try reactions.checkedFolder(of: reaction)
        var primaryCount = 0
        if reaction.readsRecursively {
            if FileManager.default.fileExists(atPath: folder.nativePath) {
                let walked = DirectoryWalker.walk(
                    rootDirectory: folder,
                    bindingID: nil,
                    options: DirectoryWalker.Options(maxDepth: DirectoryWalker.defaultMaxDepth, filesOnly: false),
                    isFileDataless: usesDefaultDatalessCheck ? nil : isFileDataless
                )
                if !walked.isComplete, walked.coverageStatus != .truncated {
                    throw CocoaError(.fileReadNoPermission, userInfo: [NSURLErrorKey: folder])
                }
                primaryCount = walked.entries.count
            }
        } else {
            do {
                #if canImport(Darwin)
                try FileManager.default.forEachVisibleEntry(in: folder) { _, _ in primaryCount += 1 }
                #else
                primaryCount = try listVisibleItems(of: reaction).count
                #endif
            } catch let error as POSIXError where error.code == .ENOENT {
                primaryCount = 0
            } catch where VerifiedPath.isMissingFileError(error) {
                primaryCount = 0
            }
        }

        // Include mounted library projections targeting this reaction without faulting cloud files.
        let bindings = rootAuthorization.snapshot().bindings
        guard !bindings.isEmpty else { return primaryCount }
        var mountedCount = 0
        let datalessChecker: (@Sendable (URL) -> Bool)? = usesDefaultDatalessCheck ? nil : isFileDataless
        for binding in bindings {
            for projection in binding.projections where projection.reactionID == reaction.id {
                let walkRoot: URL
                let filesOnly: Bool
                switch projection.scope {
                case .entireTree:
                    walkRoot = binding.rootDirectory
                    filesOnly = false
                case .topLevelFilesOnly:
                    walkRoot = binding.rootDirectory
                    filesOnly = true
                case .subdirectory(let components):
                    var target = binding.rootDirectory
                    for component in components {
                        target = target.appending(path: component, directoryHint: .isDirectory)
                    }
                    walkRoot = target
                    filesOnly = false
                }
                let walked = DirectoryWalker.walk(
                    rootDirectory: walkRoot,
                    bindingID: binding.bindingID,
                    options: DirectoryWalker.Options(maxDepth: binding.maxDepth, filesOnly: filesOnly),
                    isFileDataless: datalessChecker
                )
                mountedCount += walked.entries.count
            }
        }
        return primaryCount + mountedCount
    }

    private static func isHiddenItem(_ file: URL) -> Bool {
        let name = file.lastPathComponent
        return name.hasPrefix(".") || !VerifiedPath.isComponent(name)
    }

    func item(at file: URL, reaction: Reaction) throws -> Item {
        let metadata = try PlatformFileMetadata.of(file, isFileDataless: isFileDataless)
        return try itemEntry(at: file, metadata: metadata, reaction: reaction).item
    }

    /// The item of an identifier (`.primary` or `.mounted`), found via `ItemLocator` with
    /// exact parity against snapshot enumeration rules (projection scope, depth, package
    /// boundaries, volume identity, and isolated mounted-root I/O) without following symlinks.
    func item(id: ItemID) -> (item: Item, reaction: Reaction, fileSize: Int?)? {
        let composedID = PortableFileName.composed(id.rawValue)
        guard let locator = ItemLocator(itemID: ItemID(composedID)),
              let reaction = reactions.reactions().first(where: {
                  PortableFileName.composed($0.folderName) == PortableFileName.composed(locator.reactionFolder)
              })
        else { return nil }

        switch locator {
        case .primary(_, let relativeComponents) where relativeComponents.count == 1:
            if let directURL = try? locator.resolveURL(primaryRoot: rootDirectory, mountedRoot: { _ in nil }),
               let stat = SnapshotEntryCache.FileStat.of(directURL),
               !reaction.readsRecursively || !stat.isDirectory || Self.isPackageDirectory(directURL),
               let metadata = try? PlatformFileMetadata.of(directURL, isFileDataless: isFileDataless)
            {
                let finderTags = metadata.isDataless ? [] : FinderTagStore.readTagNames(of: directURL)
                let sidecar = Self.readDirectSidecar(
                    for: directURL,
                    in: directURL.deletingLastPathComponent(),
                    isDataless: metadata.isDataless
                )
                if let entry = try? itemEntry(
                    at: directURL,
                    relativeComponents: relativeComponents,
                    metadata: metadata,
                    reaction: reaction,
                    sidecar: sidecar,
                    finderTags: finderTags
                ),
                   PortableFileName.composed(entry.item.id.rawValue) == composedID
                {
                    return (entry.item, reaction, entry.fileSize)
                }
            }
            // Fallback for Unicode NFC/NFD composition differences on byte-exact filesystems.
            guard let listed = (try? listVisibleItems(of: reaction))?.first(where: {
                PortableFileName.composed($0.url.lastPathComponent) == PortableFileName.composed(relativeComponents[0])
            }),
                  !reaction.readsRecursively || !listed.metadata.isDirectory || Self.isPackageDirectory(listed.url),
                  let entry = try? itemEntry(
                      at: listed.url,
                      metadata: listed.metadata,
                      reaction: reaction,
                      sidecar: Self.readDirectSidecar(
                          for: listed.url,
                          in: listed.url.deletingLastPathComponent(),
                          isDataless: listed.metadata.isDataless
                      ),
                      finderTags: listed.metadata.isDataless ? [] : FinderTagStore.readTagNames(of: listed.url)
                  ),
                  PortableFileName.composed(entry.item.id.rawValue) == composedID
            else { return nil }
            return (entry.item, reaction, entry.fileSize)

        case .primary(_, let relativeComponents):
            guard reaction.readsRecursively,
                  relativeComponents.count - 1 <= DirectoryWalker.defaultMaxDepth,
                  let reactionFolder = try? reactions.checkedFolder(of: reaction),
                  !Self.hasPackageAncestor(relativeComponents: relativeComponents, inside: reactionFolder),
                  let url = try? locator.resolveURL(primaryRoot: rootDirectory, mountedRoot: { _ in nil }),
                  let stat = SnapshotEntryCache.FileStat.of(url),
                  !stat.isDirectory || Self.isPackageDirectory(url),
                  let metadata = try? PlatformFileMetadata.of(url, isFileDataless: isFileDataless)
            else { return nil }
            let finderTags = metadata.isDataless ? [] : FinderTagStore.readTagNames(of: url)
            let sidecar = Self.readDirectSidecar(
                for: url,
                in: url.deletingLastPathComponent(),
                isDataless: metadata.isDataless
            )
            guard let entry = try? itemEntry(
                at: url,
                relativeComponents: relativeComponents,
                metadata: metadata,
                reaction: reaction,
                sidecar: sidecar,
                finderTags: finderTags
            ),
                  PortableFileName.composed(entry.item.id.rawValue) == composedID
            else { return nil }
            return (entry.item, reaction, entry.fileSize)

        case .mounted(_, let bindingID, let relativeComponents):
            guard let binding = rootAuthorization.binding(for: bindingID),
                  let matchedProjection = Self.matchingProjection(
                      for: relativeComponents,
                      reactionID: reaction.id,
                      in: binding
                  )
            else { return nil }
            let ancestorStartIndex: Int
            switch matchedProjection.scope {
            case .entireTree, .topLevelFilesOnly:
                ancestorStartIndex = 0
            case .subdirectory(let prefix):
                ancestorStartIndex = prefix.count
            }
            return try? RootIOExecutor.shared.perform(for: binding.bindingID) {
                if let expectedVolume = binding.expectedVolumeIdentity,
                   let currentVolume = PhysicalVolumeIdentity.of(binding.rootDirectory),
                   currentVolume != expectedVolume
                {
                    return nil
                }
                let walkBase: URL
                let walkRelative: [String]
                if ancestorStartIndex > 0 {
                    var base = binding.rootDirectory
                    for component in relativeComponents.prefix(ancestorStartIndex) {
                        base = base.appending(path: component, directoryHint: .isDirectory)
                    }
                    walkBase = base
                    walkRelative = Array(relativeComponents.dropFirst(ancestorStartIndex))
                } else {
                    walkBase = binding.rootDirectory
                    walkRelative = relativeComponents
                }
                guard !Self.hasPackageAncestor(relativeComponents: walkRelative, inside: walkBase),
                      let url = try? locator.resolveURL(
                          primaryRoot: rootDirectory,
                          mountedRoot: { id in id == binding.bindingID ? binding.rootDirectory : nil }
                      ),
                      let stat = SnapshotEntryCache.FileStat.of(url),
                      !stat.isDirectory || Self.isPackageDirectory(url),
                      let metadata = try? PlatformFileMetadata.of(url, isFileDataless: isFileDataless)
                else { return nil }
                let finderTags = metadata.isDataless ? [] : FinderTagStore.readTagNames(of: url)
                let parentDir = url.deletingLastPathComponent()
                let siblingSidecar = Self.readDirectSidecar(for: url, in: parentDir, isDataless: metadata.isDataless)
                guard let built = try? mountedItemEntry(
                    at: url,
                    locator: locator,
                    metadata: metadata,
                    reaction: reaction,
                    sidecar: siblingSidecar,
                    finderTags: finderTags
                ),
                      PortableFileName.composed(built.item.id.rawValue) == composedID
                else { return nil }
                return (built.item, reaction, built.fileSize)
            }
        }
    }

    private static func matchingProjection(
        for relativeComponents: [String],
        reactionID: ReactionID,
        in binding: MountedRootBinding
    ) -> LibraryProjection? {
        for projection in binding.projections where projection.reactionID == reactionID {
            switch projection.scope {
            case .entireTree:
                if relativeComponents.count - 1 <= binding.maxDepth {
                    return projection
                }
            case .topLevelFilesOnly:
                if relativeComponents.count == 1 {
                    return projection
                }
            case .subdirectory(let prefix):
                guard relativeComponents.count > prefix.count else { continue }
                let matchesPrefix = zip(prefix, relativeComponents).allSatisfy {
                    PortableFileName.composed($0) == PortableFileName.composed($1)
                }
                if matchesPrefix, (relativeComponents.count - prefix.count - 1) <= binding.maxDepth {
                    return projection
                }
            }
        }
        return nil
    }

    private static func isPackageDirectory(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty, DirectoryWalker.defaultPackageExtensions.contains(ext) {
            return true
        }
        #if canImport(Darwin)
        if let values = try? url.resourceValues(forKeys: [.isPackageKey]), values.isPackage == true {
            return true
        }
        #endif
        return false
    }

    private static func hasPackageAncestor(relativeComponents: [String], inside baseDirectory: URL) -> Bool {
        guard relativeComponents.count > 1 else { return false }
        var current = baseDirectory
        for component in relativeComponents.dropLast() {
            current = current.appending(path: component, directoryHint: .isDirectory)
            if isPackageDirectory(current) {
                return true
            }
        }
        return false
    }

    private static func readDirectSidecar(for file: URL, in directory: URL, isDataless: Bool) -> ItemSidecarOverlay? {
        guard !isDataless else { return nil }
        for candidateName in SidecarOverlayReader.candidateFileNames(for: file.lastPathComponent) {
            let candidateURL = directory.appending(path: candidateName, directoryHint: .notDirectory)
            guard let stat = SnapshotEntryCache.FileStat.of(candidateURL),
                  !stat.isDirectory, !stat.hasDatalessFlag,
                  stat.fingerprint.fileSize > 0,
                  stat.fingerprint.fileSize <= Int64(SidecarOverlayReader.maximumFileBytes),
                  let data = try? VerifiedPath.localData(candidateURL, limit: SidecarOverlayReader.maximumFileBytes),
                  let parsed = SidecarOverlayReader.parse(data: data, fileName: candidateName)
            else { continue }
            return parsed
        }
        return nil
    }

    private struct DirectoryCompanionResolution {
        let companionsByPayloadName: [String: PortableCompanion]
        let fingerprintsByPayloadName: [String: SidecarCandidateFingerprint]
        let hiddenCompanionNames: Set<String>
    }

    /// Resolves valid `.ulb.json` companions in one directory, hiding only companions whose
    /// declared `associatedFileName` matches an existing sibling payload entry in the same directory.
    private static func resolveCompanions(
        in entries: [(name: String, url: URL, stat: SnapshotEntryCache.FileStat, isDataless: Bool)]
    ) -> DirectoryCompanionResolution {
        var companionEntries: [(name: String, url: URL, stat: SnapshotEntryCache.FileStat, isDataless: Bool)] = []
        var payloadNamesByFolded: [String: String] = [:]
        for entry in entries {
            if !entry.stat.isDirectory, PortableCompanion.isCompanionFileName(entry.name) {
                companionEntries.append(entry)
            } else {
                let folded = PortableFileName.composed(entry.name).lowercased()
                if payloadNamesByFolded[folded] == nil {
                    payloadNamesByFolded[folded] = entry.name
                }
            }
        }
        guard !companionEntries.isEmpty else {
            return DirectoryCompanionResolution(
                companionsByPayloadName: [:],
                fingerprintsByPayloadName: [:],
                hiddenCompanionNames: []
            )
        }
        var companionsByPayload: [String: PortableCompanion] = [:]
        var fingerprintsByPayload: [String: SidecarCandidateFingerprint] = [:]
        var hidden: Set<String> = []
        for entry in companionEntries where !entry.isDataless {
            let expectedPayloadName = String(entry.name.dropLast(PortableCompanion.fileSuffix.count))
            let foldedExpected = PortableFileName.composed(expectedPayloadName).lowercased()
            guard let payloadName = payloadNamesByFolded[foldedExpected],
                  let companion = PortableCompanion.read(from: entry.url),
                  PortableFileName.composed(companion.associatedFileName) == PortableFileName.composed(payloadName)
            else { continue }
            companionsByPayload[payloadName] = companion
            fingerprintsByPayload[payloadName] = SidecarCandidateFingerprint(
                fileName: entry.name,
                fingerprint: entry.stat.fingerprint
            )
            hidden.insert(entry.name)
        }
        return DirectoryCompanionResolution(
            companionsByPayloadName: companionsByPayload,
            fingerprintsByPayloadName: fingerprintsByPayload,
            hiddenCompanionNames: hidden
        )
    }

    private func relativeComponents(of file: URL, inside reaction: Reaction) -> [String] {
        let folder = reactions.folder(of: reaction)
        for (base, target) in [
            (folder.standardizedFileURL, file.standardizedFileURL),
            (folder.resolvingSymlinksInPath().standardizedFileURL, file.resolvingSymlinksInPath().standardizedFileURL),
        ] {
            let baseParts = base.pathComponents
            let targetParts = target.pathComponents
            if targetParts.count > baseParts.count,
               Array(targetParts.prefix(baseParts.count)) == baseParts
            {
                let rel = Array(targetParts.dropFirst(baseParts.count))
                if !rel.isEmpty, rel.allSatisfy({ VerifiedPath.isComponent($0) && !$0.hasPrefix(".") }) {
                    return rel
                }
            }
        }
        return [file.lastPathComponent]
    }

    private static func searchableText(
        for item: Item,
        file: URL,
        isDirectory: Bool,
        isDataless: Bool
    ) -> String {
        let base = item.searchableText
        guard !isDirectory, !isDataless,
              PreviewSafety.isExcludedFromSystemPreview(url: file),
              let extracted = InertWebArchiveExtractor.extract(from: file, isFileDataless: { _ in isDataless }),
              let webText = extracted.searchableText
        else { return base }
        return "\(base)\n\(webText)"
    }

    func itemEntry(
        at file: URL,
        relativeComponents explicitRelativeComponents: [String]? = nil,
        metadata: PlatformFileMetadata,
        reaction: Reaction,
        sidecar: ItemSidecarOverlay? = nil,
        finderTags: [String] = [],
        companion: PortableCompanion? = nil
    ) throws -> (item: Item, fileSize: Int?, modificationDate: Date?, isDataless: Bool, rawSearchableText: String) {
        let name = file.lastPathComponent
        let components = explicitRelativeComponents ?? self.relativeComponents(of: file, inside: reaction)
        let xattrRecord = StoreCodec.readRecord(of: file)
        let embeddedImageRecord: StoreCodec.Record?
        if xattrRecord == nil, !metadata.isDataless, !metadata.isDirectory {
            embeddedImageRecord = ImageMetadata.readRecord(of: file)
        } else {
            embeddedImageRecord = nil
        }
        let record = xattrRecord ?? embeddedImageRecord
        let linkContents: LinkFile.Contents?
        if !metadata.isDataless, !metadata.isDirectory, LinkFile.isLink(filenameExtension: file.pathExtension) {
            linkContents = LinkFile.read(from: file)
        } else {
            linkContents = nil
        }
        let effectiveCompanion: PortableCompanion?
        if let companion {
            effectiveCompanion = companion
        } else if record == nil, !metadata.isDataless {
            let compURL = file.deletingLastPathComponent()
                .appending(path: PortableCompanion.companionFileName(for: name), directoryHint: .notDirectory)
            if let loaded = PortableCompanion.read(from: compURL),
               PortableFileName.composed(loaded.associatedFileName) == PortableFileName.composed(name)
            {
                effectiveCompanion = loaded
            } else {
                effectiveCompanion = nil
            }
        } else {
            effectiveCompanion = nil
        }
        let provenance = record?.provenance
            ?? effectiveCompanion?.provenance
            ?? linkContents?.provenance
            ?? StoreCodec.provenanceFromWhereFrom(of: file)
        let captureDate = record.map { Date.fromUnixMilliseconds($0.captureDate) }
            ?? effectiveCompanion?.captureDate
            ?? linkContents?.captureDate
            ?? sidecar?.sourceDate
            ?? metadata.fallbackDate
        let itemID = ItemLocator.primary(
            reactionFolder: reaction.folderName,
            relativeComponents: components
        ).itemID
        let item = Item(
            id: itemID,
            reactionIdentifier: reaction.id,
            payload: Self.payload(
                of: file,
                isDirectory: metadata.isDirectory,
                isDataless: metadata.isDataless,
                record: record,
                linkContents: linkContents
            ),
            provenance: provenance,
            captureDate: captureDate,
            sidecar: sidecar,
            finderTags: finderTags
        )
        let rawSearchableText = Self.searchableText(
            for: item,
            file: file,
            isDirectory: metadata.isDirectory,
            isDataless: metadata.isDataless
        )
        return (item, metadata.fileSize, metadata.modificationDate, metadata.isDataless, rawSearchableText)
    }

    /// Reads an item from a read-only mounted external `library` root without writing bytes or xattrs.
    private func mountedItemEntry(
        at file: URL,
        locator: ItemLocator,
        metadata: PlatformFileMetadata,
        reaction: Reaction,
        sidecar: ItemSidecarOverlay?,
        finderTags: [String]
    ) throws -> (item: Item, fileSize: Int?, modificationDate: Date?, isDataless: Bool, rawSearchableText: String) {
        let linkContents: LinkFile.Contents?
        if !metadata.isDataless, !metadata.isDirectory, LinkFile.isLink(filenameExtension: file.pathExtension) {
            linkContents = LinkFile.read(from: file)
        } else {
            linkContents = nil
        }
        // Read-only mounted library items never carry ULB external-reaction withdrawal ownership,
        // and fall back to sidecar sourceDate or min(creationDate, modificationDate).
        let provenance = linkContents?.provenance ?? StoreCodec.provenanceFromWhereFrom(of: file)
        let captureDate = linkContents?.captureDate
            ?? sidecar?.sourceDate
            ?? metadata.earliestContentDate
        let item = Item(
            id: locator.itemID,
            reactionIdentifier: reaction.id,
            payload: Self.payload(
                of: file,
                isDirectory: metadata.isDirectory,
                isDataless: metadata.isDataless,
                record: nil,
                linkContents: linkContents
            ),
            provenance: provenance,
            captureDate: captureDate,
            sidecar: sidecar,
            finderTags: finderTags
        )
        let rawSearchableText = Self.searchableText(
            for: item,
            file: file,
            isDirectory: metadata.isDirectory,
            isDataless: metadata.isDataless
        )
        return (item, metadata.fileSize, metadata.modificationDate, metadata.isDataless, rawSearchableText)
    }

    static func payload(of file: URL, isDirectory: Bool) -> Item.Payload {
        payload(
            of: file,
            isDirectory: isDirectory,
            isDataless: false,
            record: nil,
            linkContents: isDirectory ? nil : LinkFile.read(from: file)
        )
    }

    private static func payload(
        of file: URL,
        isDirectory: Bool,
        isDataless: Bool,
        record: StoreCodec.Record?,
        linkContents: LinkFile.Contents?
    ) -> Item.Payload {
        let name = file.lastPathComponent
        if isDirectory { return .file(fileName: name) }
        let ext = file.pathExtension.lowercased()
        if isDataless {
            switch ext {
            case LinkFile.propertyListExtension, LinkFile.internetShortcutExtension, "desktop":
                if let url = record?.linkURL ?? record?.provenance.sourceURL {
                    if let allowed = LinkFile.allowedTargetURL(from: url.absoluteString) { return .link(allowed) }
                }
                return .file(fileName: name)
            case "txt", "md", "markdown":
                return .text("")
            default:
                return ImageFormat.isImage(filenameExtension: file.pathExtension)
                    ? .image(fileName: name)
                    : .file(fileName: name)
            }
        }
        switch ext {
        case LinkFile.propertyListExtension, LinkFile.internetShortcutExtension, "desktop":
            if let url = linkContents?.url { return .link(url) }
        case "txt", "md", "markdown":
            if let text = StoreCodec.readUTF8Text(from: file, maxBytes: StoreCodec.textPreviewByteLimit) {
                return .text(text)
            }
        default:
            if ImageFormat.isImage(filenameExtension: file.pathExtension) {
                return .image(fileName: name)
            }
        }
        return .file(fileName: name)
    }

    func fullText(of item: Item) -> String? {
        guard case .text(let preview) = item.payload else { return nil }
        guard let file = try? validatedFileURL(of: item) else { return preview }
        if isFileDataless(file) { return preview }
        return StoreCodec.readUTF8Text(from: file, maxBytes: StoreCodec.maximumTextSize) ?? preview
    }

    func fileURL(of item: Item) -> URL {
        (try? validatedFileURL(of: item, requireExisting: false)) ?? lock.storeLockFile.appending(path: "invalid-item-id")
    }

    /// The item's stable UUID, read from its record without faulting a cloud file. A file
    /// whose contents are in the cloud keeps its record here, as the scan reads it; a file
    /// replaced by a `.icloud` placeholder does not.
    func itemUUID(of item: Item) -> UUID? {
        guard let file = try? validatedFileURL(of: item),
              !FileAvailability.hasCloudPlaceholder(for: file)
        else { return nil }
        return StoreCodec.readRecord(of: file)?.itemUUID
    }

    /// The item's stable UUID, read from its record, or written to it now (as an extended
    /// attribute, leaving the file's bytes alone) when it has none.
    ///
    /// None while the item's file is in the cloud without one, or the record cannot be
    /// written for now: what is kept for the item under its UUID (a note made of it) must be
    /// kept under the one it will keep. Only on a volume that keeps no extended attributes is
    /// a UUID made from the item's name and capture date, which changes if the item moves.
    func ensureItemUUID(for item: Item) -> UUID? {
        if let existing = itemUUID(of: item) { return existing }
        // Never write extended attributes or synthesize metadata into read-only library roots.
        guard rootAuthorization.capabilities(for: item.id).allowsMetadataMutation else { return nil }
        guard let file = try? validatedFileURL(of: item),
              !isFileDataless(file),
              !FileAvailability.hasCloudPlaceholder(for: file)
        else { return nil }
        return try? lock.withLock { () -> UUID? in
            if let existing = StoreCodec.readRecord(of: file)?.itemUUID {
                return existing
            }
            let generated = UUID()
            var record = StoreCodec.readRecord(of: file) ?? StoreCodec.Record(
                version: StoreCodec.recordVersion,
                captureDate: item.captureDate.unixMilliseconds,
                provenance: item.provenance,
                linkURL: {
                    if case .link(let url) = item.payload { return url }
                    return nil
                }()
            )
            record.itemUUID = generated
            do {
                try ExtendedAttribute.set(StoreCodec.recordAttributeName, to: StoreCodec.encoder.encode(record), on: file)
                return generated
            } catch ExtendedAttribute.Failure.lackOfRoom {
                return Self.fallbackStableUUID(for: item)
            } catch {
                return nil
            }
        }
    }

    /// The UUID of an item on a volume that keeps no extended attributes, made from its name
    /// and capture date.
    private static func fallbackStableUUID(for item: Item) -> UUID {
        let seed = "\(PortableFileName.composed(item.id.rawValue))|\(item.captureDate.unixMilliseconds)"
        var h1: UInt64 = 0xcbf2_9ce4_8422_2325
        var h2: UInt64 = 0x8422_2325_cbf2_9ce4
        for byte in seed.utf8 {
            h1 = (h1 ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
            h2 = (h2 ^ UInt64(byte &+ 0x5A)) &* 0x0000_0100_0000_01b3
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(16)
        withUnsafeBytes(of: h1.bigEndian) { bytes.append(contentsOf: $0) }
        withUnsafeBytes(of: h2.bigEndian) { bytes.append(contentsOf: $0) }
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    func validatedFileURL(of item: Item, requireExisting: Bool = true) throws -> URL {
        guard let locator = ItemLocator(itemID: item.id) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        return try locator.resolveURL(
            primaryRoot: rootDirectory,
            mountedRoot: rootAuthorization.rootDirectory(for:),
            requireExisting: requireExisting
        )
    }

    func payloadFileURL(of item: Item) -> URL? {
        switch item.payload {
        case .image, .file: try? validatedFileURL(of: item)
        case .link, .text: nil
        }
    }

    @discardableResult
    func move(_ item: Item, to reactionIdentifier: ReactionID) throws -> Item {
        try rootAuthorization.requireDestructiveMutation(for: item.id, operation: "move items")
        return try lock.withLock {
            let destination = try reactions.currentReaction(reactionIdentifier, among: reactions.reactions())
            guard item.reactionIdentifier != destination.id else { return item }
            let file = try validatedFileURL(of: item, requireExisting: false)
            guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
                throw StoreError.fileNotFound(file)
            }
            return try self.item(at: try move(file, of: item, into: destination), reaction: destination)
        }
    }

    func move(_ file: URL, of item: Item, into destination: Reaction, named fileName: String? = nil) throws -> URL {
        if !StoreCodec.hasRecordAttribute(on: file) {
            let linkURL: URL? = if case .link(let url) = item.payload { url } else { nil }
            let record = StoreCodec.Record(
                version: StoreCodec.recordVersion,
                captureDate: item.captureDate.unixMilliseconds,
                provenance: item.provenance,
                linkURL: linkURL,
                itemUUID: UUID()
            )
            try? ExtendedAttribute.set(StoreCodec.recordAttributeName, to: StoreCodec.encoder.encode(record), on: file)
        }
        let name = (fileName ?? file.lastPathComponent) as NSString
        return try UniqueNameAllocator.place(
            file,
            in: reactions.folder(of: destination),
            stem: name.deletingPathExtension,
            fileExtension: name.pathExtension,
            coordinate: FileAvailability.isUbiquitous(rootDirectory)
        )
    }

    @discardableResult
    func copy(_ item: Item, to reactionIdentifier: ReactionID) throws -> Item {
        try lock.ensureNotBeingMoved()
        let file = try validatedFileURL(of: item, requireExisting: false)
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: file.path(percentEncoded: false)) else { throw StoreError.fileNotFound(file) }
        return try lock.withStagingDirectory { staging in
            let copied = staging.appending(path: file.lastPathComponent)
            // Copy-on-write storage sharing is restricted to roots whose capabilities permit it.
            try VerifiedPath.copyEntry(
                file,
                to: copied,
                sharingStorage: rootAuthorization.capabilities(for: item.id).allowsStorageSharing
            )
            let linkURL: URL? = if case .link(let url) = item.payload { url } else { nil }
            let record = StoreCodec.Record(
                version: StoreCodec.recordVersion,
                captureDate: item.captureDate.unixMilliseconds,
                provenance: item.provenance,
                linkURL: linkURL,
                itemUUID: UUID()
            )
            try StoreCodec.writeMetadata(record: record, on: copied, allowLackOfRoom: false)
            let name = file.lastPathComponent as NSString
            return try lock.withLock {
                let current = try reactions.currentReaction(reactionIdentifier, among: reactions.reactions())
                let placed = try UniqueNameAllocator.place(
                    copied,
                    in: reactions.folder(of: current),
                    stem: name.deletingPathExtension,
                    fileExtension: name.pathExtension,
                    coordinate: FileAvailability.isUbiquitous(rootDirectory)
                )
                return try self.item(at: placed, reaction: current)
            }
        }
    }

    @discardableResult
    func remove(_ item: Item) throws -> URL? {
        try rootAuthorization.requireDestructiveMutation(for: item.id, operation: "trash items")
        return try lock.withLock { try moveToTrash(validatedFileURL(of: item)) }
    }

    @discardableResult
    func restore(_ item: Item, from trashed: URL) throws -> Item {
        try rootAuthorization.requireWrite(for: item.id, operation: "restore items")
        return try lock.withLock {
            let reaction = try reactions.currentReaction(item.reactionIdentifier, among: reactions.reactions())
            guard FileManager.default.fileExists(atPath: trashed.path(percentEncoded: false)) else {
                throw StoreError.fileNotFound(trashed)
            }
            guard let locator = ItemLocator(itemID: item.id), !locator.isMounted else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            let placed: URL
            if locator.relativeComponents.count > 1 {
                var targetDir = reactions.folder(of: reaction)
                for component in locator.relativeComponents.dropLast() {
                    targetDir = targetDir.appending(path: component, directoryHint: .isDirectory)
                    try VerifiedPath.ensureDirectory(targetDir, create: true)
                }
                let name = locator.fileName as NSString
                placed = try UniqueNameAllocator.place(
                    trashed,
                    in: targetDir,
                    stem: name.deletingPathExtension,
                    fileExtension: name.pathExtension,
                    coordinate: FileAvailability.isUbiquitous(rootDirectory)
                )
            } else {
                placed = try move(trashed, of: item, into: reaction, named: locator.fileName)
            }
            Trash.discardRecord(of: trashed)
            return try self.item(at: placed, reaction: reaction)
        }
    }

    static func datePrefix(of date: Date) -> String {
        let components = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        let year = padded(components.year ?? 0, width: 4)
        let month = padded(components.month ?? 0, width: 2)
        let day = padded(components.day ?? 0, width: 2)
        let hour = padded(components.hour ?? 0, width: 2)
        let minute = padded(components.minute ?? 0, width: 2)
        return "\(year)-\(month)-\(day) \(hour).\(minute)"
    }

    private static func padded(_ value: Int, width: Int) -> String {
        let text = String(max(0, value))
        if text.count >= width { return text }
        return String(repeating: "0", count: width - text.count) + text
    }

    static func title(of capture: Capture) -> String {
        let candidates: [String?]
        let fallback: String
        switch capture.content {
        case .image:
            candidates = [capture.pageTitle, capture.title, capture.sourceURL?.deletingPathExtension().lastPathComponent]
            fallback = "Image"
        case .file(let url):
            candidates = [capture.pageTitle, capture.title, url.deletingPathExtension().lastPathComponent]
            fallback = "File"
        case .link(let url):
            candidates = [capture.title, capture.pageTitle, url.host(), url.lastPathComponent]
            fallback = "Link"
        case .text(let text):
            candidates = [capture.title, text.split(whereSeparator: \.isNewline).first.map(String.init), capture.pageTitle]
            fallback = "Text"
        }
        return candidates.lazy.compactMap { $0.map(Self.fileNameSafe) }.first { !$0.isEmpty } ?? fallback
    }

    static func fileNameSafe(_ string: String) -> String {
        let neutralized = string
            .replacingOccurrences(of: "[UNTRUSTED EXTRACTED WEB CONTENT", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "[/UNTRUSTED EXTRACTED WEB CONTENT", with: "", options: .caseInsensitive)
        return PortableFileName.safe(neutralized, maximumLength: maximumTitleLength)
    }
}
