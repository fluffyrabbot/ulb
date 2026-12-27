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
    let identityRepository: StoreIdentityRepository
    let rootAuthorization: RootAuthorization

    /// Mounted external root binding generations currently attached to this store.
    public var mountedRootGenerations: [RootBindingID: UInt64] {
        rootAuthorization.generationsByBindingID
    }

    /// Mounted external root bindings currently active for this store.
    public func mountedBindings() -> [MountedRootBinding] {
        rootAuthorization.bindings
    }

    /// Returns true if `itemID` is allowed in unscoped local `serve-mcp`.
    public func allowsUnscopedLocalMCP(for itemID: ItemID) -> Bool {
        rootAuthorization.allowsUnscopedLocalMCP(for: itemID)
    }

    /// Drops cached entries and retires isolated worker lanes for a detached or re-bound root.
    public func invalidateMountedRoot(bindingID: RootBindingID) {
        snapshotCache.invalidatePartition(bindingID: bindingID)
        RootIOExecutor.shared.retire(bindingID: bindingID)
    }

    /// Resolved capability contract for `itemID` (read-only `.library` roots fail closed against mutations).
    public func capabilities(for itemID: ItemID) -> RootCapabilities {
        rootAuthorization.capabilities(for: itemID)
    }

    public init(
        rootDirectory: URL,
        moveToTrash: @escaping @Sendable (URL) throws -> URL? = { try Trash.move($0) },
        enableCatalogCache: Bool = true,
        rootBindingStore: RootBindingStore? = nil
    ) {
        let comparable = StoreLocation.comparablePath(of: rootDirectory.resolvingSymlinksInPath())
        let defaultBindings: RootBindingStore? = rootBindingStore
            ?? (StoreCatalogCache.isTemporaryDirectoryPath(comparable, environment: ProcessInfo.processInfo.environment)
                ? nil
                : RootBindingStore.defaultStore())
        self.init(
            rootDirectory: rootDirectory,
            moveToTrash: moveToTrash,
            catalogCacheDirectory: enableCatalogCache ? StoreCatalogCache.defaultCatalogDirectory(for: rootDirectory) : nil,
            knownStores: KnownStores.default(for: rootDirectory),
            rootBindingStore: defaultBindings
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
        catalogCacheDirectory: URL?,
        knownStores: KnownStores? = nil,
        mountedRoots: [MountedRootBinding] = [],
        rootBindingStore: RootBindingStore? = nil
    ) {
        self.rootDirectory = rootDirectory
        let usesDefaultDatalessCheck = isFileDataless == nil
        let isFileDataless = isFileDataless ?? FileAvailability.isDataless
        let lock = StoreLock(rootDirectory: rootDirectory)
        let identityRepository = StoreIdentityRepository(
            rootDirectory: rootDirectory, lock: lock, isFileDataless: isFileDataless, knownStores: knownStores
        )
        let rootAuthorization = RootAuthorization(
            bindings: mountedRoots,
            bindingStore: rootBindingStore,
            storeIdentity: { identityRepository.identity() }
        )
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
            snapshotCache: snapshotCache,
            rootAuthorization: rootAuthorization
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
        self.rootAuthorization = rootAuthorization
        self.identityRepository = identityRepository
    }

    // MARK: - Identity

    /// What the store is, apart from its folder (`StoreID`). None while the store has no
    /// record of it, its record is in the cloud, or it is a copy of a store still in another
    /// folder on this computer; what is kept for a store by its identity is then not used.
    public var identity: StoreID? {
        identityRepository.identity()
    }

    /// The identity of the store in `directory`, as `identity` is. Kept for each folder
    /// while its record is unchanged, so asking for each item reads nothing more.
    public static func identity(ofStoreAt directory: URL) -> StoreID? {
        let key = StoreLocation.comparablePath(of: directory)
        let repository = IdentityRepositories.shared.repository(for: key) {
            StoreIdentityRepository(
                rootDirectory: directory,
                lock: StoreLock(rootDirectory: directory),
                isFileDataless: FileAvailability.isDataless,
                knownStores: KnownStores.default(for: directory)
            )
        }
        return repository.identity()
    }

    /// The identity records read by folder, one for each folder asked about.
    private final class IdentityRepositories: @unchecked Sendable {
        static let shared = IdentityRepositories()
        private let lock = NSLock()
        private var repositories: [String: StoreIdentityRepository] = [:]

        func repository(for key: String, make: () -> StoreIdentityRepository) -> StoreIdentityRepository {
            lock.withLock {
                if let repository = repositories[key] { return repository }
                let repository = make()
                repositories[key] = repository
                return repository
            }
        }
    }

    /// Gives the store an identity if it has none, or one of its own if it is a copy of a
    /// store still in another folder, and notes on this computer the folder it is in. The
    /// application does this when it opens a store.
    @discardableResult
    public func establishIdentity() throws -> StoreID? {
        try identityRepository.establish()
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
    public func addReaction(
        emoji: String?, title: String, icon: ReactionIcon, archiveOnly: Bool = false
    ) throws -> Reaction {
        try reactionRepository.addReaction(emoji: emoji, title: title, icon: icon, archiveOnly: archiveOnly)
    }

    @discardableResult
    public func updateReaction(_ edited: Reaction) throws -> Reaction {
        try reactionRepository.updateReaction(edited)
    }

    public func setImage(_ data: Data?, of identifier: ReactionID) throws {
        try reactionRepository.setImage(data, of: identifier)
    }

    public func setDetachOnly(_ detachOnly: Bool, of identifier: ReactionID) throws {
        try reactionRepository.setDetachOnly(detachOnly, of: identifier)
    }

    public func setArchiveOnly(_ archiveOnly: Bool, of identifier: ReactionID) throws {
        try reactionRepository.setArchiveOnly(archiveOnly, of: identifier)
    }

    public func setWriteLayout(_ layout: BucketWriteLayout, of identifier: ReactionID) throws {
        try reactionRepository.setWriteLayout(layout, of: identifier)
    }

    public func setNamingPreset(_ preset: BucketNamingPreset, of identifier: ReactionID) throws {
        try reactionRepository.setNamingPreset(preset, of: identifier)
    }

    public func reorderReactions(_ identifiers: [ReactionID]) throws {
        try reactionRepository.reorderReactions(identifiers)
    }

    public func removeReaction(_ identifier: ReactionID, movingItemsTo destination: ReactionID? = nil) throws {
        try reactionRepository.removeReaction(
            identifier,
            movingItemsTo: destination,
            isPhysicallyEmpty: itemRepository.isPhysicallyEmpty(of:)
        ) { source, target in
            for file in try itemRepository.itemFilesForRelocation(of: source) {
                _ = try itemRepository.move(file, of: try itemRepository.item(at: file, reaction: source), into: target)
            }
            itemRepository.pruneEmptyNestedSubdirectories(in: source)
        }
    }

    public func itemCount(of reaction: Reaction) throws -> Int {
        try itemRepository.itemCount(of: reaction)
    }

    @discardableResult
    public func apply(_ set: ReactionSet) throws -> ReactionSetChange {
        try reactionRepository.apply(
            set,
            itemCount: itemCount(of:),
            isPhysicallyEmpty: itemRepository.isPhysicallyEmpty(of:)
        )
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

    /// Saves a bounded, sanitized inert `.html` snapshot into `reaction` (honoring its
    /// configured write layout and naming preset) and returns the saved item alongside the
    /// count of stripped scripts, iframes, embeds, and external assets.
    @discardableResult
    public func saveBoundedHTMLSnapshot(
        html: Data,
        sourceURL: URL,
        title: String? = nil,
        reaction: Reaction,
        method: Provenance.Method? = .browserExtension,
        application: SourceApplication? = nil,
        date: Date = Date()
    ) throws -> (item: Item, omittedResourceCount: Int) {
        try itemRepository.saveBoundedHTMLSnapshot(
            html: html,
            sourceURL: sourceURL,
            title: title,
            reaction: reaction,
            method: method,
            application: application,
            date: date
        )
    }

    /// Returns an existing offline Markdown snapshot for `item` in the same reaction folder, if one already exists.
    public func existingOfflineSnapshot(for item: Item) -> Item? {
        itemRepository.existingOfflineSnapshot(for: item)
    }

    /// Reads the item's persisted stable UUID from its extended-attribute record without faulting cloud files.
    public func itemUUID(of item: Item) -> UUID? {
        itemRepository.itemUUID(of: item)
    }

    /// The item's stable UUID, written to its record now (never rewriting the file's bytes) if
    /// it has none. None while the file is in the cloud without one, or its record cannot be
    /// written for now, so nothing is kept for the item under a UUID it would not keep.
    public func ensureItemUUID(for item: Item) -> UUID? {
        itemRepository.ensureItemUUID(for: item)
    }

    package struct PlaceholderFingerprint: Codable, Equatable, Sendable {
        let file: SnapshotEntryCache.FileFingerprint
        let contentDigest: UInt64

        package static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.contentDigest == rhs.contentDigest
                && lhs.file.matchesContentIdentity(of: rhs.file)
        }
    }

    package func placeholderFingerprint(of item: Item) throws -> PlaceholderFingerprint {
        try itemRepository.placeholderFingerprint(of: item)
    }

    package struct PlaceholderUpgradeResult: Sendable {
        package let reaction: Reaction
        package let savedItems: [Item]
        package let anchorItem: Item?
        package let anchorFingerprint: PlaceholderFingerprint?
        package let carriedMediaNotFetched: [URL]?
        package let carriedMediaNotFetchedKinds: [String: String]?
    }

    package func upgradePlaceholder(
        _ identifier: ItemID, reaction: ReactionID, fingerprint: PlaceholderFingerprint, with captures: [Capture],
        method: Provenance.Method, externalReaction: ExternalReaction?, application: SourceApplication?, date: Date,
        replacesPlaceholder: Bool = true
    ) throws -> Reaction? {
        try itemRepository.upgradePlaceholder(
            identifier, reaction: reaction, fingerprint: fingerprint, with: captures, method: method,
            externalReaction: externalReaction, application: application, date: date,
            replacesPlaceholder: replacesPlaceholder
        )
    }

    package func upgradePlaceholderDetailed(
        _ identifier: ItemID, reaction: ReactionID, fingerprint: PlaceholderFingerprint, with captures: [Capture],
        method: Provenance.Method, externalReaction: ExternalReaction?, application: SourceApplication?, date: Date,
        replacesPlaceholder: Bool = true
    ) throws -> PlaceholderUpgradeResult? {
        guard let result = try itemRepository.upgradePlaceholderDetailed(
            identifier, reaction: reaction, fingerprint: fingerprint, with: captures, method: method,
            externalReaction: externalReaction, application: application, date: date,
            replacesPlaceholder: replacesPlaceholder
        ) else { return nil }
        return PlaceholderUpgradeResult(
            reaction: result.reaction,
            savedItems: result.savedItems,
            anchorItem: result.anchorItem,
            anchorFingerprint: result.anchorFingerprint,
            carriedMediaNotFetched: result.carriedMediaNotFetched,
            carriedMediaNotFetchedKinds: result.carriedMediaNotFetchedKinds
        )
    }

    /// Writes on a placeholder or anchor item, as it was when its media was queued, that the media at
    /// `addresses` (or token-free `omittedCount` for expiring attachments) could not be fetched.
    /// Returns the reaction it is under, or nil when it is gone or was changed since, and is left alone.
    package func markMediaNotFetched(
        _ identifier: ItemID, reaction: ReactionID, fingerprint: PlaceholderFingerprint, addresses: [URL],
        kinds: [String: String]? = nil, omittedCount: Int? = nil
    ) throws -> Reaction? {
        try itemRepository.markMediaNotFetched(
            identifier, reaction: reaction, fingerprint: fingerprint,
            addresses: addresses, kinds: kinds, omittedCount: omittedCount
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
        date: Date = Date(),
        captureID: UUID = UUID(),
        reactionGeneration: UInt64? = nil
    ) throws -> [Item] {
        try externalLedger.record(
            external, givenTo: subject, title: title, pageURL: pageURL, pageTitle: pageTitle,
            copies: copies, application: application, method: method, date: date,
            captureID: captureID, reactionGeneration: reactionGeneration
        )
    }

    /// Stages captures outside `StoreLock`, then checks supersession, publishes, and executes
    /// `afterPublishUnderLock` inside a single store-lock critical section.
    package func recordAtomically<Outcome>(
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
        try externalLedger.recordAtomically(
            external, givenTo: subject, title: title, pageURL: pageURL, pageTitle: pageTitle,
            copies: copies, application: application, method: method, date: date,
            captureID: captureID, reactionGeneration: reactionGeneration,
            shouldPublishUnderLock: shouldPublishUnderLock,
            afterPublishUnderLock: afterPublishUnderLock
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

    package func withdrawDetailed(
        _ external: ExternalReaction, from subject: ExternalReaction.Subject
    ) throws -> (removedCount: Int, removedUUIDs: [UUID]) {
        try externalLedger.withdrawDetailed(external, from: subject)
    }

    // MARK: - Relocation

    /// Moves the store into the empty folder `destination`, and notes that its identity is
    /// there now, so that the folder it was in is not taken for the original if anything of
    /// the store is left in it.
    public func move(to destination: URL, isOnSameVolume: Bool? = nil) throws {
        let identity = self.identity
        try relocator.move(to: destination, isOnSameVolume: isOnSameVolume)
        if let identity { try? identityRepository.note(identity, isIn: destination) }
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
