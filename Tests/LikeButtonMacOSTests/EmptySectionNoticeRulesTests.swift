import Foundation
import LikeButtonCore
import LikeButtonHost
import Testing
@testable import LikeButtonMacOS

@MainActor
@Suite struct EmptySectionNoticeRulesTests {
    @Test func theNoticesOfEmptySectionsAreThoseThePageShows() throws {
        struct EmptyNoticeRules: Decodable {
            struct Notice: Decodable {
                let title: String
                let description: String
            }

            struct ReactionNotice: Decodable {
                let reactionId: String
                let title: String
                let description: String
            }

            struct KindNotice: Decodable {
                let id: String
                let title: String
                let emptyTitle: String
                let description: String
            }

            struct EmptyNotices: Decodable {
                let all: Notice
                let reaction: ReactionNotice
                let kinds: [KindNotice]
            }

            let emptyNotices: EmptyNotices
        }

        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(contentsOf: repository.appending(path: "TestSupport/storeRules.json"))
        let rules = try JSONDecoder().decode(EmptyNoticeRules.self, from: data).emptyNotices

        let lookupReaction: (ReactionID) -> Reaction? = { identifier in
            Reaction.standard.first { $0.id == identifier }
        }

        let allNotice = EmptySectionNotice(of: .all, reaction: lookupReaction)
        #expect(allNotice.title == rules.all.title)
        #expect(allNotice.description == rules.all.description)

        let reactionNotice = EmptySectionNotice(of: .reaction(ReactionID(rules.reaction.reactionId)), reaction: lookupReaction)
        #expect(reactionNotice.title == rules.reaction.title)
        #expect(reactionNotice.description == rules.reaction.description)

        let swiftKinds = ItemKind.allCases
        #expect(rules.kinds.count == swiftKinds.count)
        for (kindSpec, kind) in zip(rules.kinds, swiftKinds) {
            #expect(kindSpec.id == kind.rawValue)
            #expect(kindSpec.title == kind.title)
            let kindNotice = EmptySectionNotice(of: .kind(kind), reaction: lookupReaction)
            #expect(kindNotice.title == kindSpec.emptyTitle)
            #expect(kindNotice.description == kindSpec.description)
        }
    }
}
