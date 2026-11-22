import Foundation
import Testing
@testable import LikeButtonCore

/// What a set says of who chose it, and the address a set is told by.
@Suite struct ReactionStyleTests {
    private func style(_ identifiers: String..., customCount: Int = 0) throws -> ReactionStyle {
        let entries = try identifiers.map { try #require(ReactionRegistry.entry(identifiedBy: $0)) }
        return ReactionStyle(of: ReactionSet(entries: entries, customCount: customCount))
    }

    @Test func aButtonIsNamedForTheMeaningMostOfItsReactionsHave() throws {
        #expect(try style("cat", "dog", "heart").title == "The Zookeeper")
        #expect(try style("aries", "moon", "heart").title == "The Stargazer")
        #expect(try style("music", "art", "heart").title == "The Collector")
        #expect(try style("bookmark", "to-do", "heart").title == "The Planner")
        #expect(try style("bait", "slop", "heart").title == "The Skeptic")
        #expect(try style("laugh", "sad", "heart").title == "The Open Book")
        // Half is not most.
        #expect(try style("cat", "dog", "heart", "thumbs-up", "star").title == "The Enthusiast")
        #expect(try style("cat", "dog", "heart", "thumbs-up").title == "The Enthusiast")
    }

    @Test func otherwiseItIsNamedForHowItSaysYesAndNo() throws {
        #expect(try style("thumbs-up", "meh", "dislike").title == "The Critic")
        #expect(try style("thumbs-up", "heart").title == "The Minimalist")
        #expect(try style("nice", "thumbs-up", "heart", "star", "laugh").title == "The Connoisseur")
        #expect(try style("thumbs-up", "heart", "laugh", "bookmark").title == "The Enthusiast")
        #expect(try style("thumbs-up", "heart", "dislike", "laugh").title == "The Judge")
        #expect(try style("laugh", "bookmark", "bait", "cat").title == "The Generalist")
    }

    @Test func aButtonMostlyOfAPersonsOwnMakingIsNamedForThat() throws {
        #expect(try style().title == "The Blank Slate")
        #expect(try style().lines.isEmpty)
        #expect(try style(customCount: 3).title == "The Original")
        #expect(try style("thumbs-up", customCount: 4).title == "The Original")
        // As many of the registry's as of their own is not mostly their own.
        #expect(try style("thumbs-up", "heart", "star", customCount: 3).title == "The Enthusiast")
    }

    @Test func theLinesSayWhatTheButtonHoldsAndNameNothingOfAPersonsOwn() throws {
        #expect(try style("thumbs-up", "heart", "star", "bookmark", "laugh").lines == [
            "3 ways to say yes and none to say no.", "Also 1 feeling and 1 purpose.",
        ])
        #expect(try style("middle-finger", "thumbs-up", "bait", customCount: 2).lines == [
            "1 way to say yes, 1 to say no.", "Also 1 verdict.", "Plus 2 made by hand.",
        ])
        #expect(try style("dislike").lines == ["No way to say yes, 1 to say no."])
        #expect(try style("laugh", "bookmark", "bait", "music", "cat", "aries").lines == [
            "No way to say yes or no.", "Also 1 feeling, 1 purpose, 1 verdict, 1 topic, 1 animal and 1 from astrology.",
        ])
        #expect(try style(customCount: 1).lines == ["Plus 1 made by hand."])
    }

    /// The sets the page's script is held to as well (`PageTests/reactionSet.test.js`).
    private struct Fixtures: Decodable {
        struct Case: Decodable {
            let code: String
            let titles: [String]
            let customCount: Int
            let style: String
            let lines: [String]
            let applicationAddress: String
        }

        let sets: [Case]
        let notCodes: [String]
    }

    @Test func theSetsThePageIsHeldToAreReadAndDescribedAlikeHere() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "PageTests/reactionSets.json")
        let fixtures = try JSONDecoder().decode(Fixtures.self, from: Data(contentsOf: file))
        #expect(fixtures.sets.count >= 20)
        for fixture in fixtures.sets {
            let set = try #require(ReactionSet(code: fixture.code), "\(fixture.code)")
            #expect(set.entries.map(\.reaction.title) == fixture.titles, "\(fixture.code)")
            #expect(set.customCount == fixture.customCount, "\(fixture.code)")
            let style = ReactionStyle(of: set)
            #expect(style.title == fixture.style, "\(fixture.code)")
            #expect(style.lines == fixture.lines, "\(fixture.code)")
            #expect(set.applicationAddress == fixture.applicationAddress, "\(fixture.code)")
            let offered = ReactionSet(applicationAddress: try #require(URL(string: fixture.applicationAddress)))
            #expect(offered == set, "\(fixture.code)")
        }
        #expect(fixtures.notCodes.count >= 20)
        for text in fixtures.notCodes {
            #expect(ReactionSet(code: text) == nil, "\(text.debugDescription)")
        }
        // Every template is among them, so each is named on the page as it is here.
        let codes = Set(fixtures.sets.map(\.code))
        for template in ReactionTemplate.all {
            #expect(codes.contains(template.set.code), "\(template.id)")
        }
    }

    @Test func aSetIsToldByThePagesAddressWithItsCodeAfterTheHash() throws {
        let page = try #require(URL(string: "https://example.com/button/"))
        let set = ReactionSet(entries: ReactionSet.standard.entries, customCount: 2)
        let address = set.address(onPageAt: page)
        #expect(address.absoluteString == "https://example.com/button/#set=1.2.1.2.3.4.5")
        #expect(ReactionSet(address: address) == set)
        // Whatever followed the hash before is replaced, and a query is kept.
        let other = try #require(URL(string: "https://example.com/button/?from=card#install"))
        #expect(set.address(onPageAt: other).absoluteString == "https://example.com/button/?from=card#set=1.2.1.2.3.4.5")

        for text in ["https://example.com/button/", "https://example.com/button/#install", "https://example.com/button/#set=", "https://example.com/button/?set=1.0.1", "https://example.com/button/#set=1.0.x"] {
            #expect(ReactionSet(address: try #require(URL(string: text))) == nil, "\(text)")
        }
    }

    @Test func aSetIsOfferedToTheApplicationByAnAddressOfItsOwnScheme() throws {
        let set = ReactionSet(entries: ReactionSet.standard.entries, customCount: 2)
        #expect(set.applicationAddress == "universal-like-button://set/1.2.1.2.3.4.5")
        // A scheme is read whatever its case, as a browser may write it.
        #expect(ReactionSet(applicationAddress: try #require(URL(string: "Universal-Like-Button://set/1.2.1.2.3.4.5"))) == set)
        // A number no entry has is left out, as in any code.
        let later = ReactionSet(applicationAddress: try #require(URL(string: "universal-like-button://set/1.0.1.9999")))
        #expect(later?.entries.map(\.id) == ["thumbs-up"])

        let none = [
            "universal-like-button://set/", "universal-like-button://set", "universal-like-button://set/1.0.x",
            "universal-like-button://set/2.0.1", "universal-like-button://set/1.0.1/2", "universal-like-button://save/1.0.1",
            "universal-like-button://SET/1.0.1", "universal-like-button:1.0.1", "universal-like-button:///1.0.1",
            "universal-like-button://set?1.0.1", "universal-like-button://set#set=1.0.1",
            "https://set/1.0.1", "like-button://set/1.0.1", "file:///set/1.0.1",
        ]
        for text in none {
            #expect(ReactionSet(applicationAddress: try #require(URL(string: text))) == nil, "\(text)")
        }
    }

    @Test func textAPersonCopiedTellsASetAsACodeOrEitherAddress() {
        let set = ReactionSet(entries: ReactionSet.standard.entries, customCount: 2)
        let telling = [
            "1.2.1.2.3.4.5", "  1.2.1.2.3.4.5\n", "https://example.com/button/#set=1.2.1.2.3.4.5",
            "\thttps://example.com/#set=1.2.1.2.3.4.5 ", "universal-like-button://set/1.2.1.2.3.4.5",
            "http://localhost:8000/index.html?from=card#set=1.2.1.2.3.4.5",
        ]
        for text in telling {
            #expect(ReactionSet(text: text) == set, "\(text.debugDescription)")
        }
        let none = [
            "", "   ", "Like, Love", "https://example.com/", "https://example.com/#install", "https://example.com/?set=1.0.1",
            "see https://example.com/#set=1.0.1", "1.0.1 and more", "universal-like-button://save/1.0.1", "2.0.1",
            "https://example.com/#set=1.0.1" + String(repeating: ".1", count: 1100),
            String(repeating: " ", count: 10) + String(repeating: "x", count: 3000),
        ]
        for text in none {
            #expect(ReactionSet(text: text) == nil, "\(text.debugDescription)")
        }
    }

    @Test func noAddressIsOfferedUntilThePageIsPublishedAndThenASecureOne() {
        // The page is not published (`docs/release.js` names no addresses). When it
        // is, this is where the application learns of it.
        if let page = ReactionSet.publishedPageAddress {
            #expect(page.scheme == "https")
        }
    }
}
