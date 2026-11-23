import Foundation

/// Reactions the history shows as one: a group of the reactions that hold the records of
/// external reactions, such as the likes given on X and those given on Bluesky.
///
/// A group changes nothing on disk but its own file. Each reaction keeps its folder and
/// each item the reaction it is filed under, so a reaction taken back on its site still
/// finds its record, and a group can be parted again with nothing lost.
public struct ReactionGroup: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    /// The identifiers of the reactions in the group, in the order they joined it.
    public var members: [String]

    public init(id: String, members: [String]) {
        self.id = id
        self.members = members
    }

    /// What a group of these reactions is called: the gesture when all are the same
    /// gesture ("Likes"), the site when all are of one site ("X"), and otherwise the
    /// first by name with the other, or with how many others there are.
    public static func title(of members: [Reaction]) -> String {
        guard let first = members.first else { return "" }
        switch shared(by: members) {
        case .gesture(let gesture): return gesture.recordTitle
        case .site(let site): return site.name
        case nil: break
        }
        switch members.count {
        case 1: return first.title
        case 2: return "\(first.title) and \(members[1].title)"
        default: return "\(first.title) and \(members.count - 1) more"
        }
    }

    /// What a reaction is called under its group's name: what sets it apart from the
    /// others there. Under "Likes" that is its site, and under "X" its gesture; in a
    /// group that shares neither it is the reaction's own title.
    public static func title(of reaction: Reaction, among members: [Reaction]) -> String {
        guard let external = reaction.externalIdentifier.flatMap(ExternalReaction.init(rawValue:)) else { return reaction.title }
        switch shared(by: members) {
        case .gesture: return external.site.name
        case .site: return external.gesture.recordTitle
        case nil: return reaction.title
        }
    }

    /// What every reaction of a group has in common, when the group is named for it.
    private enum Shared {
        case gesture(ExternalReaction.Gesture)
        case site(ExternalReaction.Site)
    }

    /// The gesture or the site all of several reactions share; nil when they share
    /// neither, when there is one alone, or when one is unknown to this version.
    private static func shared(by members: [Reaction]) -> Shared? {
        let externals = members.compactMap { $0.externalIdentifier.flatMap(ExternalReaction.init(rawValue:)) }
        guard members.count > 1, externals.count == members.count, let first = externals.first else { return nil }
        if externals.allSatisfy({ $0.gesture == first.gesture }) { return .gesture(first.gesture) }
        if externals.allSatisfy({ $0.site == first.site }) { return .site(first.site) }
        return nil
    }
}

extension ItemStore {
    /// The hidden file in the root that lists the groups of reactions.
    static let reactionGroupsFileName = ".reaction-groups"
    static let reactionGroupsVersion = 1

    /// What the groups file holds.
    struct ReactionGroupsRecord: Codable, Equatable {
        var version: Int
        var groups: [ReactionGroup]
    }

    var reactionGroupsFile: URL { rootDirectory.appending(path: Self.reactionGroupsFileName) }

    /// The groups as the file lists them; none when there is no file, it cannot be read,
    /// or a later version wrote it in a form this one does not know.
    func recordedReactionGroups() -> [ReactionGroup] {
        guard let data = try? Data(contentsOf: reactionGroupsFile),
              let record = try? Self.decoder.decode(ReactionGroupsRecord.self, from: data),
              record.version == Self.reactionGroupsVersion
        else { return [] }
        return record.groups
    }

    func writeReactionGroups(_ groups: [ReactionGroup]) throws {
        let record = ReactionGroupsRecord(version: Self.reactionGroupsVersion, groups: groups)
        try Self.encoder.encode(record).write(to: reactionGroupsFile, options: .atomic)
    }

    /// The groups the history shows, each with the members the store has now, which hold
    /// the records of external reactions. A group of fewer than two such is not one; its
    /// reaction is shown by itself, and joins the group again if the others come back.
    public func reactionGroups() -> [ReactionGroup] {
        reactionGroups(among: reactions())
    }

    /// The groups the history shows among already-read `reactions`.
    public func reactionGroups(among reactions: [Reaction]) -> [ReactionGroup] {
        let external = Set(reactions.filter(\.isExternal).map(\.id))
        return recordedReactionGroups().compactMap { group in
            let members = group.members.filter(external.contains)
            return members.count > 1 ? ReactionGroup(id: group.id, members: members) : nil
        }
    }

    /// Shows reactions together with another, as dragging them onto it does: they join
    /// the group it is in, or make one with it, and leave whatever group each was in.
    /// A group left with fewer than two members is one no longer. Returns the group the
    /// reactions are now in, or nil when nothing was to be done.
    ///
    /// Only reactions that hold the records of external reactions are grouped: the
    /// button's are what a person files under, each in its own place.
    @discardableResult
    public func groupReactions(_ identifiers: [String], with target: String) throws -> ReactionGroup? {
        try ensureNotBeingMoved()
        let external = Set(reactions().filter(\.isExternal).map(\.id))
        guard external.contains(target) else { throw StoreError.unknownReaction(target) }
        var groups = recordedReactionGroups()
        let destination = groups.first { $0.members.contains(target) }
        var joining: [String] = []
        for identifier in identifiers where external.contains(identifier) && identifier != target {
            guard destination?.members.contains(identifier) != true, !joining.contains(identifier) else { continue }
            joining.append(identifier)
        }
        guard !joining.isEmpty else { return reactionGroups().first { $0.members.contains(target) } }

        for index in groups.indices where groups[index].id != destination?.id {
            groups[index].members.removeAll(where: joining.contains)
        }
        let grouped: ReactionGroup
        if let destination, let index = groups.firstIndex(where: { $0.id == destination.id }) {
            groups[index].members += joining
            grouped = groups[index]
        } else {
            grouped = ReactionGroup(id: "group-\(UUID().uuidString.lowercased())", members: [target] + joining)
            groups.append(grouped)
        }
        try writeReactionGroups(groups.filter { $0.members.count > 1 })
        return reactionGroups().first { $0.id == grouped.id }
    }

    /// Takes a reaction out of the group it is in, so it is shown by itself again. A
    /// group left with fewer than two members is one no longer.
    public func removeReactionFromGroup(_ identifier: String) throws {
        try ensureNotBeingMoved()
        var groups = recordedReactionGroups()
        guard groups.contains(where: { $0.members.contains(identifier) }) else { return }
        for index in groups.indices { groups[index].members.removeAll { $0 == identifier } }
        try writeReactionGroups(groups.filter { $0.members.count > 1 })
    }

    /// Parts a group: each of its reactions is shown by itself again.
    public func removeReactionGroup(_ identifier: String) throws {
        try ensureNotBeingMoved()
        let groups = recordedReactionGroups()
        guard groups.contains(where: { $0.id == identifier }) else { return }
        try writeReactionGroups(groups.filter { $0.id != identifier })
    }
}
