// SPDX-License-Identifier: MIT

import Foundation

/// Thin facade coordinating the folder-backed store repositories (`ReactionRepository`,
/// `ItemRepository`, `ReactionGroupRepository`, `ExternalReactionLedger`, `StoreRelocator`).
///
/// The folders are the source of truth: every reaction is a directory under `rootDirectory`,
/// and every item is an ordinary file inside its reaction's directory.
public struct ItemStore: Sendable {
    public typealias StoreError = LikeButtonCore.StoreError

    public static let recordAttributeName = StoreCodec.recordAttributeName
    public static let recordVersion = StoreCodec.recordVersion
    static let incomingDirectoryName = StoreLock.incomingDirectoryName
    static let storeLockFileName = StoreLock.storeLockFileName
    static let reactionRecordFileName = ReactionRepository.reactionRecordFileName
    static let reactionRecordVersion = ReactionRepository.reactionRecordVersion
    static let reactionImageFileName = ReactionRepository.reactionImageFileName
    static let moveMarkerName = StoreLock.moveMarkerName
    static let staleMoveMarkerAge = StoreLock.staleMoveMarkerAge
    static let entriesNotMoved = StoreRelocator.entriesNotMoved
    public static let textPreviewByteLimit = StoreCodec.textPreviewByteLimit
    static let maximumTextSize = StoreCodec.maximumTextSize
    static let maximumTitleLength = ItemRepository.maximumTitleLength

    public let rootDirectory: URL
    let lock: StoreLock
    let snapshotCache: SnapshotEntryCache
    let reactionRepository: ReactionRepository
    let itemRepository: ItemRepository
    let groupRepository: ReactionGroupRepository
    let externalLedger: ExternalReactionLedger
    let relocator: StoreRelocator

    public init(
        rootDirectory: URL,
        moveToTrash: @escaping @Sendable (URL) throws -> URL? = { try Trash.move($0) },
        enableCatalogCache: Bool = true
    ) {
        self.init(
            rootDirectory: rootDirectory,
            moveToTrash: moveToTrash,
            catalogCacheDirectory: enableCatalogCache ? StoreCatalogCache.defaultCatalogDirectory(for: rootDirectory) : nil
        )
    }

    package init(
        rootDirectory: URL,
        moveToTrash: @escaping @Sendable (URL) throws -> URL? = { try Trash.move($0) },
        isFileDataless: @escaping @Sendable (URL) -> Bool
    ) {
        self.init(
            rootDirectory: rootDirectory, moveToTrash: moveToTrash, isFileDataless: isFileDataless,
            catalogCacheDirectory: nil
        )
    }

    package init(
        rootDirectory: URL,
        moveToTrash: @escaping @Sendable (URL) throws -> URL? = { try Trash.move($0) },
        isFileDataless: (@Sendable (URL) -> Bool)? = nil,
        catalogCacheDirectory: URL?
    ) {
        self.rootDirectory = rootDirectory
        let usesDefaultDatalessCheck = isFileDataless == nil
        let isFileDataless = isFileDataless ?? FileAvailability.isDataless
        let lock = StoreLock(rootDirectory: rootDirectory)
        let comparableStorePath = StoreLocation.comparablePath(of: rootDirectory.resolvingSymlinksInPath())
        let cacheDirectory = catalogCacheDirectory.flatMap { StoreCatalogCache.validatedDirectory($0, outside: rootDirectory) }
        let snapshotCache = SnapshotEntryCache(
            cacheDirectory: cacheDirectory, storePath: comparableStorePath
        )
        let reactions = ReactionRepository(
            rootDirectory: rootDirectory, lock: lock, moveToTrash: moveToTrash, isFileDataless: isFileDataless
        )
        let items = ItemRepository(
            rootDirectory: rootDirectory,
            lock: lock,
            reactions: reactions,
            moveToTrash: moveToTrash,
            isFileDataless: isFileDataless,
            usesDefaultDatalessCheck: usesDefaultDatalessCheck,
            snapshotCache: snapshotCache
        )
        let groups = ReactionGroupRepository(
            rootDirectory: rootDirectory, lock: lock, reactions: reactions, isFileDataless: isFileDataless
        )
        let ledger = ExternalReactionLedger(
            rootDirectory: rootDirectory,
            lock: lock,
            reactions: reactions,
            items: items,
            moveToTrash: moveToTrash,
            isFileDataless: isFileDataless,
            usesDefaultDatalessCheck: usesDefaultDatalessCheck,
            snapshotCache: snapshotCache
        )
        let relocator = StoreRelocator(rootDirectory: rootDirectory, lock: lock)
        self.lock = lock
        self.snapshotCache = snapshotCache
        self.reactionRepository = reactions
        self.itemRepository = items
        self.groupRepository = groups
        self.externalLedger = ledger
        self.relocator = relocator
    }

