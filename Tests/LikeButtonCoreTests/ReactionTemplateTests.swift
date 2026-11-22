import Foundation
import Testing
@testable import LikeButtonCore

/// The templates: that each is a set a button can hold, and gives a store its reactions.
@Suite struct ReactionTemplateTests {
    @Test func theFirstTemplateIsTheStandardSet() {
        #expect(ReactionTemplate.all.first?.set == .standard)
        #expect(ReactionTemplate.template(identifiedBy: "standard")?.set == .standard)
        #expect(ReactionTemplate.template(identifiedBy: "zebra") == nil)
    }

    @Test func noTwoTemplatesShareAnIdentifierATitleOrASet() {
        let templates = ReactionTemplate.all
        #expect(Set(templates.map(\.id)).count == templates.count)
        #expect(Set(templates.map(\.title)).count == templates.count)
        #expect(Set(templates.map(\.set.code)).count == templates.count)
    }

    @Test func everyTemplateIsEntriesAButtonHoldsAndNoneIsRude() {
        for template in ReactionTemplate.all {
            #expect((1...Reaction.maximumCount).contains(template.set.entries.count), "\(template.id)")
            #expect(template.set.customCount == 0, "\(template.id)")
            #expect(template.set.entries.allSatisfy { !$0.isCoarse }, "\(template.id)")
        }
    }

    @Test func theTemplatesOfAnimalsAndOfAstrologyHoldNothingElse() throws {
        let animals = try #require(ReactionTemplate.template(identifiedBy: "animals"))
        #expect(animals.set.entries.count == Reaction.maximumCount)
        #expect(animals.set.entries.allSatisfy { $0.meaning == .animal })

        let astrology = try #require(ReactionTemplate.template(identifiedBy: "astrology"))
        #expect(astrology.set.entries.map(\.reaction.title) == ["Sun", "Moon", "Rising", "Fire", "Earth", "Air", "Water", "Retrograde", "Manifest"])
    }

    @Test func aNewStoreGivenATemplateHoldsItsReactionsAndNoOthers() throws {
        for template in ReactionTemplate.all {
            let temporary = try TemporaryStore()
            try temporary.store.apply(template.set)
            #expect(temporary.store.reactions() == template.set.entries.map(\.reaction), "\(template.id)")
            #expect(ReactionSet(of: temporary.store.reactions()) == template.set, "\(template.id)")
            #expect(temporary.store.reactionsIfPrepared() != nil, "\(template.id)")
        }
    }
}
