// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import LikeButtonHost
import Observation

/// The store's reactions as the application shows them, how they are drawn, and the
/// edits the Reactions pane makes to them.
///
/// The folders are the source of truth: every edit is made on the store and then read
/// back. The reactions are read from the folders at once; how many items each holds
/// arrives only with a reading of the store session, which every edit asks for.
@MainActor
@Observable
final class ReactionCatalog {
    /// The reading of the store the catalog is open on.
    private(set) var session: StoreSession
    var store: ItemStore { session.store }
    @ObservationIgnored let settings: HostSettingsStore
    /// The Context Packs, which allow a store's reactions by identifier.
    @ObservationIgnored let contextPacks: any ContextPackProviding
    /// The reactions of the button, in its order.
    private(set) var reactions: [Reaction] = []
    /// The reactions that hold the record of an external reaction, such as a like given
    /// on X. They are not on the button or in a menu, and nothing is moved into them.
    private(set) var externalReactions: [Reaction] = []
    /// The groups of those reactions that the history shows as one each.
    private(set) var groups: [ReactionGroup] = []
    /// How many items each reaction holds, by identifier, as of the session's last reading.
    private(set) var itemCounts: [ReactionID: Int] = [:]
    /// Whether `itemCounts` is of the reactions as they are: false until the session's
    /// first reading, and again after an edit that adds or removes a reaction.
    private(set) var countsLoaded = false
    /// What went wrong with the last edit, said for people; nil when it succeeded.
    var lastProblem: String?
    private var displayedStyle: SymbolStyle
    var symbolStyle: SymbolStyle {
        get { displayedStyle }
        set {
            guard newValue != displayedStyle else { return }
            settings.mutateLoggingFailure { $0.symbolStyle = newValue }
            displayedStyle = newValue
            notifyObservers()
        }
    }
    @ObservationIgnored private var setupWrite: Task<SymbolStyle?, Error>?
    /// Keep these through a failed settings write. On retry, the folders are
    /// already gone, so the next change alone would not identify their bindings.
    @ObservationIgnored private var removedBySetup = Set<ReactionID>()
    /// Called after the reactions or their style change, for what is not drawn by SwiftUI.
    @ObservationIgnored private var observers: [() -> Void] = []
    @ObservationIgnored var onClearedBindings: () -> Void = {}
    @ObservationIgnored private var reactionsByID: [ReactionID: Reaction] = [:]

    /// - Parameter session: the reading of the store the catalog is open on; the counts
    ///   arrive once its owner starts it.
    init(session: StoreSession, settings: HostSettingsStore, contextPacks: any ContextPackProviding) {
        self.session = session
        self.settings = settings
        self.contextPacks = contextPacks
        displayedStyle = settings.read().symbolStyle
        let read = session.store.reactions()
        reactions = read.filter { !$0.isExternal }
        externalReactions = read.filter(\.isExternal)
        groups = session.store.reactionGroups(among: read)
        rebuildLookup()
    }

    /// The reactions pinned to the floating button (at most `Reaction.maximumCount`).
    var buttonReactions: [Reaction] {
        Array(reactions.filter(\.isPinnedToButton).prefix(Reaction.maximumCount))
    }

    /// Non-external buckets kept in History and menus without occupying a button slot.
    var archiveOnlyReactions: [Reaction] {
        reactions.filter(\.isArchiveOnly)
    }

    func observe(_ observer: @escaping () -> Void) {
        observers.append(observer)
    }

    private func notifyObservers() {
        for observer in observers { observer() }
    }