    var incomingDirectory: URL { lock.incomingDirectory }
    var reactionOrderFile: URL { reactionRepository.reactionOrderFile }
    var reactionGroupsFile: URL { groupRepository.reactionGroupsFile }
    var moveMarker: URL { lock.moveMarker }

    public func folder(of reaction: Reaction) -> URL {
        reactionRepository.folder(of: reaction)
    }

    public func imageFile(of reaction: Reaction) -> URL {
        reactionRepository.imageFile(of: reaction)
    }

    // MARK: - Reactions

    public func reactions() -> [Reaction] {
        reactionRepository.reactions()
    }

    @discardableResult
    public func prepareReactions() throws -> [Reaction] {
        try reactionRepository.prepareReactions()
    }

    @discardableResult
    public func addReaction(emoji: String?, title: String, icon: ReactionIcon) throws -> Reaction {
        try reactionRepository.addReaction(emoji: emoji, title: title, icon: icon)
    }

    @discardableResult
    public func updateReaction(_ edited: Reaction) throws -> Reaction {
        try reactionRepository.updateReaction(edited)
    }

    public func setImage(_ data: Data?, of identifier: ReactionID) throws {
        try reactionRepository.setImage(data, of: identifier)
    }

    public func reorderReactions(_ identifiers: [ReactionID]) throws {
        try reactionRepository.reorderReactions(identifiers)
    }

    public func removeReaction(_ identifier: ReactionID, movingItemsTo destination: ReactionID? = nil) throws {
        try reactionRepository.removeReaction(identifier, movingItemsTo: destination) { source, target in
            for file in itemRepository.itemFiles(of: source) {
                _ = try itemRepository.move(file, of: try itemRepository.item(at: file, reaction: source), into: target)
            }
        }
    }

    public func itemCount(of reaction: Reaction) -> Int {
        itemRepository.itemCount(of: reaction)
    }

    @discardableResult
    public func apply(_ set: ReactionSet) throws -> ReactionSetChange {
        try reactionRepository.apply(set, itemCount: itemCount(of:))
    }

    // MARK: - Reaction Groups

    public func reactionGroups() -> [ReactionGroup] {
        groupRepository.reactionGroups()
    }

    public func reactionGroups(among reactions: [Reaction]) -> [ReactionGroup] {
        groupRepository.reactionGroups(among: reactions)
    }

    @discardableResult
    public func groupReactions(_ identifiers: [ReactionID], with target: ReactionID) throws -> ReactionGroup? {
        try groupRepository.groupReactions(identifiers, with: target)
    }

    public func removeReactionFromGroup(_ identifier: ReactionID) throws {
        try groupRepository.removeReactionFromGroup(identifier)
    }

    public func removeReactionGroup(_ identifier: ReactionGroupID) throws {
        try groupRepository.removeReactionGroup(identifier)
    }

    // MARK: - Items

