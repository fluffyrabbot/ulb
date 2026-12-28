// SPDX-License-Identifier: MIT

import Foundation

/// Records and withdraws external reactions (likes, bookmarks, upvotes, stars, saves) in their dedicated folders.
package struct ExternalReactionLedger: Sendable {
    let rootDirectory: URL
    let lock: StoreLock
    let reactions: ReactionRepository
    let items: ItemRepository
    let moveToTrash: @Sendable (URL) throws -> URL?
    let isFileDataless: @Sendable (URL) -> Bool
    let usesDefaultDatalessCheck: Bool
    let snapshotCache: SnapshotEntryCache

    init(
        rootDirectory: URL,
        lock: StoreLock,
        reactions: ReactionRepository,
        items: ItemRepository,
        moveToTrash: @escaping @Sendable (URL) throws -> URL?,
        isFileDataless: @escaping @Sendable (URL) -> Bool = FileAvailability.isDataless,
        usesDefaultDatalessCheck: Bool = false,
        snapshotCache: SnapshotEntryCache = SnapshotEntryCache()
    ) {
        self.rootDirectory = rootDirectory
        self.lock = lock
        self.reactions = reactions
        self.items = items
        self.moveToTrash = moveToTrash
        self.isFileDataless = isFileDataless
        self.usesDefaultDatalessCheck = usesDefaultDatalessCheck
        self.snapshotCache = snapshotCache
    }

    func reaction(holding external: ExternalReaction) -> Reaction? {
        reactions.reactions().first { $0.externalIdentifier == external.rawValue }
    }

    /// The reaction holding `external`, to withdraw from: none when no folder holds it, and an
    /// error while a reaction's record is in the cloud, since that folder may.
    private func reactionToWithdrawFrom(holding external: ExternalReaction) throws -> Reaction? {
        if let reaction = reaction(holding: external) { return reaction }
        try reactions.verifyRecordsForMutation()
        // Re-check in case a cloud-evicted `.reaction.json` arrived between the first scan and verification.
        return reaction(holding: external)
    }

    func makeReaction(holding external: ExternalReaction) throws -> Reaction {
        try lock.ensureNotBeingMoved()
        let fileManager = FileManager.default
        try VerifiedPath.ensureDirectory(rootDirectory, create: true)
        return try lock.withLock {
            if let existing = reactions.reactions().first(where: { $0.externalIdentifier == external.rawValue }) {
                return existing
            }
            // A folder whose record is in the cloud may be this site's: making another would
            // leave the site's reactions in two folders.
            try reactions.verifyRecordsForMutation()
            // Re-read after verification so a record that arrived mid-check is never overlooked.
            let current = reactions.reactions()
            if let existing = current.first(where: { $0.externalIdentifier == external.rawValue }) { return existing }
            var identifier = ReactionID(external.rawValue)
            var number = 2
            while current.contains(where: { $0.id == identifier }) {
                identifier = ReactionID("\(external.rawValue)-\(number)")
                number += 1
            }
            return try lock.withStagingDirectory { staging in
                for number in 1...100 {
                    let title = number == 1 ? external.title : "\(external.title) \(number)"
                    guard !current.contains(where: { Reaction.isSameTitle($0.title, title) }) else { continue }
                    let reaction = Reaction(
                        id: identifier, emoji: external.emoji, title: title, icon: external.icon,
                        externalIdentifier: external.rawValue
                    )
                    let made = staging.appending(path: reaction.folderName, directoryHint: .isDirectory)
                    try VerifiedPath.createDirectory(made)
                    try reactions.writeRecord(of: reaction, in: made)
                    do {
                        try FileCoordination.coordinateMove(
                            from: made,
                            to: reactions.folder(of: reaction),
                            coordinate: FileAvailability.isUbiquitous(rootDirectory)
                        ) { source, destination in
                            try fileManager.renameWithoutReplacing(source, to: destination)
                        }
                        return reaction
                    } catch let error as POSIXError where error.code == .EEXIST {
                        try? fileManager.removeItem(at: made)
                        if let existing = self.reaction(holding: external) { return existing }
                    }
                }
                throw StoreError.nameTaken(external.title)
            }
        }
    }

    @discardableResult
    func record(
        _ external: ExternalReaction,
        givenTo subject: ExternalReaction.Subject,
        title: String? = nil,
        pageURL: URL? = nil,
        pageTitle: String? = nil,
        copies: [ExternalReaction.Copy] = [],
        application: SourceApplication? = nil,
        method: Provenance.Method = .externalReaction,
        date: Date = Date(),
        captureID: UUID = UUID(),
        reactionGeneration: UInt64? = nil
    ) throws -> [Item] {
        try recordAtomically(
            external,
            givenTo: subject,
            title: title,
            pageURL: pageURL,
            pageTitle: pageTitle,
            copies: copies,
            application: application,
            method: method,
            date: date,
            captureID: captureID,
            reactionGeneration: reactionGeneration,
            shouldPublishUnderLock: { true },
            afterPublishUnderLock: { _ in () }
        ).items
    }

    /// Stages all captures outside the primary store lock, then performs the cross-process
    /// supersession check, duplicate check, atomic publish, lifecycle registration, and post-publish
    /// anchor inspection inside one critical section.
    func recordAtomically<Outcome>(
        _ external: ExternalReaction,
        givenTo subject: ExternalReaction.Subject,
        title: String? = nil,
        pageURL: URL? = nil,
        pageTitle: String? = nil,
        copies: [ExternalReaction.Copy] = [],
        application: SourceApplication? = nil,
        method: Provenance.Method = .externalReaction,
        date: Date = Date(),
        captureID: UUID = UUID(),
        reactionGeneration: UInt64? = nil,
        shouldPublishUnderLock: () throws -> Bool,
        afterPublishUnderLock: ([Item]) throws -> Outcome
    ) throws -> (items: [Item], outcome: Outcome?, wasSuperseded: Bool) {
        try lock.ensureNotBeingMoved()
        try VerifiedPath.ensureDirectory(rootDirectory, create: true)
        let captures = Self.captures(givenTo: subject, title: title, pageURL: pageURL, pageTitle: pageTitle, copies: copies)
        return try items.withStagedCaptures(
            captures, method: method, externalReaction: external, application: application, date: date
        ) { staged in
            try lock.withLock {
                guard try shouldPublishUnderLock() else {
                    return ([], nil, true)
                }
                let lifecycle = CaptureLifecycleStore(storeRootDirectory: rootDirectory)
                let lifecycleRecords = lifecycle.allRecords()
                // An active migrated capture still counts as on record even when its external drive is offline.
                if CaptureLifecycleStore.hasActiveMigratedExternalRecord(in: lifecycleRecords, external: external, subject: subject) {
                    return ([], try afterPublishUnderLock([]), false)
                }
                try? lifecycle.supersedePendingWithdrawals(in: lifecycleRecords, external: external, subject: subject)
                let reaction = try reaction(holding: external) ?? makeReaction(holding: external)
                guard files(under: reaction, recording: subject, of: external).isEmpty else {
                    return ([], try afterPublishUnderLock([]), false)
                }
                let saved = try publish(staged, in: reaction, subject: subject, isOwnedRecord: method != .archiveImport)
                if method != .archiveImport {
                    for item in saved {
                        _ = try? lifecycle.registerPrimaryMember(
                            captureID: captureID,
                            itemUUID: items.itemUUID(of: item),
                            primaryItemID: item.id,
                            reactionID: reaction.id,
                            externalReaction: external.rawValue,
                            subjectKey: subject.key,
                            reactionGeneration: reactionGeneration,
                            disposition: .activePrimary,
                            now: date
                        )
                    }
                }
                let outcome = try afterPublishUnderLock(saved)
                return (saved, outcome, false)
            }
        }
    }

    /// Called under the store lock after reconciling this reaction folder for the batch.
    func recordInBatch(
        _ external: ExternalReaction,
        in reaction: Reaction,
        givenTo subject: ExternalReaction.Subject,
        title: String? = nil,
        copies: [ExternalReaction.Copy] = [],
        date: Date = Date()
    ) throws -> [Item] {
        let captures = Self.captures(givenTo: subject, title: title, pageURL: nil, pageTitle: nil, copies: copies)
        return try items.withStagedCaptures(
            captures, method: .archiveImport, externalReaction: external, application: nil, date: date
        ) { staged in
            try publish(staged, in: reaction, subject: subject, isOwnedRecord: false)
        }
    }

    private static func captures(
        givenTo subject: ExternalReaction.Subject, title: String?, pageURL: URL?, pageTitle: String?,
        copies: [ExternalReaction.Copy]
    ) -> [Capture] {
        copies.isEmpty
            ? [Capture(content: .link(subject.address), title: title, pageURL: pageURL, pageTitle: pageTitle)]
            : copies.map { $0.capture(of: subject, titled: title) }
    }

    private func publish(
        _ staged: [ItemRepository.StagedItem], in reaction: Reaction, subject: ExternalReaction.Subject,
        isOwnedRecord: Bool
    ) throws -> [Item] {
        let folder = reactions.folder(of: reaction)
        return try items.publish(staged, into: reaction) { files in
            let saved = try files.map { file in
                let relative = Self.relativePath(of: file, inside: folder)
                let components = relative.split(separator: "/").map(String.init)
                let metadata = try PlatformFileMetadata.of(file, isFileDataless: isFileDataless)
                return try items.itemEntry(at: file, relativeComponents: components, metadata: metadata, reaction: reaction).item
            }
            let folderKey = SnapshotEntryCache.ExternalFolderKey(reactionID: reaction.id, folderName: reaction.folderName)
            for file in files {
                if let stat = SnapshotEntryCache.FileStat.of(file) {
                    let dataless = usesDefaultDatalessCheck && !FileAvailability.isUbiquitous(rootDirectory)
                        ? stat.hasDatalessFlag : isFileDataless(file)
                    snapshotCache.recordExternalEntry(
                        SnapshotEntryCache.ExternalFileEntry(
                            fingerprint: stat.fingerprint,
                            isDataless: dataless,
                            subjectKey: subject.key,
                            isOwnedRecord: isOwnedRecord
                        ),
                        fileName: Self.relativePath(of: file, inside: folder),
                        in: folderKey
                    )
                }
            }
            return saved
        }
    }

    private static func relativePath(of file: URL, inside reactionFolder: URL) -> String {
        let folderComponents = reactionFolder.standardizedFileURL.pathComponents
        let fileComponents = file.standardizedFileURL.pathComponents
        if fileComponents.count > folderComponents.count,
           Array(fileComponents.prefix(folderComponents.count)) == folderComponents
        {
            return fileComponents.dropFirst(folderComponents.count).joined(separator: "/")
        }
        return file.lastPathComponent
    }

    func isOnRecord(_ subject: ExternalReaction.Subject, of external: ExternalReaction) -> Bool {
        if CaptureLifecycleStore(storeRootDirectory: rootDirectory)
            .hasActiveMigratedExternalRecord(external: external, subject: subject)
        {
            return true
        }
        guard let reaction = reaction(holding: external) else { return false }
        return !files(under: reaction, recording: subject, of: external).isEmpty
    }

    /// Returns all canonical subject keys currently recorded under `external` without opening
    /// dataless cloud files or duplicating keys across multi-file posts.
    func recordedSubjectKeys(of external: ExternalReaction) -> [String] {
        var keys: Set<String> = Set(
            CaptureLifecycleStore(storeRootDirectory: rootDirectory).activeExternalSubjectKeys(of: external)
        )
        guard let reaction = reaction(holding: external) else { return keys.sorted() }
        let uncached = reconcile(under: reaction, of: external)
        let folderKey = SnapshotEntryCache.ExternalFolderKey(reactionID: reaction.id, folderName: reaction.folderName)
        let (_, cached) = snapshotCache.externalEntries(for: folderKey)
        keys.reserveCapacity(keys.count + cached.count + uncached.count)
        for entry in cached.values {
            if let key = entry.subjectKey, !key.isEmpty {
                keys.insert(key)
            }
        }
        for inspection in uncached.values {
            if let key = inspection.subjectKey, !key.isEmpty {
                keys.insert(key)
            }
        }
        return keys.sorted()
    }

    @discardableResult
    func withdraw(_ external: ExternalReaction, from subject: ExternalReaction.Subject) throws -> Int {
        try withdrawDetailed(external, from: subject).removedCount
    }

    func withdrawDetailed(
        _ external: ExternalReaction, from subject: ExternalReaction.Subject
    ) throws -> (removedCount: Int, removedUUIDs: [UUID]) {
        try lock.ensureNotBeingMoved()
        return try lock.withLock {
            let lifecycle = CaptureLifecycleStore(storeRootDirectory: rootDirectory)
            let lifecycleRecords = lifecycle.allRecords()
            let queuedRemote = try lifecycle.markExternalRecordsPendingWithdrawal(
                in: lifecycleRecords, external: external, subject: subject
            )
            var removedUUIDs: [UUID] = queuedRemote.compactMap(\.itemUUID)
            var removedCount = queuedRemote.count

            guard let reaction = try reactionToWithdrawFrom(holding: external) else {
                return (removedCount, removedUUIDs)
            }
            let folder = reactions.folder(of: reaction)
            let matchedFiles = files(under: reaction, recording: subject, of: external, ownedOnly: true)
            let liveMembers = CaptureLifecycleStore.livePrimaryExternalMembers(
                in: lifecycleRecords, external: external, subject: subject
            )

            // Determine authorized withdrawal targets:
            // 1. When durable live-capture membership records exist for this subject, restrict
            //    withdrawal strictly to those registered primary occurrences (`primaryItemID`)
            //    so independent Finder duplicates carrying copied provenance/UUID are never trashed.
            // 2. For pre-lifecycle legacy records (no live members recorded yet), fall back to
            //    `ownedOnly` files while refusing to trash multiple copies sharing an identical UUID.
            let authorizedFiles: [URL]
            if !liveMembers.isEmpty {
                let authorizedItemIDs = Set(liveMembers.compactMap { $0.primaryItemID.map { PortableFileName.composed($0.rawValue) } })
                authorizedFiles = matchedFiles.filter { file in
                    let rel = Self.relativePath(of: file, inside: folder)
                    let itemID = PortableFileName.composed("\(reaction.folderName)/\(rel)")
                    return authorizedItemIDs.contains(itemID)
                }
            } else {
                var uuidCounts: [UUID: Int] = [:]
                let fileRecords: [(file: URL, uuid: UUID?)] = matchedFiles.map { file in
                    let record = StoreCodec.readRecord(of: file)
                        ?? (isFileDataless(file) ? nil : ImageMetadata.readRecord(of: file))
                    if let uuid = record?.itemUUID {
                        uuidCounts[uuid, default: 0] += 1
                    }
                    return (file, record?.itemUUID)
                }
                authorizedFiles = fileRecords.compactMap { entry in
                    // If two files share the exact same itemUUID (e.g. Finder Duplicate / cp),
                    // do not guess which is the user's independent copy.
                    if let uuid = entry.uuid, (uuidCounts[uuid] ?? 0) > 1 {
                        return nil
                    }
                    return entry.file
                }
            }

            var removedNames: [String] = []
            removedNames.reserveCapacity(authorizedFiles.count)
            for file in authorizedFiles {
                if let uuid = StoreCodec.readRecord(of: file)?.itemUUID {
                    removedUUIDs.append(uuid)
                }
                _ = try moveToTrash(file)
                removedNames.append(Self.relativePath(of: file, inside: folder))
            }
            if !liveMembers.isEmpty {
                try lifecycle.markWithdrawnLocal(liveMembers)
            }
            if !removedNames.isEmpty {
                let folderKey = SnapshotEntryCache.ExternalFolderKey(
                    reactionID: reaction.id,
                    folderName: reaction.folderName
                )
                snapshotCache.removeExternalEntries(fileNames: removedNames, in: folderKey)
            }
            removedCount += authorizedFiles.count
            return (removedCount, removedUUIDs)
        }
    }

    func files(
        under reaction: Reaction,
        recording subject: ExternalReaction.Subject,
        of external: ExternalReaction,
        ownedOnly: Bool = false
    ) -> [URL] {
        let folder = reactions.folder(of: reaction)
        let uncached = reconcile(under: reaction, of: external)
        let cachedNames = matchingFileNames(in: reaction, subject: subject, external: external, ownedOnly: ownedOnly)
        return (cachedNames + uncached.compactMap { name, entry in
            guard let key = entry.subjectKey, external.matchesSubjectKey(key, subject.key) else { return nil }
            guard !ownedOnly || entry.isOwnedRecord else { return nil }
            return name
        }).map { relativePath in
            relativePath.split(separator: "/").reduce(folder) { $0.appending(path: String($1)) }
        }
    }

    func matchingFileNames(
        in reaction: Reaction, subject: ExternalReaction.Subject, external: ExternalReaction, ownedOnly: Bool = false
    ) -> [String] {
        snapshotCache.matchingExternalFileNames(
            in: .init(reactionID: reaction.id, folderName: reaction.folderName),
            subjectKey: subject.key, external: external, ownedOnly: ownedOnly
        )
    }

    struct FileInspection: Equatable {
        let subjectKey: String?
        let isOwnedRecord: Bool
    }

    /// Returns matching information for files that could not be fingerprinted and cannot be cached.
    func reconcile(under reaction: Reaction, of external: ExternalReaction) -> [String: FileInspection] {
        let folder = reactions.folder(of: reaction)
        let folderKey = SnapshotEntryCache.ExternalFolderKey(reactionID: reaction.id, folderName: reaction.folderName)
        while true {
            let (revision, cached) = snapshotCache.externalEntries(for: folderKey)
            let changes = scan(folder: folder, reaction: reaction, external: external, cached: cached)
            if snapshotCache.reconcileExternalEntries(
                for: folderKey, updates: changes.updates, removals: changes.removals, from: revision
            ) {
                return changes.uncached
            }
        }
    }

    private func scan(
        folder: URL, reaction: Reaction, external: ExternalReaction,
        cached: [String: SnapshotEntryCache.ExternalFileEntry]
    ) -> (updates: [String: SnapshotEntryCache.ExternalFileEntry], removals: [String], uncached: [String: FileInspection]) {
        var seen: Set<String> = []
        seen.reserveCapacity(cached.count)
        var updates: [String: SnapshotEntryCache.ExternalFileEntry] = [:]
        var uncached: [String: FileInspection] = [:]

        func inspect(
            _ name: String, stat: SnapshotEntryCache.FileStat?, file: @autoclosure () -> URL,
            useStatDataless: Bool
        ) {
            if let stat {
                let dataless = useStatDataless ? stat.hasDatalessFlag : (stat.hasDatalessFlag || isFileDataless(file()))
                seen.insert(name)
                if let existing = cached[name], existing.fingerprint == stat.fingerprint,
                   existing.isDataless == dataless { return }
                let found = inspectFile(file(), isDataless: dataless, for: external)
                updates[name] = .init(
                    fingerprint: stat.fingerprint, isDataless: dataless,
                    subjectKey: found.subjectKey, isOwnedRecord: found.isOwnedRecord
                )
            } else {
                let url = file()
                uncached[name] = inspectFile(url, isDataless: isFileDataless(url), for: external)
            }
        }

        if reaction.readsRecursively {
            let walked = DirectoryWalker.walk(
                rootDirectory: folder,
                bindingID: nil,
                options: DirectoryWalker.Options(maxDepth: DirectoryWalker.defaultMaxDepth, filesOnly: false),
                isFileDataless: usesDefaultDatalessCheck ? nil : isFileDataless
            )
            guard walked.isComplete || walked.coverageStatus == .truncated else {
                return ([:], [], [:])
            }
            for entry in walked.entries {
                let key = entry.relativeComponents.joined(separator: "/")
                inspect(key, stat: entry.stat, file: entry.url, useStatDataless: usesDefaultDatalessCheck)
            }
            return (updates, cached.keys.filter { !seen.contains($0) }, uncached)
        }

        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        if !FileAvailability.isUbiquitous(rootDirectory) {
            do {
                try FileManager.default.forEachVisibleEntry(in: folder) { name, info in
                    inspect(name, stat: .from(info), file: folder.appending(path: name), useStatDataless: usesDefaultDatalessCheck)
                }
            } catch {
                // What was known of a folder that cannot be read now is kept, not forgotten.
                return ([:], [], [:])
            }
            return (updates, cached.keys.filter { !seen.contains($0) }, uncached)
        }
        #endif
        for file in items.itemFiles(of: reaction) {
            inspect(Self.relativePath(of: file, inside: folder), stat: SnapshotEntryCache.FileStat.of(file), file: file, useStatDataless: false)
        }
        return (updates, cached.keys.filter { !seen.contains($0) }, uncached)
    }

    private func inspectFile(_ file: URL, isDataless: Bool, for external: ExternalReaction) -> FileInspection {
        let record = StoreCodec.readRecord(of: file) ?? (isDataless ? nil : ImageMetadata.readRecord(of: file))
        let linkContents = (!isDataless && LinkFile.isLink(filenameExtension: file.pathExtension))
            ? LinkFile.read(from: file)
            : nil
        let recordedExternal = record?.provenance.externalReaction ?? linkContents?.provenance?.externalReaction
        let recordedMethod = record?.provenance.method ?? linkContents?.provenance?.method
        // Imported historical records participate in deduplication (`subjectKey`) without granting
        // live un-like withdrawal authority (`isOwnedRecord` requires live external-reaction provenance).
        let isMatchingExternal = recordedExternal == external.rawValue
        let isOwned = isMatchingExternal && recordedMethod != .archiveImport

        if let link = linkContents?.url, let found = external.subject(at: link) {
            return FileInspection(subjectKey: found.key, isOwnedRecord: isOwned)
        }
        guard isMatchingExternal else { return FileInspection(subjectKey: nil, isOwnedRecord: false) }
        let candidates: [URL] = [
            record?.linkURL,
            record?.provenance.pageURL,
            record?.provenance.sourceURL,
            linkContents?.provenance?.pageURL,
            linkContents?.provenance?.sourceURL,
        ].compactMap { $0 }
        for candidate in candidates {
            if let found = external.subject(at: candidate) {
                return FileInspection(subjectKey: found.key, isOwnedRecord: isOwned)
            }
        }
        return FileInspection(subjectKey: nil, isOwnedRecord: false)
    }
}
