// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import SwiftUI
import UniformTypeIdentifiers

/// What the sidebar lists under Given Elsewhere: a reaction by itself, or a group with
/// the reactions shown together in it.
enum ExternalReactionEntry: Identifiable, Equatable {
    enum EntryID: Hashable, Sendable {
        case reaction(ReactionID)
        case group(ReactionGroupID)
    }

    case reaction(Reaction)
    case group(ReactionGroup, members: [Reaction])

    var id: EntryID {
        switch self {
        case .reaction(let reaction): .reaction(reaction.id)
        case .group(let group, _): .group(group.id)
        }
    }

    var title: String {
        switch self {
        case .reaction(let reaction): reaction.title
        case .group(_, let members): ReactionGroup.title(of: members)
        }
    }

    /// The reactions the entry stands for.
    var reactionIdentifiers: [ReactionID] {
        switch self {
        case .reaction(let reaction): [reaction.id]
        case .group(_, let members): members.map(\.id)
        }
    }
}

extension History {
    /// The type of what a drag of a row under Given Elsewhere carries: the identifiers
    /// of the reactions the row stands for, as JSON. Made from a tag for the reason
    /// `draggedItemsType` is.
    static let draggedReactionsType = UTType(tag: "universal-like-button-history-reactions", tagClass: .filenameExtension, conformingTo: .data)!

    /// The reactions that hold records of external reactions as the sidebar lists them:
    /// in the catalog's order, with a group where the first of its reactions would be.
    var externalReactionEntries: [ExternalReactionEntry] {
        let groups = catalog.groups
        var listed = Set<ReactionGroupID>()
        var entries: [ExternalReactionEntry] = []
        for reaction in catalog.externalReactions {
            guard let group = groups.first(where: { $0.members.contains(reaction.id) }) else {
                entries.append(.reaction(reaction))
                continue
            }
            guard listed.insert(group.id).inserted else { continue }
            entries.append(.group(group, members: group.members.compactMap(catalog.reaction)))
        }
        return entries
    }

    /// The entry a group is listed as, or nil when there is no such group.
    func entry(ofGroup identifier: ReactionGroupID) -> ExternalReactionEntry? {
        externalReactionEntries.first { entry in
            if case .group(let group, _) = entry { group.id == identifier } else { false }
        }
    }

    /// The group a reaction is shown in, if any.
    func group(holding reactionIdentifier: ReactionID) -> ReactionGroup? {
        catalog.groups.first { $0.members.contains(reactionIdentifier) }
    }

    /// Shows reactions together with another, as a drag of their row onto its row does.
    /// The window goes on showing what it showed: a group that was dropped and is one
    /// no longer gives way to the group it joined.
    func groupReactions(_ identifiers: [ReactionID], with target: ReactionID) throws {
        let shown = section
        let grouped = try store.groupReactions(identifiers, with: target)
        catalog.reload()
        refreshQuery()
        if case .group(let identifier) = shown, entry(ofGroup: identifier) == nil, let grouped { section = .group(grouped.id) }
    }

    /// Takes a reaction out of its group. When that leaves the group shown with one
    /// reaction, which is no group, the window shows that reaction.
    func removeReactionFromGroup(_ reactionIdentifier: ReactionID) throws {
        let group = group(holding: reactionIdentifier)
        try store.removeReactionFromGroup(reactionIdentifier)
        catalog.reload()
        refreshQuery()
        showReaction(of: group, otherThan: reactionIdentifier)
    }

    /// Parts a group. The window, when it showed the group, shows the first of its reactions.
    func removeReactionGroup(_ identifier: ReactionGroupID) throws {
        let group = catalog.groups.first { $0.id == identifier }
        try store.removeReactionGroup(identifier)
        catalog.reload()
        refreshQuery()
        showReaction(of: group, otherThan: nil)
    }

    /// Has the window show a reaction of a group it showed, when the group is gone.
    private func showReaction(of group: ReactionGroup?, otherThan removed: ReactionID?) {
        guard let group, section == .group(group.id), entry(ofGroup: group.id) == nil else { return }
        section = group.members.first { $0 != removed }.map(HistorySection.reaction) ?? .all
    }

