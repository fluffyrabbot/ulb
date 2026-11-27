// SPDX-License-Identifier: MIT

import Foundation

/// A set of reactions made beforehand, which a person may take as it is or start
/// from. Taking none and choosing every reaction oneself is as much a choice.
///
/// A template holds only entries of the registry, at most as many as the button
/// holds.
public struct ReactionTemplate: Equatable, Identifiable, Sendable {
    /// Stable identifier, for example `"animals"`. It is not part of a set's code:
    /// a set taken from a template is told as any other, by its entries.
    public let id: String
    /// The name the template is offered under.
    public let title: String
    public let set: ReactionSet

    init(_ identifier: String, _ title: String, _ entries: [ReactionRegistry.Entry]) {
        id = identifier
        self.title = title
        set = ReactionSet(entries: entries)
    }

    /// The templates, in the order they are offered. The first is the standard set.
    public static let all: [ReactionTemplate] = [
        ReactionTemplate("standard", "Standard", [.like, .love, .favorite, .readLater, .funny]),
        ReactionTemplate("like-and-love", "Like and Love", [.like, .love]),
        ReactionTemplate("grades", "Five Grades", [.nice, .like, .love, .favorite, .treasure]),
        ReactionTemplate("for-and-against", "For and Against", [.love, .like, .meh, .dislike, .awful]),
        ReactionTemplate("feelings", "Feelings", [.like, .love, .funny, .wow, .sad, .angry]),
        ReactionTemplate("purposes", "Kept for Later", [.readLater, .watchLater, .reference, .inspiration, .toDo, .toBuy]),
        // What is worth bringing up again though it is against something: proof, a
        // friend to tease, a thing too strange to lose.
        ReactionTemplate("verdicts", "Verdicts", [.receipts, .clown, .cursed, .cap, .redFlag, .iconic, .fThis]),
        ReactionTemplate("topics", "Topics", [.music, .recipes, .travel, .art, .books, .films, .games, .code, .news]),
        ReactionTemplate("animals", "Animals", [.cat, .dog, .rabbit, .fox, .bear, .panda, .frog, .owl, .monkey]),
        ReactionTemplate("astrology", "Astrology", [.sun, .moon, .rising, .fire, .earth, .air, .water, .retrograde, .manifest]),
    ]

    /// The template with an identifier, or nil when there is none.
    public static func template(identifiedBy identifier: String) -> ReactionTemplate? {
        all.first { $0.id == identifier }
    }
}
