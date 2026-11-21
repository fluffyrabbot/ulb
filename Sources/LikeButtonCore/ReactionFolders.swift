import Foundation

/// The reactions of a store, which are its folders.
///
/// Every folder in the store's root that is not hidden is a reaction. Its name gives the
/// reaction's emoji and title (see `Reaction.parse(folderName:)`); a hidden
/// `.reaction.json` in it records the reaction's identifier and icon, and for a folder
/// that holds the record of an external reaction, which one; a hidden
/// `.reaction.png` in it is the reaction's picture. Both are ordinary files, so they
/// go wherever the folder is copied or synchronised, to any platform. The hidden
/// `.reaction-order` file in the root lists identifiers in the order the button shows
/// them; folders it does not list follow, in the order of their names.
///
/// So a folder made in the Finder is a new reaction, and renaming one renames its
/// reaction. A folder with no record yet is read with an identifier made from its title,
/// the one `prepareReactions()` then records, so every process reads it the same way.
/// A folder whose record repeats another's identifier, as a copy made in the Finder
/// does, is read as having no record.
extension ItemStore {
    /// The hidden file in a reaction's folder holding its identifier and icon.
    static let reactionRecordFileName = ".reaction.json"
    /// The extended attribute on a reaction's folder where versions before the file kept
    /// the record. It is read only where there is no file, which `prepareReactions()`
    /// then writes from it. It is left on the folder, so such a version still running
    /// reads the reactions it knew.
    static let earlierReactionAttributeName = "io.github.fluffyrabbot.universal-like-button.reaction"
    static let reactionOrderFileName = ".reaction-order"
    /// The hidden folder in the root that is there while one process makes the store ready.
    static let preparationLockName = ".preparing"
    /// How long a process waits for another to finish making the store ready.
    static let preparationLockWait: TimeInterval = 5
    /// The age at which a preparation lock is taken to be left by a process that died.
    static let stalePreparationLockAge: TimeInterval = 10
    static let reactionImageFileName = ".reaction.png"
    static let reactionRecordVersion = 1

    /// What a reaction's record file holds.
    struct ReactionRecord: Codable, Equatable {
        var version: Int
        var id: String
        var icon: ReactionIcon
        /// The identifier of the external reaction the folder holds the record of; absent
        /// for a reaction of the button.
        var external: String?
    }

    var reactionOrderFile: URL { rootDirectory.appending(path: Self.reactionOrderFileName) }

