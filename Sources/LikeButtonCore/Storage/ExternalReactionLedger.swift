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

    init(
        rootDirectory: URL,
        lock: StoreLock,
        reactions: ReactionRepository,
        items: ItemRepository,
        moveToTrash: @escaping @Sendable (URL) throws -> URL?,
        isFileDataless: @escaping @Sendable (URL) -> Bool = FileAvailability.isDataless
    ) {
        self.rootDirectory = rootDirectory
        self.lock = lock
        self.reactions = reactions
        self.items = items
        self.moveToTrash = moveToTrash
        self.isFileDataless = isFileDataless
    }

    func reaction(holding external: ExternalReaction) -> Reaction? {
        reactions.reactions().first { $0.externalIdentifier == external.rawValue }
    }

    func makeReaction(holding external: ExternalReaction) throws -> Reaction {
        try lock.ensureNotBeingMoved()
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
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
                    try fileManager.createDirectory(at: made, withIntermediateDirectories: true)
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
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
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
        var keys = Set<String>()
        for file in items.itemFiles(of: reaction) {
            if let key = subjectKey(of: file, for: external) {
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
        do {
            for capture in captures {
                saved.append(try items.save(
                    capture,
                    reaction: reaction,
                    verifiedReaction: reaction,
                    method: method,
                    externalReaction: external,
                    application: application,
                    date: date
                ))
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
            for file in matchedFiles {
                _ = try moveToTrash(file)
            }
            return matchedFiles.count
        }
    }

    func files(under reaction: Reaction, recording subject: ExternalReaction.Subject, of external: ExternalReaction) -> [URL] {
        items.itemFiles(of: reaction).filter { file in
            guard let key = subjectKey(of: file, for: external) else { return false }
            return external.matchesSubjectKey(key, subject.key)
        }
    }

    private func subjectKey(of file: URL, for external: ExternalReaction) -> String? {
        if !isFileDataless(file), let link = LinkFile.url(in: file), let found = external.subject(at: link) {
            return found.key
        }
        guard let record = StoreCodec.readRecord(of: file),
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