    @discardableResult
    public func save(
        _ capture: Capture,
        reaction: Reaction,
        method: Provenance.Method?,
        externalReaction: ExternalReaction? = nil,
        application: SourceApplication? = nil,
        date: Date = Date()
    ) throws -> Item {
        try itemRepository.save(
            capture, reaction: reaction, method: method, externalReaction: externalReaction, application: application, date: date
        )
    }

    /// Saves a durable offline Markdown snapshot alongside a saved `.webloc`/`.url` link in the same reaction folder.
    @discardableResult
    public func saveOfflineSnapshot(
        markdown: String,
        for item: Item,
        date: Date = Date()
    ) throws -> Item {
        try itemRepository.saveOfflineSnapshot(markdown: markdown, for: item, date: date)
    }

    /// Returns an existing offline Markdown snapshot for `item` in the same reaction folder, if one already exists.
    public func existingOfflineSnapshot(for item: Item) -> Item? {
        itemRepository.existingOfflineSnapshot(for: item)
    }

    /// Reads the item's persisted stable UUID from its extended-attribute record without faulting cloud files.
    public func itemUUID(of item: Item) -> UUID? {
        itemRepository.itemUUID(of: item)
    }

    /// Returns the item's stable UUID, lazily persisting it in `StoreCodec.Record` via extended attributes
    /// (never rewriting file bytes) when absent on a local non-dataless file.
    public func ensureItemUUID(for item: Item) -> UUID {
        itemRepository.ensureItemUUID(for: item)
    }

    package struct PlaceholderFingerprint: Codable, Equatable, Sendable {
        let file: SnapshotEntryCache.FileFingerprint
        let contentDigest: UInt64
    }

    package func placeholderFingerprint(of item: Item) throws -> PlaceholderFingerprint {
        try itemRepository.placeholderFingerprint(of: item)
    }

    package func upgradePlaceholder(
        _ identifier: ItemID, reaction: ReactionID, fingerprint: PlaceholderFingerprint, with captures: [Capture],
        method: Provenance.Method, externalReaction: ExternalReaction?, application: SourceApplication?, date: Date
    ) throws -> Reaction? {
        try itemRepository.upgradePlaceholder(
            identifier, reaction: reaction, fingerprint: fingerprint, with: captures, method: method,
            externalReaction: externalReaction, application: application, date: date
        )
    }

    public func items() throws -> [Item] {
        try itemRepository.items()
    }

    /// The item of an identifier, found among the items its reaction's folder lists.
    public func item(id: ItemID) -> (item: Item, reaction: Reaction, fileSize: Int?)? {
        itemRepository.item(id: id)
    }

    func searchBodyFingerprint(at file: URL) -> SnapshotEntryCache.FileFingerprint? {
        guard let stat = SnapshotEntryCache.FileStat.of(file), !stat.isDirectory, !stat.hasDatalessFlag,
              !itemRepository.isFileDataless(file),
              (try? VerifiedPath.ensureDirectory(file.deletingLastPathComponent())) != nil
        else { return nil }
        return stat.fingerprint
    }

    public func fullText(of item: Item) -> String? {
        itemRepository.fullText(of: item)
    }

    public func fileURL(of item: Item) -> URL {
        itemRepository.fileURL(of: item)
    }

    public func payloadFileURL(of item: Item) -> URL? {
        itemRepository.payloadFileURL(of: item)
    }

    @discardableResult
    public func move(_ item: Item, to reactionIdentifier: ReactionID) throws -> Item {
        try itemRepository.move(item, to: reactionIdentifier)
    }

    @discardableResult
    public func copy(_ item: Item, to reactionIdentifier: ReactionID) throws -> Item {
        try itemRepository.copy(item, to: reactionIdentifier)
    }

    @discardableResult
    public func remove(_ item: Item) throws -> URL? {
        try itemRepository.remove(item)
    }

    @discardableResult
    public func restore(_ item: Item, from trashed: URL) throws -> Item {
        try itemRepository.restore(item, from: trashed)
    }

    @discardableResult
    public func removeAbandonedStaging(olderThan age: TimeInterval, now: Date = Date()) -> Int {
        lock.removeAbandonedStaging(olderThan: age, now: now)
    }