    func draggedReactionsData(_ identifiers: [ReactionID]) -> Data {
        (try? JSONEncoder().encode(DragPayload(sessionID: sessionID, ids: identifiers))) ?? Data()
    }

    /// The reactions a drag's data names, of those that hold records of external reactions.
    func reactionIdentifiers(inDraggedReactionsData data: Data) -> [ReactionID] {
        guard let payload = try? JSONDecoder().decode(DragPayload<ReactionID>.self, from: data),
              payload.sessionID == sessionID else { return [] }
        let external = Set(catalog.externalReactions.map(\.id))
        return payload.ids.filter(external.contains)
    }
}

extension HistoryActions {
    static func groupReactions(_ identifiers: [ReactionID], with target: ReactionID, in history: History) {
        guard !identifiers.isEmpty else { return }
        perform(in: history) { try history.groupReactions(identifiers, with: target) }
    }

    static func removeReactionFromGroup(_ reaction: Reaction, in history: History) {
        perform(in: history) { try history.removeReactionFromGroup(reaction.id) }
    }

    static func removeReactionGroup(_ group: ReactionGroup, in history: History) {
        perform(in: history) { try history.removeReactionGroup(group.id) }
    }

    /// Groups the reactions a drag within the sidebar carries with the reaction they
    /// are dropped on. Returns whether the drag carries any, which is known before they
    /// are read.
    static func groupReactions(draggedIn providers: [NSItemProvider], with target: ReactionID, in history: History) -> Bool {
        let type = History.draggedReactionsType.identifier
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(type) }) else { return false }
        _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
            guard let data else { return }
            Task { @MainActor in
                groupReactions(history.reactionIdentifiers(inDraggedReactionsData: data), with: target, in: history)
            }
        }
        return true
    }
}

/// The rows of the sidebar's Given Elsewhere section: each reaction that holds the
/// record of an external reaction, and each group of them.
///
/// A row dragged onto another shows the two together as one group, which is a row with
/// its reactions under it; the row's menu does the same, and parts them again. The
/// items stay where they are filed, so nothing is dropped here from the items' side:
/// the site is where such a reaction is given.
struct ExternalReactionRows: View {
    @Bindable var history: History
    /// The reaction or group a drag of a row is over.
    @State private var dropTarget: ExternalReactionEntry.EntryID?
    /// The reactions the row being dragged stands for.
    @State private var draggedIdentifiers: [ReactionID] = []
    /// The groups whose reactions are listed under them.
    @State private var expandedGroups: Set<ReactionGroupID> = []

    var body: some View {
        let entries = history.externalReactionEntries
        ForEach(entries) { entry in
            switch entry {
            case .reaction(let reaction):
                row(of: reaction, in: nil, called: reaction.title, among: entries)
            case .group(let group, let members):
                DisclosureGroup(isExpanded: isExpanded(group)) {
                    ForEach(members) { row(of: $0, in: group, called: ReactionGroup.title(of: $0, among: members), among: entries) }
                } label: {
                    row(of: group, entry: entry, among: entries)
                }
            }
        }
    }

    /// Whether a group's reactions are listed under it: when a person opened it, and
    /// while the window shows one of them, so what is shown is never out of sight.
    private func isExpanded(_ group: ReactionGroup) -> Binding<Bool> {
        Binding(
            get: {
                if case .reaction(let shown) = history.section, group.members.contains(shown) { return true }
                return expandedGroups.contains(group.id)
            },
            set: { isExpanded in
                if isExpanded {
                    expandedGroups.insert(group.id)
                } else {
                    expandedGroups.remove(group.id)
                    // A closed group cannot show which of its reactions the window shows.
                    if case .reaction(let shown) = history.section, group.members.contains(shown) { history.section = .group(group.id) }
                }
            }
        )
    }

    /// Whether a drag is over a row, as a drop destination reports it. A row is not a
    /// destination for itself, nor for what is already shown with it.
    private func isDropTarget(_ identifier: ExternalReactionEntry.EntryID, standingFor reactions: [ReactionID]) -> Binding<Bool> {
        Binding(
            get: { dropTarget == identifier },
            set: { isOver in
                if isOver, !Set(draggedIdentifiers).isSubset(of: reactions) || draggedIdentifiers.isEmpty {
                    dropTarget = identifier
                } else if dropTarget == identifier {
                    dropTarget = nil
                }
            }
        )
    }

