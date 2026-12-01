// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import LikeButtonHost
import Observation

/// The store's reactions as the application shows them, how they are drawn, and the
/// edits the Reactions pane makes to them.
///
/// The folders are the source of truth: every edit is made on the store and then read
/// back, and `reload()` reads whatever the Finder or another process changed.
@MainActor
@Observable
final class ReactionCatalog {
    private(set) var store: ItemStore
    @ObservationIgnored let settings: HostSettingsStore
    /// The reactions of the button, in its order.
    private(set) var reactions: [Reaction] = []
    /// The reactions that hold the record of an external reaction, such as a like given
    /// on X. They are not on the button or in a menu, and nothing is moved into them.
    private(set) var externalReactions: [Reaction] = []
    /// The groups of those reactions that the history shows as one each.
    private(set) var groups: [ReactionGroup] = []
    /// How many items each reaction holds, by identifier.
    private(set) var itemCounts: [ReactionID: Int] = [:]
    private(set) var countsLoaded = false
    @ObservationIgnored private let sessionManaged: Bool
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
    @ObservationIgnored var requestSessionReload: (() -> Void)?
    @ObservationIgnored private var observers: [() -> Void] = []
    @ObservationIgnored private var reactionsByID: [ReactionID: Reaction] = [:]

    init(store: ItemStore, settings: HostSettingsStore, snapshot: StoreSnapshot? = nil, sessionManaged: Bool = false) {
        self.store = store
        self.sessionManaged = sessionManaged
        self.settings = settings
        symbolStyle = settings.read().symbolStyle
        if let snapshot {
            reactions = snapshot.reactions.filter { !$0.isExternal }
            externalReactions = snapshot.reactions.filter(\.isExternal)
            groups = snapshot.groups
            itemCounts = Self.counts(of: snapshot.items)
            countsLoaded = true
        } else {
            let read = store.reactions()
            reactions = read.filter { !$0.isExternal }
            externalReactions = read.filter(\.isExternal)
            groups = store.reactionGroups(among: read)
            if !sessionManaged {
                itemCounts = Self.counts(of: read, in: store)
                countsLoaded = true
            }
        }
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

    /// Applies an already-read store snapshot without performing extra disk scans.
    func apply(_ snapshot: StoreSnapshot, counts: [ReactionID: Int]) {
        applyCounts(counts)
        if snapshot.groups != groups { groups = snapshot.groups }
        let nextReactions = snapshot.reactions.filter { !$0.isExternal }
        let nextExternal = snapshot.reactions.filter(\.isExternal)
        guard nextReactions != reactions || nextExternal != externalReactions else { return }
        ReactionArtwork.invalidatePictures()
        reactions = nextReactions
        externalReactions = nextExternal
        rebuildLookup()
        notifyObservers()
    }

    func applyCounts(_ counts: [ReactionID: Int]) {
        if counts != itemCounts { itemCounts = counts }
        if !countsLoaded { countsLoaded = true }
    }

    func artworkDidChange() {
        notifyObservers()
    }

    /// Rebinds metadata immediately. Counts arrive with the store scan.
    func setStore(_ store: ItemStore) {
        self.store = store
        itemCounts = [:]
        countsLoaded = false
        reload(forceNotification: true)
    }

    /// Refreshes the folder metadata after a local edit.
    func reload(forceNotification: Bool = false) {
        ReactionArtwork.invalidatePictures()
        let read = sessionManaged ? store.reactions() : ((try? store.prepareReactions()) ?? store.reactions())
        if !sessionManaged { applyCounts(Self.counts(of: read, in: store)) }
        let grouped = store.reactionGroups(among: read)
        if grouped != groups { groups = grouped }
        let nextReactions = read.filter { !$0.isExternal }
        let nextExternal = read.filter(\.isExternal)
        guard forceNotification || nextReactions != reactions || nextExternal != externalReactions else { return }
        reactions = nextReactions
        externalReactions = nextExternal
        rebuildLookup()
        notifyObservers()
    }

    private static func counts(of reactions: [Reaction], in store: ItemStore) -> [ReactionID: Int] {
        Dictionary(reactions.map { ($0.id, store.itemCount(of: $0)) }, uniquingKeysWith: { first, _ in first })
    }

    private static func counts(of items: [Item]) -> [ReactionID: Int] {
        var counts: [ReactionID: Int] = [:]
        for item in items { counts[item.reactionIdentifier, default: 0] += 1 }
        return counts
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

    /// Runs an edit, records its problem if it fails, and reads the reactions again.
    @discardableResult
    private func edit<Result>(refreshesArtwork: Bool = false, _ change: () throws -> Result) -> Result? {
        defer { reload(forceNotification: refreshesArtwork) }
        do {
            let result = try change()
            lastProblem = nil
            requestSessionReload?()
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
        edit {
            let change = try store.apply(set)
            if !change.removed.isEmpty {
                let directory = store.rootDirectory
                settings.mutateLoggingFailure { hostSettings in
                    for reaction in change.removed {
                        hostSettings.clearWebhookBinding(for: reaction.id, in: directory)
                    }
                }
            }
            if sessionManaged, !change.isEmpty { countsLoaded = false }
            return change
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
        edit {
            try store.removeReaction(reaction.id, movingItemsTo: destination?.id)
            if sessionManaged { countsLoaded = false }
            let directory = store.rootDirectory
            settings.mutateLoggingFailure { $0.clearWebhookBinding(for: reaction.id, in: directory) }
        }
    }
}