    // MARK: - External Reactions

    public func reaction(holding external: ExternalReaction) -> Reaction? {
        externalLedger.reaction(holding: external)
    }

    package func ensureReactionFolder(holding external: ExternalReaction) throws -> Reaction {
        try externalLedger.makeReaction(holding: external)
    }

    /// The keys of what each reaction on a site was given to, as the items in every
    /// folder record them: a record filed into another folder is counted where it is.
    public func existingExternalSubjectKeys() throws -> [ExternalReaction: Set<String>] {
        var byReaction: [ExternalReaction: Set<String>] = [:]
        for item in try items() {
            if let recorded = ExternalReaction.recordedSubject(of: item) {
                byReaction[recorded.reaction, default: []].insert(recorded.subject.key)
            }
        }
        return byReaction
    }

    @discardableResult
    public func record(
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
        try externalLedger.record(
            external, givenTo: subject, title: title, pageURL: pageURL, pageTitle: pageTitle,
            copies: copies, application: application, method: method, date: date
        )
    }

    public func isOnRecord(_ subject: ExternalReaction.Subject, of external: ExternalReaction) -> Bool {
        externalLedger.isOnRecord(subject, of: external)
    }

    /// Returns all subject keys currently archived under `external`, sorted deterministically.
    public func recordedSubjectKeys(of external: ExternalReaction) -> [String] {
        externalLedger.recordedSubjectKeys(of: external)
    }

    @discardableResult
    public func withdraw(_ external: ExternalReaction, from subject: ExternalReaction.Subject) throws -> Int {
        try externalLedger.withdraw(external, from: subject)
    }

    // MARK: - Relocation

    public func move(to destination: URL, isOnSameVolume: Bool? = nil) throws {
        try relocator.move(to: destination, isOnSameVolume: isOnSameVolume)
    }

    public func isBeingMoved(now: Date = Date()) -> Bool {
        lock.isBeingMoved(now: now)
    }

    // MARK: - Test Support & Internal Helpers

    func reactionsIfPrepared() -> [Reaction]? { reactionRepository.reactionsIfPrepared() }
    func reactionOrder() -> [ReactionID] { reactionRepository.reactionOrder() }
    func reactionRecordFile(in folder: URL) -> URL { reactionRepository.reactionRecordFile(in: folder) }
    func reactionRecord(of folder: URL) -> StoreCodec.ReactionRecord? { reactionRepository.reactionRecord(of: folder) }
    func writeRecord(of reaction: Reaction) throws { try reactionRepository.writeRecord(of: reaction) }
    func recordedReactionGroups() -> [ReactionGroup] { groupRepository.recordedReactionGroups() }
    package func withStoreLock<Result>(_ body: () throws -> Result) throws -> Result { try lock.withLock(body) }
    func itemFiles(of reaction: Reaction) -> [URL] { itemRepository.itemFiles(of: reaction) }
    static func isOrderedBefore(_ one: String, _ other: String) -> Bool { ReactionRepository.isOrderedBefore(one, other) }
    func writeMoveMarker() throws { try lock.writeMoveMarker() }
    func moveEntries(to destination: URL, isOnSameVolume: Bool) throws {
        try relocator.moveEntries(to: destination, isOnSameVolume: isOnSameVolume)
    }
    func whileMarkedAsBeingMoved<Result>(
        refreshingEvery interval: TimeInterval = StoreLock.moveMarkerRefreshInterval,
        _ body: () throws -> Result
    ) throws -> Result {
        try lock.whileMarkedAsBeingMoved(refreshingEvery: interval, body)
    }
    static func datePrefix(of date: Date) -> String { ItemRepository.datePrefix(of: date) }
    static func title(of capture: Capture) -> String { ItemRepository.title(of: capture) }
    static func fileNameSafe(_ string: String) -> String { ItemRepository.fileNameSafe(string) }
}
