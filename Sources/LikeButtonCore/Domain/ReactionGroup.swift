// SPDX-License-Identifier: MIT

import Foundation

/// Reactions the history shows as one: a group of the reactions that hold the records of
/// external reactions, such as the likes given on X and those given on Bluesky.
///
/// A group changes nothing on disk but its own file. Each reaction keeps its folder and
/// each item the reaction it is filed under, so a reaction taken back on its site still
/// finds its record, and a group can be parted again with nothing lost.
public struct ReactionGroup: Codable, Equatable, Identifiable, Sendable {
    public var id: ReactionGroupID
    /// The identifiers of the reactions in the group, in the order they joined it.
    public var members: [ReactionID]

    public init(id: ReactionGroupID, members: [ReactionID]) {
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
