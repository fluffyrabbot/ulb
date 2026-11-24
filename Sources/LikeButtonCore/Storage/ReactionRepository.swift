import Foundation

/// Manages reaction folders, `.reaction.json` records, `.reaction-order`, and `.reaction.png` artwork.
package struct ReactionRepository: Sendable {
    static let reactionRecordFileName = ".reaction.json"
    static let reactionOrderFileName = ".reaction-order"
    static let reactionImageFileName = ".reaction.png"
    static let reactionRecordVersion = 1

    let rootDirectory: URL
    let lock: StoreLock
    let moveToTrash: @Sendable (URL) throws -> URL?

    var reactionOrderFile: URL { rootDirectory.appending(path: Self.reactionOrderFileName) }

    init(rootDirectory: URL, lock: StoreLock, moveToTrash: @escaping @Sendable (URL) throws -> URL?) {
        self.rootDirectory = rootDirectory
        self.lock = lock
        self.moveToTrash = moveToTrash
    }

    func folder(of reaction: Reaction) -> URL {
        rootDirectory.appending(path: reaction.folderName, directoryHint: .isDirectory)
    }

    func imageFile(of reaction: Reaction) -> URL {
        folder(of: reaction).appending(path: Self.reactionImageFileName)
    }

    func reactionRecordFile(in folder: URL) -> URL {
        folder.appending(path: Self.reactionRecordFileName)
    }

    func reactionRecord(of folder: URL) -> StoreCodec.ReactionRecord? {
        (try? Data(contentsOf: reactionRecordFile(in: folder)))
            .flatMap { try? StoreCodec.decoder.decode(StoreCodec.ReactionRecord.self, from: $0) }
    }

    func reactionFolders() -> [URL] {
        FileManager.default.visibleDirectoryEntries(of: rootDirectory)
            .filter { !$0.url.lastPathComponent.hasPrefix(".") && $0.isDirectory && !$0.isPackage }
            .map(\.url)
            .sorted { Self.isOrderedBefore($0.lastPathComponent, $1.lastPathComponent) }
    }

    static func isOrderedBefore(_ one: String, _ other: String) -> Bool {
        let byForm = PortableFileName.composed(one).compare(PortableFileName.composed(other), options: [.literal])
        if byForm != .orderedSame { return byForm == .orderedAscending }
        return Array(one.unicodeScalars).lexicographicallyPrecedes(Array(other.unicodeScalars)) { $0.value < $1.value }
    }

    func reactions() -> [Reaction] {
        reactionsWithRecordStatus().reactions
    }

    private func reactionsWithRecordStatus() -> (reactions: [Reaction], allRecorded: Bool) {
        let folders = reactionFolders()
        var used = Set<ReactionID>()
        let records: [StoreCodec.ReactionRecord?] = folders.map { folder in
            guard let record = reactionRecord(of: folder), !record.id.isEmpty, !used.contains(record.id) else { return nil }
            used.insert(record.id)
            return record
        }
        var reactions: [Reaction] = []
        reactions.reserveCapacity(folders.count)
        for (folder, record) in zip(folders, records) {
            let name = folder.lastPathComponent
            let (emoji, title) = Reaction.parse(folderName: name)
            let identifier = record?.id ?? UniqueNameAllocator.reactionIdentifier(title: title, used: &used)
            reactions.append(Reaction(
                id: identifier,
                emoji: emoji,
                title: title,
                icon: record?.icon ?? ReactionIcon.suggestion(emoji: emoji, title: title),
                hasImage: FileManager.default.fileExists(atPath: folder.appending(path: Self.reactionImageFileName).path(percentEncoded: false)),
                folderName: name,
                externalIdentifier: record?.external
            ))
        }
        return (Self.ordered(reactions, by: reactionOrder()), records.allSatisfy { $0 != nil })
    }

    func reactionOrder() -> [ReactionID] {
        guard let text = try? String(contentsOf: reactionOrderFile, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map(ReactionID.init(rawValue:))
    }

    static func ordered(_ reactions: [Reaction], by order: [ReactionID]) -> [Reaction] {
        let position = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return reactions.enumerated().sorted { left, right in
            let leftPosition = position[left.element.id] ?? Int.max
            let rightPosition = position[right.element.id] ?? Int.max
            return leftPosition != rightPosition ? leftPosition < rightPosition : left.offset < right.offset
        }.map(\.element)
    }

    func writeRecord(of reaction: Reaction) throws {
        try writeRecord(of: reaction, in: folder(of: reaction))
    }

    func writeRecord(of reaction: Reaction, in folder: URL) throws {
        let record = StoreCodec.ReactionRecord(
            version: Self.reactionRecordVersion,
            id: reaction.id,
            icon: reaction.icon,
            external: reaction.externalIdentifier
        )
        try StoreCodec.encoder.encode(record).write(to: reactionRecordFile(in: folder), options: .atomic)
    }

    func writeReactionOrder(_ identifiers: [ReactionID]) throws {
        try Data(identifiers.map { "\($0.rawValue)\n" }.joined().utf8).write(to: reactionOrderFile, options: .atomic)
    }

    @discardableResult
    func prepareReactions() throws -> [Reaction] {
        if let reactions = reactionsIfPrepared() { return reactions }
        try lock.ensureNotBeingMoved()
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        return try lock.withLock {
            try reactionsIfPrepared() ?? makeReactionsReady()
        }
    }

    func reactionsIfPrepared() -> [Reaction]? {
        guard FileManager.default.fileExists(atPath: reactionOrderFile.path(percentEncoded: false)) else { return nil }
        let (reactions, allRecorded) = reactionsWithRecordStatus()
        guard !reactions.isEmpty, allRecorded else { return nil }
        return reactions
    }

    func makeReactionsReady() throws -> [Reaction] {
        let fileManager = FileManager.default
        let folders = reactionFolders()
        if folders.isEmpty {
            for reaction in Reaction.standard {
                try fileManager.createDirectory(at: folder(of: reaction), withIntermediateDirectories: true)
                try writeRecord(of: reaction)
            }
            try writeReactionOrder(Reaction.standard.map(\.id))
        }
        var reactions = reactions()
        for reaction in reactions where reactionRecord(of: folder(of: reaction))?.id != reaction.id {
            try writeRecord(of: reaction)
        }
        if !FileManager.default.fileExists(atPath: reactionOrderFile.path(percentEncoded: false)) {
            let standard = Reaction.standard.map(\.id).filter { identifier in reactions.contains { $0.id == identifier } }
            try writeReactionOrder(standard + reactions.map(\.id).filter { !standard.contains($0) })
            reactions = self.reactions()
        }
        return reactions
    }

    static func renameFolder(_ folder: URL, to name: String) throws {
        let fileManager = FileManager.default
        let destination = folder.deletingLastPathComponent().appending(path: name, directoryHint: .isDirectory)
        do {
            try fileManager.renameWithoutReplacing(folder, to: destination)
        } catch let error as POSIXError where error.code == .EEXIST {
            guard fileManager.isSameFile(folder, destination) else { throw StoreError.nameTaken(name) }
            try fileManager.moveItem(at: folder, to: destination)
        }
    }

    func currentReaction(_ identifier: ReactionID, among reactions: [Reaction]) throws -> Reaction {
        guard let reaction = reactions.first(where: { $0.id == identifier }) else { throw StoreError.unknownReaction(identifier) }
        return reaction
    }

    @discardableResult
    func addReaction(emoji: String?, title: String, icon: ReactionIcon) throws -> Reaction {
        try lock.ensureNotBeingMoved()
        return try lock.withLock {
            let current = reactions()
            if let problem = ReactionProblem.of(emoji: emoji, title: title, among: current) { throw problem }
            var used = Set(current.map(\.id))
            let trimmed = title.trimmingCharacters(in: .whitespaces)
            let reaction = Reaction(
                id: UniqueNameAllocator.reactionIdentifier(title: trimmed, used: &used),
                emoji: emoji,
                title: trimmed,
                icon: icon
            )
            let createdFolder = folder(of: reaction)
            do {
                try FileManager.default.createDirectory(at: createdFolder, withIntermediateDirectories: false)
            } catch CocoaError.fileWriteFileExists {
                throw StoreError.nameTaken(reaction.folderName)
            }
            do {
                try writeRecord(of: reaction)
                try writeReactionOrder(current.map(\.id) + [reaction.id])
            } catch {
                try? FileManager.default.removeItem(at: createdFolder)
                throw error
            }
            return reaction
        }
    }

    @discardableResult
    func updateReaction(_ edited: Reaction) throws -> Reaction {
        try lock.ensureNotBeingMoved()
        return try lock.withLock {
            let current = reactions()
            let existing = try currentReaction(edited.id, among: current)
            if let problem = ReactionProblem.of(emoji: edited.emoji, title: edited.title, among: current, excluding: edited.id) {
                throw problem
            }
            let title = edited.title.trimmingCharacters(in: .whitespaces)
            var updated = Reaction(
                id: existing.id, emoji: edited.emoji, title: title, icon: edited.icon,
                hasImage: existing.hasImage, folderName: existing.folderName, externalIdentifier: existing.externalIdentifier
            )
            let name = Reaction.folderName(emoji: edited.emoji, title: title)
            if name != existing.folderName {
                try Self.renameFolder(folder(of: existing), to: name)
                updated.folderName = name
            }
            try writeRecord(of: updated)
            return updated
        }
    }

    func setImage(_ data: Data?, of identifier: ReactionID) throws {
        try lock.ensureNotBeingMoved()
        try lock.withLock {
            let reaction = try currentReaction(identifier, among: reactions())
            let file = imageFile(of: reaction)
            if let data {
                try data.write(to: file, options: .atomic)
            } else if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: file)
            }
        }
    }

    func reorderReactions(_ identifiers: [ReactionID]) throws {
        try lock.ensureNotBeingMoved()
        try lock.withLock {
            let current = reactions().map(\.id)
            let listed = identifiers.filter(current.contains)
            try writeReactionOrder(listed + current.filter { !listed.contains($0) })
        }
    }

    func removeReaction(
        _ identifier: ReactionID,
        movingItemsTo destination: ReactionID? = nil,
        relocateItems: (_ from: Reaction, _ to: Reaction) throws -> Void
    ) throws {
        try lock.ensureNotBeingMoved()
        try lock.withLock {
            let current = reactions()
            let reaction = try currentReaction(identifier, among: current)
            guard reaction.isExternal || current.filter({ !$0.isExternal }).count > 1 else { throw StoreError.lastReaction }
            if let destination {
                guard destination != identifier else { throw StoreError.unknownReaction(destination) }
                let target = try currentReaction(destination, among: current)
                try relocateItems(reaction, target)
            }
            _ = try moveToTrash(folder(of: reaction))
            try writeReactionOrder(current.map(\.id).filter { $0 != identifier })
        }
    }

    func apply(_ set: ReactionSet, itemCount: (Reaction) -> Int) throws -> ReactionSetChange {
        try lock.ensureNotBeingMoved()
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        return try lock.withLock {
            try prepareReactions()
            let change = ReactionSetChange(applying: set, to: reactions(), itemCount: itemCount)
            guard !change.isEmpty else { return change }
            for entry in change.added {
                do {
                    try FileManager.default.createDirectory(at: folder(of: entry.reaction), withIntermediateDirectories: false)
                } catch CocoaError.fileWriteFileExists {
                    throw StoreError.nameTaken(entry.reaction.folderName)
                }
                try writeRecord(of: entry.reaction)
            }
            for reaction in change.removed {
                _ = try moveToTrash(folder(of: reaction))
            }
            try reorderReactions(change.order)
            return change
        }
    }
}
