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

    func makeReaction(holding external: ExternalReaction) throws -> Reaction {
        try lock.ensureNotBeingMoved()
        let fileManager = FileManager.default
        try VerifiedPath.ensureDirectory(rootDirectory, create: true)
        return try lock.withLock {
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
        date: Date = Date()
    ) throws -> [Item] {
        try lock.ensureNotBeingMoved()
        try VerifiedPath.ensureDirectory(rootDirectory, create: true)
        return try lock.withLock {
            let reaction = try reaction(holding: external) ?? makeReaction(holding: external)
            guard files(under: reaction, recording: subject, of: external).isEmpty else { return [] }
            return try saveCaptures(
                of: external,
                in: reaction,
                givenTo: subject,
                title: title,
                pageURL: pageURL,
                pageTitle: pageTitle,
                copies: copies,
                application: application,
                method: method,
                date: date
            )
        }
    }

    /// Saves an external reaction entry into an already-ensured `reaction` folder while
    /// maintaining `knownKeys` in `O(1)` per entry during batch archive imports.
    func recordInBatch(
        _ external: ExternalReaction,
        in reaction: Reaction,
        knownKeys: inout Set<String>,
        givenTo subject: ExternalReaction.Subject,
        title: String? = nil,
        copies: [ExternalReaction.Copy] = [],
        method: Provenance.Method = .archiveImport,
        date: Date = Date()
    ) throws -> [Item] {
        let alreadyPresent = knownKeys.contains(subject.key)
            || (external.site == .bluesky && knownKeys.contains { external.matchesSubjectKey($0, subject.key) })
        guard !alreadyPresent else { return [] }
        let saved = try saveCaptures(
            of: external,
            in: reaction,
            givenTo: subject,
            title: title,
            pageURL: nil,
            pageTitle: nil,
            copies: copies,
            application: nil,
            method: method,
            date: date
        )
        knownKeys.insert(subject.key)
        return saved
    }

    func subjectKeys(in reaction: Reaction, of external: ExternalReaction) -> Set<String> {
        let reconciled = reconcileEntries(under: reaction, of: external)
        var keys = Set<String>()
        keys.reserveCapacity(reconciled.count)
        for entry in reconciled.values {
            if let key = entry.subjectKey {
                keys.insert(key)
            }
        }
        return keys
    }

    private func saveCaptures(
        of external: ExternalReaction,
        in reaction: Reaction,
        givenTo subject: ExternalReaction.Subject,
        title: String?,
        pageURL: URL?,
        pageTitle: String?,
        copies: [ExternalReaction.Copy],
        application: SourceApplication?,
        method: Provenance.Method,
        date: Date
    ) throws -> [Item] {
        let captures = copies.isEmpty
            ? [Capture(content: .link(subject.address), title: title, pageURL: pageURL, pageTitle: pageTitle)]
            : copies.map { $0.capture(of: subject, titled: title) }
        var saved: [Item] = []
        let folderKey = SnapshotEntryCache.ExternalFolderKey(reactionID: reaction.id, folderName: reaction.folderName)
        do {
            for capture in captures {
                let item = try items.save(
                    capture,
                    reaction: reaction,
                    verifiedReaction: reaction,
                    method: method,
                    externalReaction: external,
                    application: application,
                    date: date
                )
                saved.append(item)
                let savedURL = items.fileURL(of: item)
                if let stat = SnapshotEntryCache.FileStat.of(savedURL) {
                    let dataless = usesDefaultDatalessCheck ? stat.hasDatalessFlag : isFileDataless(savedURL)
                    snapshotCache.recordExternalEntry(
                        SnapshotEntryCache.ExternalFileEntry(
                            fingerprint: stat.fingerprint,
                            isDataless: dataless,
                            subjectKey: subject.key
                        ),
                        fileName: savedURL.lastPathComponent,
                        in: folderKey
                    )
                }
            }
            return saved
        } catch {
            for partial in saved {
                try? FileManager.default.removeItem(at: items.fileURL(of: partial))
            }
            throw error
        }
    }

    func isOnRecord(_ subject: ExternalReaction.Subject, of external: ExternalReaction) -> Bool {
        guard let reaction = reaction(holding: external) else { return false }
        return !files(under: reaction, recording: subject, of: external).isEmpty
    }

    @discardableResult
    func withdraw(_ external: ExternalReaction, from subject: ExternalReaction.Subject) throws -> Int {
        try lock.ensureNotBeingMoved()
        return try lock.withLock {
            guard let reaction = reaction(holding: external) else { return 0 }
            let matchedFiles = files(under: reaction, recording: subject, of: external)
            var removedNames: [String] = []
            removedNames.reserveCapacity(matchedFiles.count)
            for file in matchedFiles {
                _ = try moveToTrash(file)
                removedNames.append(file.lastPathComponent)
            }
            if !removedNames.isEmpty {
                let folderKey = SnapshotEntryCache.ExternalFolderKey(
                    reactionID: reaction.id,
                    folderName: reaction.folderName
                )
                snapshotCache.removeExternalEntries(fileNames: removedNames, in: folderKey)
            }
            return matchedFiles.count
        }
    }

    func files(under reaction: Reaction, recording subject: ExternalReaction.Subject, of external: ExternalReaction) -> [URL] {
        let folder = reactions.folder(of: reaction)
        let folderKey = SnapshotEntryCache.ExternalFolderKey(reactionID: reaction.id, folderName: reaction.folderName)
        let (revision, cached) = snapshotCache.externalEntries(for: folderKey)

        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        if !FileAvailability.isUbiquitous(rootDirectory) {
            let folderPath = folder.path(percentEncoded: false)
            guard (try? VerifiedPath.ensureDirectory(folder)) != nil,
                  let names = try? FileManager.default.contentsOfDirectory(atPath: folderPath)
            else { return [] }
            let prefix = folderPath.hasSuffix("/") ? folderPath : "\(folderPath)/"
            var updated: [String: SnapshotEntryCache.ExternalFileEntry] = [:]
            updated.reserveCapacity(names.count)
            var didChange = false

            for name in names {
                guard !name.hasPrefix("."), VerifiedPath.isComponent(name) else { continue }
                let fullPath = prefix + name
                guard let fileStat = SnapshotEntryCache.FileStat.of(path: fullPath), !fileStat.isHidden else {
                    continue
                }
                let fileURLIfNeeded: URL?
                let isDataless: Bool
                if usesDefaultDatalessCheck {
                    fileURLIfNeeded = nil
                    isDataless = fileStat.hasDatalessFlag
                } else {
                    let url = folder.appending(path: name, directoryHint: fileStat.isDirectory ? .isDirectory : .notDirectory)
                    fileURLIfNeeded = url
                    isDataless = isFileDataless(url)
                }

                if let existing = cached[name],
                   existing.fingerprint == fileStat.fingerprint,
                   existing.isDataless == isDataless
                {
                    updated[name] = existing
                    continue
                }

                didChange = true
                let fileURL = fileURLIfNeeded
                    ?? folder.appending(path: name, directoryHint: fileStat.isDirectory ? .isDirectory : .notDirectory)
                let key = subjectKey(of: fileURL, isDataless: isDataless, for: external)
                updated[name] = SnapshotEntryCache.ExternalFileEntry(
                    fingerprint: fileStat.fingerprint,
                    isDataless: isDataless,
                    subjectKey: key
                )
            }
            if updated.count != cached.count { didChange = true }
            let matchedNames = snapshotCache.replaceExternalEntries(
                for: folderKey,
                with: updated,
                from: revision,
                changed: didChange,
                matching: subject.key,
                external: external
            )
            return matchedNames.map { folder.appending(path: $0) }
        }
        #endif

        // Ubiquitous (iCloud Drive) and Windows path: use FileFingerprint caching where available.
        let fileURLs = items.itemFiles(of: reaction)
        var updated: [String: SnapshotEntryCache.ExternalFileEntry] = [:]
        updated.reserveCapacity(fileURLs.count)
        var matched: [URL] = []
        var didChange = false

        for file in fileURLs {
            let name = file.lastPathComponent
            let dataless = isFileDataless(file)
            if let fingerprint = SnapshotEntryCache.FileFingerprint.of(file) {
                if let existing = cached[name],
                   existing.fingerprint == fingerprint,
                   existing.isDataless == dataless
                {
                    updated[name] = existing
                    if let key = existing.subjectKey, external.matchesSubjectKey(key, subject.key) {
                        matched.append(file)
                    }
                    continue
                }
                didChange = true
                let key = subjectKey(of: file, isDataless: dataless, for: external)
                updated[name] = SnapshotEntryCache.ExternalFileEntry(
                    fingerprint: fingerprint,
                    isDataless: dataless,
                    subjectKey: key
                )
                if let key, external.matchesSubjectKey(key, subject.key) {
                    matched.append(file)
                }
            } else if let key = subjectKey(of: file, isDataless: dataless, for: external),
                      external.matchesSubjectKey(key, subject.key)
            {
                matched.append(file)
            }
        }
        if !updated.isEmpty || !cached.isEmpty {
            if updated.count != cached.count { didChange = true }
            _ = snapshotCache.replaceExternalEntries(
                for: folderKey,
                with: updated,
                from: revision,
                changed: didChange
            )
        }
        return matched
    }

    private func reconcileEntries(
        under reaction: Reaction,
        of external: ExternalReaction
    ) -> [String: SnapshotEntryCache.ExternalFileEntry] {
        let folder = reactions.folder(of: reaction)
        let folderKey = SnapshotEntryCache.ExternalFolderKey(reactionID: reaction.id, folderName: reaction.folderName)
        let (revision, cached) = snapshotCache.externalEntries(for: folderKey)

        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        if !FileAvailability.isUbiquitous(rootDirectory) {
            let folderPath = folder.path(percentEncoded: false)
            guard (try? VerifiedPath.ensureDirectory(folder)) != nil,
                  let names = try? FileManager.default.contentsOfDirectory(atPath: folderPath)
            else { return [:] }
            let prefix = folderPath.hasSuffix("/") ? folderPath : "\(folderPath)/"
            var updated: [String: SnapshotEntryCache.ExternalFileEntry] = [:]
            updated.reserveCapacity(names.count)
            var didChange = false

            for name in names {
                guard !name.hasPrefix("."), VerifiedPath.isComponent(name) else { continue }
                let fullPath = prefix + name
                guard let fileStat = SnapshotEntryCache.FileStat.of(path: fullPath), !fileStat.isHidden else {
                    continue
                }
                let fileURLIfNeeded: URL?
                let isDataless: Bool
                if usesDefaultDatalessCheck {
                    fileURLIfNeeded = nil
                    isDataless = fileStat.hasDatalessFlag
                } else {
                    let url = folder.appending(path: name, directoryHint: fileStat.isDirectory ? .isDirectory : .notDirectory)
                    fileURLIfNeeded = url
                    isDataless = isFileDataless(url)
                }

                if let existing = cached[name],
                   existing.fingerprint == fileStat.fingerprint,
                   existing.isDataless == isDataless
                {
                    updated[name] = existing
                    continue
                }
                didChange = true
                let fileURL = fileURLIfNeeded
                    ?? folder.appending(path: name, directoryHint: fileStat.isDirectory ? .isDirectory : .notDirectory)
                let key = subjectKey(of: fileURL, isDataless: isDataless, for: external)
                updated[name] = SnapshotEntryCache.ExternalFileEntry(
                    fingerprint: fileStat.fingerprint,
                    isDataless: isDataless,
                    subjectKey: key
                )
            }
            if updated.count != cached.count { didChange = true }
            _ = snapshotCache.replaceExternalEntries(
                for: folderKey,
                with: updated,
                from: revision,
                changed: didChange
            )
            return updated
        }
        #endif

        var result: [String: SnapshotEntryCache.ExternalFileEntry] = [:]
        let placeholderFingerprint = SnapshotEntryCache.FileFingerprint(deviceID: 0, inode: 0, fileSize: 0, mtimeNs: 0, ctimeNs: 0)
        for file in items.itemFiles(of: reaction) {
            let dataless = isFileDataless(file)
            let fingerprint = SnapshotEntryCache.FileFingerprint.of(file)
            let name = file.lastPathComponent
            if let fingerprint, let existing = cached[name],
               existing.fingerprint == fingerprint, existing.isDataless == dataless
            {
                result[name] = existing
                continue
            }
            let key = subjectKey(of: file, isDataless: dataless, for: external)
            result[name] = SnapshotEntryCache.ExternalFileEntry(
                fingerprint: fingerprint ?? placeholderFingerprint,
                isDataless: dataless,
                subjectKey: key
            )
        }
        return result
    }

    private func subjectKey(of file: URL, isDataless: Bool, for external: ExternalReaction) -> String? {
        if !isDataless, let link = LinkFile.url(in: file), let found = external.subject(at: link) {
            return found.key
        }
        let record = StoreCodec.readRecord(of: file) ?? (isDataless ? nil : ImageMetadata.readRecord(of: file))
        guard let record,
              record.provenance.externalReaction == external.rawValue
        else { return nil }
        for candidate in [record.linkURL, record.provenance.pageURL, record.provenance.sourceURL].compactMap({ $0 }) {
            if let found = external.subject(at: candidate) {
                return found.key
            }
        }
        return nil
    }
}
