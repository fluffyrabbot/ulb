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
    var symbolStyle: SymbolStyle {
        didSet {
            guard symbolStyle != oldValue else { return }
            settings.mutateLoggingFailure { $0.symbolStyle = symbolStyle }
            notifyObservers()
        }
    }
    /// Called after the reactions or their style change, for what is not drawn by SwiftUI.
    @ObservationIgnored private var observers: [() -> Void] = []
    @ObservationIgnored private var reactionsByID: [ReactionID: Reaction] = [:]

    /// - Parameter session: the reading of the store the catalog is open on; the counts
    ///   arrive once its owner starts it.
    init(session: StoreSession, settings: HostSettingsStore, contextPacks: any ContextPackProviding) {
        self.session = session
        self.settings = settings
        self.contextPacks = contextPacks
        symbolStyle = settings.read().symbolStyle
        let read = session.store.reactions()
        reactions = read.filter { !$0.isExternal }
        externalReactions = read.filter(\.isExternal)
        groups = session.store.reactionGroups(among: read)
        rebuildLookup()
    }

    /// The reactions the button holds.
    var buttonReactions: [Reaction] { Array(reactions.prefix(Reaction.maximumCount)) }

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

    /// Adds a reaction with a title no other reaction has, and an emoji and icon, last.
    @discardableResult
    func addReaction() -> Reaction? {
        let titles = Set((reactions + externalReactions).map { $0.title.lowercased() })
        var title = "New Reaction"
        var number = 2
        while titles.contains(title.lowercased()) {
            title = "New Reaction \(number)"
            number += 1
        }
        let tints = ReactionTint.allCases
        let icon = ReactionIcon(name: "mood-smile", tint: tints[reactions.count % tints.count])
        return edit { try store.addReaction(emoji: "🙂", title: title, icon: icon) }
    }

    /// Gives the store a set of reactions (see `ItemStore.apply(_:)`) and returns what
    /// that changed, or nil if it could not be done.
    @discardableResult
    func apply(_ set: ReactionSet) -> ReactionSetChange? {
        finish(SetEdit(set, in: store), in: session)
    }

    /// Folder validation, creation, moves to Trash and the read-back can all block.
    /// Only publish their result to the session that started this edit.
    func applyForSetup(_ set: ReactionSet) async -> ReactionSetChange? {
        let target = session
        let edit = await Task.detached(priority: .userInitiated) { [store = target.store] in
            SetEdit(set, in: store)
        }.value
        return finish(edit, in: target)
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

    private func finish(_ edit: SetEdit, in target: StoreSession) -> ReactionSetChange? {
        if session === target { lastProblem = nil }
        if case .success(let change) = edit.result, !change.removed.isEmpty {
            forget(change.removed.map(\.id), in: target.store)
        }
        guard session === target else { return nil }
        defer { publish(edit.reactions, grouped: edit.groups) }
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
        ReactionProblem.of(emoji: emoji, title: title, among: reactions + externalReactions, excluding: reaction.id)
    }

    func update(_ reaction: Reaction) {
        edit { try store.updateReaction(reaction) }
    }

    /// Gives a reaction the picture in an image file, scaled down, and shows it as the
    /// folder's icon in the Finder.
    func setPicture(of reaction: Reaction, from file: URL) {
        edit(refreshesArtwork: true) {
            guard let data = ReactionArtwork.pictureData(from: file) else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "That file is not an image."])
            }
            try setPicture(of: reaction, data: data)
        }
    }

    func setPicture(of reaction: Reaction, imageData: Data) {
        edit(refreshesArtwork: true) {
            guard let data = ReactionArtwork.pictureData(from: imageData) else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "That is not an image."])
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
        let identity = store.identity
        settings.mutateLoggingFailure { hostSettings in
            for identifier in removed { hostSettings.clearWebhookBinding(for: identifier, in: store) }
        }
        let packs = contextPacks.contextPacks()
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
            lastProblem = "The reaction was removed, but the Context Packs that shared it could not be changed: \(error.localizedDescription)"
        }
    }
}