    private func rebuildLookup() {
        reactionsByID = Dictionary((reactions + externalReactions).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Shows a reading of the store: its reactions, their groups, and how many items each holds.
    func apply(_ snapshot: StoreSnapshot, counts: [ReactionID: Int]) {
        applyCounts(counts)
        publish(snapshot.reactions, grouped: snapshot.groups)
    }

    func applyCounts(_ counts: [ReactionID: Int]) {
        if counts != itemCounts { itemCounts = counts }
        if !countsLoaded { countsLoaded = true }
    }

    func artworkDidChange() {
        notifyObservers()
    }

    /// Opens the catalog on another reading of the store, as of another folder. Its
    /// reactions are read at once; their counts arrive once the session's owner starts it.
    func open(_ session: StoreSession) {
        setupWrite?.cancel()
        removedBySetup.removeAll()
        self.session = session
        itemCounts = [:]
        countsLoaded = false
        reload(forceNotification: true)
    }

    /// Reads the reactions from their folders again, as after an edit. How many items
    /// each holds is left to the session's next reading.
    func reload(forceNotification: Bool = false) {
        let read = store.reactions()
        publish(read, grouped: store.reactionGroups(among: read), forceNotification: forceNotification)
    }

    private func publish(_ read: [Reaction], grouped: [ReactionGroup], forceNotification: Bool = false) {
        if grouped != groups { groups = grouped }
        let nextReactions = read.filter { !$0.isExternal }
        let nextExternal = read.filter(\.isExternal)
        guard forceNotification || nextReactions != reactions || nextExternal != externalReactions else { return }
        ReactionArtwork.invalidatePictures()
        reactions = nextReactions
        externalReactions = nextExternal
        rebuildLookup()
        notifyObservers()
    }

    /// The reaction with an identifier, of the button or external.
    func reaction(_ identifier: ReactionID) -> Reaction? {
        reactionsByID[identifier]
    }

    func face(of reaction: Reaction) -> ReactionFace {
        ReactionFace.of(reaction, style: symbolStyle, store: store)
    }

    func image(of reaction: Reaction, side: CGFloat) -> NSImage {
        ReactionArtwork.image(of: face(of: reaction), side: side)
    }

    /// A reaction's name with its emoji, for menus that show text alone, when
    /// reactions are drawn as emoji.
    func menuTitle(of reaction: Reaction) -> String {
        if symbolStyle == .emoji, let emoji = reaction.emoji { return "\(emoji) \(reaction.title)" }
        return reaction.title
    }

    // MARK: - Editing

    /// Runs an edit, records its problem if it fails, reads the reactions again, and asks
    /// the session to read the store.
    @discardableResult
    private func edit<Result>(refreshesArtwork: Bool = false, _ change: () throws -> Result) -> Result? {
        defer { reload(forceNotification: refreshesArtwork) }
        do {
            let result = try change()
            lastProblem = nil
            session.requestReload()
            return result
        } catch let problem as ReactionProblem {
            lastProblem = problem.message
        } catch {
            lastProblem = error.localizedDescription
        }
        return nil
    }

    /// Adds a reaction (or an archive-only bucket) with a title no other reaction has, last.
    @discardableResult
    func addReaction(archiveOnly: Bool = false) -> Reaction? {
        let titles = Set((reactions + externalReactions).map { $0.title.lowercased() })
        let baseTitle = archiveOnly ? String(localized: "Archive Bucket", bundle: .module) : String(localized: "New Reaction", bundle: .module)
        var title = baseTitle
        var number = 2
        while titles.contains(title.lowercased()) {
            title = "\(baseTitle) \(number)"
            number += 1
        }
        let tints = ReactionTint.allCases
        let icon = ReactionIcon(
            name: archiveOnly ? "folder" : "mood-smile",
            tint: tints[reactions.count % tints.count]
        )
        return edit {
            try store.addReaction(
                emoji: archiveOnly ? "🗂️" : "🙂",
                title: title,
                icon: icon,
                archiveOnly: archiveOnly
            )
        }
    }

    /// Toggles whether a reaction occupies a floating button slot or acts as an archive-only bucket.
    func setArchiveOnly(_ archiveOnly: Bool, of reaction: Reaction) {
        edit { try store.setArchiveOnly(archiveOnly, of: reaction.id) }
    }

    /// Configures the optional per-bucket write layout applied strictly to new saves.
    func setWriteLayout(_ layout: BucketWriteLayout, of reaction: Reaction) {
        edit { try store.setWriteLayout(layout, of: reaction.id) }
    }

    /// Configures the optional per-bucket filename preset applied strictly to new saves.
    func setNamingPreset(_ preset: BucketNamingPreset, of reaction: Reaction) {
        edit { try store.setNamingPreset(preset, of: reaction.id) }
    }

    /// Gives the store a set of reactions (see `ItemStore.apply(_:)`) and returns what
    /// that changed, or nil if it could not be done.
    @discardableResult
    func apply(_ set: ReactionSet) -> ReactionSetChange? {
        lastProblem = nil
        let edit = SetEdit(set, in: store)
        if case .success(let change) = edit.result, !change.removed.isEmpty {
            forget(change.removed.map(\.id), in: store)
        }
        return finish(edit, in: session)
    }

    enum SetupResult {
        case applied
        case folderFailure(String)
        case settingsFailure(String)
        case archiveChanged
    }

    /// Wait for the store lock and the host lock off the main actor. Publish the
    /// style and the new folders together, without writing the style a second time.
    func applyForSetup(
        _ set: ReactionSet, configure: @escaping @Sendable (inout HostSettings) -> Void
    ) async -> SetupResult {
        lastProblem = nil
        let target = session
        target.beginReactionEdit()
        defer { target.endReactionEdit() }
        let edit = await Task.detached(priority: .userInitiated) { [store = target.store] in
            SetEdit(set, in: store)
        }.value
        guard case .success(let change) = edit.result else {
            guard session === target else { return .archiveChanged }
            _ = finish(edit, in: target)
            return .folderFailure(lastProblem ?? String(localized: "The reactions could not be made.", bundle: .module))
        }
        let removed = change.removed.map(\.id)
        if !removed.isEmpty { forgetFromPacks(removed, in: target.store) }
        guard session === target else {
            // Even an edit overtaken by a switch must retire the old store's bindings.
            if !removed.isEmpty {
                await Task.detached(priority: .userInitiated) { [settings, store = target.store] in
                    settings.mutateLoggingFailure { $0.clearBindings(removed, in: store) }
                }.value
            }
            return .archiveChanged
        }
        removedBySetup.formUnion(removed)
        let write = Task.detached(priority: .userInitiated) { [settings, store, removedBySetup] in
            try settings.mutate { host -> SymbolStyle? in
                host.clearBindings(removedBySetup, in: store)
                // A switch while waiting for the lock cancels just the setup.
                guard !Task.isCancelled else { return nil }
                configure(&host)
                return host.symbolStyle
            }
        }
        setupWrite = write
        defer { setupWrite = nil }
        let result = await write.result
        guard session === target else { return .archiveChanged }
        switch result {
        case .success(let style):
            let clearedAny = !removedBySetup.isEmpty
            removedBySetup.removeAll()
            if clearedAny { onClearedBindings() }
            guard let style else { return .archiveChanged }
            let changedStyle = displayedStyle != style
            if changedStyle { displayedStyle = style }
            _ = finish(edit, in: target, styleChanged: changedStyle)
            return session === target ? .applied : .archiveChanged
        case .failure(let error):
            _ = finish(edit, in: target)
            return .settingsFailure(error.localizedDescription)
        }
    }

    private struct SetEdit: Sendable {
        let result: Result<ReactionSetChange, Error>
        let reactions: [Reaction]
        let groups: [ReactionGroup]

        init(_ set: ReactionSet, in store: ItemStore) {
            result = Result { try store.apply(set) }
            reactions = store.reactions()
            groups = store.reactionGroups(among: reactions)
        }
    }

    private func finish(_ edit: SetEdit, in target: StoreSession, styleChanged: Bool = false) -> ReactionSetChange? {
        guard session === target else { return nil }
        defer { publish(edit.reactions, grouped: edit.groups, forceNotification: styleChanged) }
        switch edit.result {
        case .success(let change):
            if !change.isEmpty {
                countsLoaded = false
                session.requestReload()
            }
            return change
        case .failure(let error):
            lastProblem = (error as? ReactionProblem)?.message ?? error.localizedDescription
            return nil
        }
    }

    /// The problem renaming or re-emojiing a reaction would have, or nil when it can be done.
    func problem(emoji: String?, title: String, of reaction: Reaction) -> ReactionProblem? {
        // An external reaction's title is taken too: two folders cannot have one name.
        ReactionProblem.of(
            emoji: emoji,
            title: title,
            among: reactions + externalReactions,
            excluding: reaction.id,
            archiveOnly: reaction.isArchiveOnly
        )
    }

    func update(_ reaction: Reaction) {
        edit { try store.updateReaction(reaction) }
    }

    /// Gives a reaction the picture in an image file, scaled down, and shows it as the
    /// folder's icon in the Finder.
    func setPicture(of reaction: Reaction, from file: URL) {
        edit(refreshesArtwork: true) {
            guard let data = ReactionArtwork.pictureData(from: file) else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: String(localized: "That file is not an image.", bundle: .module)])
            }
            try setPicture(of: reaction, data: data)
        }
    }

    func setPicture(of reaction: Reaction, imageData: Data) {
        edit(refreshesArtwork: true) {
            guard let data = ReactionArtwork.pictureData(from: imageData) else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: String(localized: "That is not an image.", bundle: .module)])
            }
            try setPicture(of: reaction, data: data)
        }
    }

    private func setPicture(of reaction: Reaction, data: Data) throws {
        try store.setImage(data, of: reaction.id)
        ReactionArtwork.invalidatePictures()
        NSWorkspace.shared.setIcon(NSImage(data: data), forFile: store.folder(of: reaction).path(percentEncoded: false), options: [])
    }

    func removePicture(of reaction: Reaction) {
        edit(refreshesArtwork: true) {
            try store.setImage(nil, of: reaction.id)
            ReactionArtwork.invalidatePictures()
            NSWorkspace.shared.setIcon(nil, forFile: store.folder(of: reaction).path(percentEncoded: false), options: [])
        }
    }

    /// Moves reactions as a list's drag does.
    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var order = reactions.map(\.id)
        let moved = source.sorted().map { order[$0] }
        let insertion = destination - source.filter { $0 < destination }.count
        for index in source.sorted(by: >) { order.remove(at: index) }
        order.insert(contentsOf: moved, at: insertion)
        edit { try store.reorderReactions(order) }
    }

    /// Moves a reaction's folder to the Trash, first moving its items to `destination` if given.
    func remove(_ reaction: Reaction, movingItemsTo destination: Reaction? = nil) {
        let removed: Void? = edit {
            try store.removeReaction(reaction.id, movingItemsTo: destination?.id)
            countsLoaded = false
        }
        if removed != nil { forget([reaction.id], in: store) }
    }

    /// Lets go of what is kept about removed reactions outside their folders: their webhook
    /// bindings, and their places in the store's Context Packs, so that no reaction made
    /// later with one of their identifiers is shared by a pack.
    private func forget(_ removed: [ReactionID], in store: ItemStore) {
        settings.mutateLoggingFailure { $0.clearBindings(removed, in: store) }
        onClearedBindings()
        try? RootBindingStore.defaultStore().removeProjections(for: removed, in: store.identity)
        forgetFromPacks(removed, in: store)
    }

    private func forgetFromPacks(_ removed: [ReactionID], in store: ItemStore) {
        let packs = contextPacks.contextPacks()
        guard !packs.isEmpty else { return }
        let identity = store.identity
        let kept = packs.map { pack in
            guard pack.isForStore(identity) else { return pack }
            var pack = pack
            pack.allowedReactionIDs.removeAll { removed.contains($0) }
            return pack
        }
        guard kept != packs else { return }
        do {
            try contextPacks.saveContextPacks(kept)
        } catch {
            lastProblem = String(localized: "The reaction was removed, but the Context Packs that shared it could not be changed: \(error.localizedDescription)", bundle: .module)
        }
    }
}

private extension HostSettings {
    mutating func clearBindings(_ removed: some Sequence<ReactionID>, in store: ItemStore) {
        guard !reactionWebhookBindings.isEmpty else { return }
        for identifier in removed { clearWebhookBinding(for: identifier, in: store) }
    }
}