    /// The folders of the root that are reactions, in the order of their names.
    func reactionFolders() -> [URL] {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: rootDirectory, includingPropertiesForKeys: Array(Self.folderResourceKeys), options: [.skipsHiddenFiles]
        )) ?? []
        return entries
            .filter { !Self.isHidden($0) }
            .filter { Self.isReactionFolder((try? $0.resourceValues(forKeys: Self.folderResourceKeys)) ?? URLResourceValues()) }
            .sorted { Self.isOrderedBefore($0.lastPathComponent, $1.lastPathComponent) }
    }

    /// The order of two folder names: by their characters in the composed Unicode form,
    /// so a store lists alike on a file system that keeps names in another form; two
    /// names that differ only in form are ordered by what they hold.
    static func isOrderedBefore(_ one: String, _ other: String) -> Bool {
        let byForm = PortableFileName.composed(one).compare(PortableFileName.composed(other), options: [.literal])
        if byForm != .orderedSame { return byForm == .orderedAscending }
        return Array(one.unicodeScalars).lexicographicallyPrecedes(Array(other.unicodeScalars)) { $0.value < $1.value }
    }

    /// The properties that say whether an entry of the root is a reaction's folder.
    /// Only Apple platforms have packages: folders their file manager shows as files.
    static var folderResourceKeys: Set<URLResourceKey> {
        #if canImport(Darwin)
        [.isDirectoryKey, .isPackageKey]
        #else
        [.isDirectoryKey]
        #endif
    }

    static func isReactionFolder(_ values: URLResourceValues) -> Bool {
        #if canImport(Darwin)
        values.isDirectory == true && values.isPackage != true
        #else
        values.isDirectory == true
        #endif
    }

    func reactionRecordFile(in folder: URL) -> URL {
        folder.appending(path: Self.reactionRecordFileName)
    }

    /// The record in a folder's file; nil when there is no file or it cannot be read as one.
    func reactionRecordInFile(of folder: URL) -> ReactionRecord? {
        (try? Data(contentsOf: reactionRecordFile(in: folder)))
            .flatMap { try? Self.decoder.decode(ReactionRecord.self, from: $0) }
    }

    /// A folder's record: the one in its file, else the one an earlier version kept on
    /// the folder itself.
    func reactionRecord(of folder: URL) -> ReactionRecord? {
        reactionRecordInFile(of: folder)
            ?? ExtendedAttribute.value(Self.earlierReactionAttributeName, of: folder)
                .flatMap { try? Self.decoder.decode(ReactionRecord.self, from: $0) }
    }

    /// The store's reactions as their folders are now, in the button's order.
    public func reactions() -> [Reaction] {
        let folders = reactionFolders()
        var used = Set<String>()
        // A record counts for the first folder, by name, that carries its identifier.
        let records: [ReactionRecord?] = folders.map { folder in
            guard let record = reactionRecord(of: folder), !record.id.isEmpty, !used.contains(record.id) else { return nil }
            used.insert(record.id)
            return record
        }
        var reactions: [Reaction] = []
        for (folder, record) in zip(folders, records) {
            let name = folder.lastPathComponent
            let (emoji, title) = Reaction.parse(folderName: name)
            let identifier = record?.id ?? Self.newIdentifier(title: title, used: &used)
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
        return Self.ordered(reactions, by: reactionOrder())
    }

    /// The identifiers the order file lists, in its order.
    func reactionOrder() -> [String] {
        guard let text = try? String(contentsOf: reactionOrderFile, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func ordered(_ reactions: [Reaction], by order: [String]) -> [Reaction] {
        let position = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return reactions.enumerated().sorted { left, right in
            let leftPosition = position[left.element.id] ?? Int.max
            let rightPosition = position[right.element.id] ?? Int.max
            return leftPosition != rightPosition ? leftPosition < rightPosition : left.offset < right.offset
        }.map(\.element)
    }

    /// The identifier a new reaction gets: a standard reaction's own for its title,
    /// else one made from the title's letters and digits, numbered when taken. It is
    /// in the composed Unicode form, so it is the same text on every platform.
    static func newIdentifier(title: String, used: inout Set<String>) -> String {
        if let standard = Reaction.standard.first(where: { Reaction.isSameTitle($0.title, title) }),
           !used.contains(standard.id) {
            used.insert(standard.id)
            return standard.id
        }
        var slug = ""
        for character in PortableFileName.composed(title).lowercased() {
            if character.isLetter || character.isNumber {
                slug.append(character)
            } else if !slug.isEmpty, slug.last != "-" {
                slug.append("-")
            }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        if slug.isEmpty { slug = "reaction" }
        var candidate = slug
        var number = 2
        while used.contains(candidate) {
            candidate = "\(slug)-\(number)"
            number += 1
        }
        used.insert(candidate)
        return candidate
    }

    func writeRecord(of reaction: Reaction) throws {
        try writeRecord(of: reaction, in: folder(of: reaction))
    }

    /// Writes a reaction's record into a folder: its own, or the one being made for it.
    func writeRecord(of reaction: Reaction, in folder: URL) throws {
        let record = ReactionRecord(
            version: Self.reactionRecordVersion, id: reaction.id, icon: reaction.icon, external: reaction.externalIdentifier
        )
        try Self.encoder.encode(record).write(to: reactionRecordFile(in: folder), options: .atomic)
    }

    func writeReactionOrder(_ identifiers: [String]) throws {
        try Data(identifiers.map { "\($0)\n" }.joined().utf8).write(to: reactionOrderFile, options: .atomic)
    }

    // MARK: - Preparing

    /// Makes the store ready to use and returns its reactions. A store with no reaction
    /// gets the standard ones. A folder named by a standard reaction's title alone, as
    /// stores before emoji were, is renamed to carry the emoji. Every reaction without a
    /// record file of its own gets one, which also moves a record an earlier version
    /// kept on the folder into the file.
    ///
    /// Several processes may do this at once: a browser starts a host for each of its
    /// requests, and the first two may both find no store. So a store is made ready by
    /// one process at a time, and the others wait and then read what it made; none
    /// reads a store half made. A store that needs nothing is only read.
    @discardableResult
    public func prepareReactions() throws -> [Reaction] {
        if let reactions = reactionsIfPrepared() { return reactions }
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        return try withPreparationLock {
            // Another process may have made the store ready while this one waited.
            try reactionsIfPrepared() ?? makeReactionsReady()
        }
    }

    /// The reactions of a store that needs nothing done to it, else nil: its order is
    /// written, which is the last step of making a store ready, it has a reaction, and
    /// every reaction's folder holds its own record.
    func reactionsIfPrepared() -> [Reaction]? {
        guard FileManager.default.fileExists(atPath: reactionOrderFile.path(percentEncoded: false)) else { return nil }
        let reactions = reactions()
        guard !reactions.isEmpty,
              reactions.allSatisfy({ reactionRecordInFile(of: folder(of: $0))?.id == $0.id })
        else { return nil }
        return reactions
    }

    /// Runs `body` while this process alone makes the store ready. The lock is a hidden
    /// folder in the root, which every file system makes in one step that fails when
    /// it is there. One left by a process that died is removed once it is old; a
    /// process that has waited long enough goes on without the lock, since a store
    /// made ready twice is better than a program that never starts.
    func withPreparationLock<Result>(_ body: () throws -> Result) throws -> Result {
        let fileManager = FileManager.default
        let lock = rootDirectory.appending(path: Self.preparationLockName, directoryHint: .isDirectory)
        let deadline = Date().addingTimeInterval(Self.preparationLockWait)
        var isHeld = false
        while !isHeld {
            do {
                try fileManager.createDirectory(at: lock, withIntermediateDirectories: false)
                isHeld = true
            } catch CocoaError.fileWriteFileExists {
                let made = (try? fileManager.attributesOfItem(atPath: lock.path(percentEncoded: false)))?[.modificationDate] as? Date
                if let made, Date().timeIntervalSince(made) > Self.stalePreparationLockAge {
                    try? fileManager.removeItem(at: lock)
                } else if Date() >= deadline {
                    break
                } else {
                    Thread.sleep(forTimeInterval: 0.005)
                }
            }
        }
        defer { if isHeld { try? fileManager.removeItem(at: lock) } }
        return try body()
    }

    /// Makes the store ready, as the one process doing so (see `prepareReactions()`).
    func makeReactionsReady() throws -> [Reaction] {
        let fileManager = FileManager.default
        let folders = reactionFolders()
        if folders.isEmpty {
            for reaction in Reaction.standard {
                try fileManager.createDirectory(at: folder(of: reaction), withIntermediateDirectories: true)
                try writeRecord(of: reaction)
            }
            try writeReactionOrder(Reaction.standard.map(\.id))
        } else {
            for folder in folders where reactionRecord(of: folder) == nil {
                let (emoji, title) = Reaction.parse(folderName: folder.lastPathComponent)
                guard emoji == nil, let standard = Reaction.standard.first(where: { Reaction.isSameTitle($0.title, title) })
                else { continue }
                try? Self.renameFolder(folder, to: standard.folderName)
            }
        }
        var reactions = reactions()
        for reaction in reactions where reactionRecordInFile(of: folder(of: reaction))?.id != reaction.id {
            try writeRecord(of: reaction)
        }
        // A store from before the order was kept lists the standard reactions in their
        // usual order, not in the order of their folders' names, then any others.
        if !FileManager.default.fileExists(atPath: reactionOrderFile.path(percentEncoded: false)) {
            let standard = Reaction.standard.map(\.id).filter { identifier in reactions.contains { $0.id == identifier } }
            try writeReactionOrder(standard + reactions.map(\.id).filter { !standard.contains($0) })
            reactions = self.reactions()
        }
        return reactions
    }

    /// Renames a folder within its directory, never over another one. Where the file
    /// system takes upper and lower case for the same, a change of case alone finds the
    /// new name taken by the folder itself, and is then a plain rename.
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

    // MARK: - Editing

    func currentReaction(_ identifier: String, among reactions: [Reaction]) throws -> Reaction {
        guard let reaction = reactions.first(where: { $0.id == identifier }) else { throw StoreError.unknownReaction(identifier) }
        return reaction
    }

    /// Makes a reaction, placed last.
    @discardableResult
    public func addReaction(emoji: String?, title: String, icon: ReactionIcon) throws -> Reaction {
        let current = reactions()
        if let problem = ReactionProblem.of(emoji: emoji, title: title, among: current) { throw problem }
        var used = Set(current.map(\.id))
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        let reaction = Reaction(id: Self.newIdentifier(title: trimmed, used: &used), emoji: emoji, title: trimmed, icon: icon)
        do {
            try FileManager.default.createDirectory(at: folder(of: reaction), withIntermediateDirectories: false)
        } catch CocoaError.fileWriteFileExists {
            throw StoreError.nameTaken(reaction.folderName)
        }
        try writeRecord(of: reaction)
        try writeReactionOrder(current.map(\.id) + [reaction.id])
        return reaction
    }

    /// Gives a reaction the emoji, title and icon of `edited`, renaming its folder when
    /// its name changes. Returns the reaction as it now is.
    @discardableResult
    public func updateReaction(_ edited: Reaction) throws -> Reaction {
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

    /// The file holding a reaction's picture, whether or not it has one.
    public func imageFile(of reaction: Reaction) -> URL {
        folder(of: reaction).appending(path: Self.reactionImageFileName)
    }

    /// Gives a reaction a picture, as PNG data, or takes its picture away with nil.
    public func setImage(_ data: Data?, of identifier: String) throws {
        let reaction = try currentReaction(identifier, among: reactions())
        let file = imageFile(of: reaction)
        if let data {
            try data.write(to: file, options: .atomic)
        } else if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: file)
        }
    }

    /// Puts the reactions in the order the identifiers are listed; any left out follow.
    public func reorderReactions(_ identifiers: [String]) throws {
        let current = reactions().map(\.id)
        let listed = identifiers.filter(current.contains)
        try writeReactionOrder(listed + current.filter { !listed.contains($0) })
    }

    /// Moves a reaction's folder to the Trash. With `destination`, its items are first
    /// moved into that reaction's folder, renamed when a name is taken there. The last
    /// reaction of the button cannot be removed.
    public func removeReaction(_ identifier: String, movingItemsTo destination: String? = nil) throws {
        let current = reactions()
        let reaction = try currentReaction(identifier, among: current)
        guard reaction.isExternal || current.filter({ !$0.isExternal }).count > 1 else { throw StoreError.lastReaction }
        if let destination {
            guard destination != identifier else { throw StoreError.unknownReaction(destination) }
            let target = try currentReaction(destination, among: current)
            for file in itemFiles(of: reaction) {
                _ = try move(file, of: try item(at: file, reaction: reaction), into: target)
            }
        }
        _ = try moveToTrash(folder(of: reaction))
        try writeReactionOrder(current.map(\.id).filter { $0 != identifier })
    }

    /// How many items a reaction's folder holds.
    public func itemCount(of reaction: Reaction) -> Int {
        itemFiles(of: reaction).count
    }
}
