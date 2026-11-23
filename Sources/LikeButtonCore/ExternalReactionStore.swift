import Foundation

extension ItemStore {
    /// The reaction an external reaction is filed under, or nil while the store has none.
    public func reaction(holding external: ExternalReaction) -> Reaction? {
        reactions().first { $0.externalIdentifier == external.rawValue }
    }

    /// Makes the reaction an external reaction is filed under and returns it, or the one
    /// another process made meanwhile.
    ///
    /// The folder is made whole under `.incoming`, its record in it, and then moved into
    /// the root in one step, so no reader ever takes it for a reaction of the button. A
    /// browser starts a host for each request and two likes may come together, so one
    /// process at a time does this, as for making a store ready.
    func makeReaction(holding external: ExternalReaction) throws -> Reaction {
        try ensureNotBeingMoved()
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        return try withPreparationLock {
            let current = reactions()
            if let existing = current.first(where: { $0.externalIdentifier == external.rawValue }) { return existing }
            var identifier = external.rawValue
            var number = 2
            while current.contains(where: { $0.id == identifier }) {
                identifier = "\(external.rawValue)-\(number)"
                number += 1
            }
            return try withStagingDirectory { staging in
                // A title a person already gave a folder is left to that folder.
                for number in 1...100 {
                    let title = number == 1 ? external.title : "\(external.title) \(number)"
                    guard !current.contains(where: { Reaction.isSameTitle($0.title, title) }) else { continue }
                    let reaction = Reaction(
                        id: identifier, emoji: external.emoji, title: title, icon: external.icon,
                        externalIdentifier: external.rawValue
                    )
                    let made = staging.appending(path: reaction.folderName, directoryHint: .isDirectory)
                    try fileManager.createDirectory(at: made, withIntermediateDirectories: true)
                    try writeRecord(of: reaction, in: made)
                    do {
                        try fileManager.renameWithoutReplacing(made, to: folder(of: reaction))
                        return reaction
                    } catch let error as POSIXError where error.code == .EEXIST {
                        try? fileManager.removeItem(at: made)
                        // A process that went on without the lock may have made it meanwhile:
                        // that folder is the one, and a second would be a reaction of the button.
                        if let existing = self.reaction(holding: external) { return existing }
                    }
                }
                throw StoreError.nameTaken(external.title)
            }
        }
    }

    /// Records that an external reaction was given, and returns the new items: none when
    /// the record already holds that subject, which is left as it is.
    ///
    /// The record is the copies of the subject that were had, each an item titled as the
    /// subject is, whose page is the subject's own, by which the record is found again.
    /// Without a copy it is a link to the subject, with the page it was given on.
    @discardableResult
    public func record(
        _ external: ExternalReaction,
        givenTo subject: ExternalReaction.Subject,
        title: String? = nil,
        pageURL: URL? = nil,
        pageTitle: String? = nil,
        copies: [ExternalReaction.Copy] = [],
        application: SourceApplication? = nil,
        date: Date = Date()
    ) throws -> [Item] {
        try ensureNotBeingMoved()
        let reaction = try reaction(holding: external) ?? makeReaction(holding: external)
        guard files(under: reaction, recording: subject, of: external).isEmpty else { return [] }
        let captures = copies.isEmpty
            ? [Capture(content: .link(subject.address), title: title, pageURL: pageURL, pageTitle: pageTitle)]
            : copies.map { $0.capture(of: subject, titled: title) }
        return try captures.map { capture in
            try save(
                capture, reaction: reaction, method: .externalReaction, externalReaction: external, application: application, date: date
            )
        }
    }

    /// Whether the record of an external reaction already holds a subject.
    public func isOnRecord(_ subject: ExternalReaction.Subject, of external: ExternalReaction) -> Bool {
        guard let reaction = reaction(holding: external) else { return false }
        return !files(under: reaction, recording: subject, of: external).isEmpty
    }

    /// Withdraws the record of an external reaction that was taken back: moves every
    /// record of its subject, among those filed under the external reaction, to the
    /// Trash. One moved to another reaction since is a save of the person's own and
    /// stays. Returns how many were moved.
    @discardableResult
    public func withdraw(_ external: ExternalReaction, from subject: ExternalReaction.Subject) throws -> Int {
        try ensureNotBeingMoved()
        guard let reaction = reaction(holding: external) else { return 0 }
        let files = files(under: reaction, recording: subject, of: external)
        for file in files {
            _ = try moveToTrash(file)
        }
        return files.count
    }

    /// The files in a reaction's folder that are the record of a subject: the link files
    /// that link to it, in whatever form each writes its address, and the copies this
    /// external reaction recorded of it, whose page is the subject's.
    func files(under reaction: Reaction, recording subject: ExternalReaction.Subject, of external: ExternalReaction) -> [URL] {
        itemFiles(of: reaction).filter { file in
            if let link = LinkFile.url(in: file) { return external.subject(at: link)?.key == subject.key }
            guard let record = ExtendedAttribute.value(Self.recordAttributeName, of: file)
                      .flatMap({ try? Self.decoder.decode(Record.self, from: $0) }),
                  record.provenance.externalReaction == external.rawValue,
                  let page = record.provenance.pageURL
            else { return false }
            return external.subject(at: page)?.key == subject.key
        }
    }
}