    private func dragProvider(of identifiers: [ReactionID]) -> NSItemProvider {
        draggedIdentifiers = identifiers
        let provider = NSItemProvider()
        let dragged = history.draggedReactionsData(identifiers)
        provider.registerDataRepresentation(forTypeIdentifier: History.draggedReactionsType.identifier, visibility: .ownProcess) { completion in
            completion(dragged, nil)
            return nil
        }
        return provider
    }

    /// The other rows a row can be shown together with, as its menu offers them.
    @ViewBuilder
    private func groupingMenu(of identifiers: [ReactionID], among entries: [ExternalReactionEntry]) -> some View {
        let others = entries.filter { !Set(identifiers).isSubset(of: $0.reactionIdentifiers) }
        if !others.isEmpty {
            Menu(String(localized: "Group With", bundle: .module)) {
                ForEach(others) { other in
                    Button(other.title) {
                        HistoryActions.groupReactions(identifiers, with: other.reactionIdentifiers[0], in: history)
                    }
                }
            }
        }
    }

    /// - Parameter title: what the row says: the reaction's title, or under a group's
    ///   name what sets the reaction apart there.
    private func row(
        of reaction: Reaction, in group: ReactionGroup?, called title: String, among entries: [ExternalReactionEntry]
    ) -> some View {
        Label { Text(title) } icon: { ReactionFaceView(catalog: history.catalog, reaction: reaction, side: 16) }
            .lineLimit(1)
            .help(reaction.title)
            .badge(history.count(in: .reaction(reaction.id)))
            // The whole row is dragged and takes the drop, not only its words. The list
            // itself drags the row: `onDrag` would take the mouse-down from the list, so a
            // click would no longer choose the row.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .itemProvider { dragProvider(of: [reaction.id]) }
            .onDrop(
                of: [History.draggedReactionsType],
                isTargeted: isDropTarget(.reaction(reaction.id), standingFor: group?.members ?? [reaction.id])
            ) { providers in
                HistoryActions.groupReactions(draggedIn: providers, with: reaction.id, in: history)
            }
            .listRowBackground(dropTarget == .reaction(reaction.id) ? HistorySidebar.dropHighlight : nil)
            .tag(HistorySection.reaction(reaction.id))
            .contextMenu {
                Button(String(localized: "Review", bundle: .module)) { history.beginReview(of: .reaction(reaction.id)) }
                    .disabled(history.count(in: .reaction(reaction.id)) == 0)
                Divider()
                groupingMenu(of: [reaction.id], among: entries)
                if group != nil {
                    Button(String(localized: "Remove from Group", bundle: .module)) { HistoryActions.removeReactionFromGroup(reaction, in: history) }
                }
                Divider()
                Button(String(localized: "Show in Finder", bundle: .module)) {
                    history.desktop.revealInFinder([history.store.folder(of: reaction)])
                }
            }
    }

    private func row(of group: ReactionGroup, entry: ExternalReactionEntry, among entries: [ExternalReactionEntry]) -> some View {
        Label(entry.title, systemImage: "square.stack")
            .lineLimit(1)
            .help(entry.title)
            .badge(history.count(in: .group(group.id)))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .itemProvider { dragProvider(of: group.members) }
            .onDrop(of: [History.draggedReactionsType], isTargeted: isDropTarget(.group(group.id), standingFor: group.members)) { providers in
                HistoryActions.groupReactions(draggedIn: providers, with: group.members[0], in: history)
            }
            .listRowBackground(dropTarget == .group(group.id) ? HistorySidebar.dropHighlight : nil)
            .tag(HistorySection.group(group.id))
            .contextMenu {
                Button(String(localized: "Review", bundle: .module)) { history.beginReview(of: .group(group.id)) }
                    .disabled(history.count(in: .group(group.id)) == 0)
                Divider()
                groupingMenu(of: group.members, among: entries)
                Button(String(localized: "Ungroup", bundle: .module)) { HistoryActions.removeReactionGroup(group, in: history) }
            }
    }
}
