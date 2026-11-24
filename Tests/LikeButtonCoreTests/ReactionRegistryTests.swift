import Foundation
import Testing
@testable import LikeButtonCore

/// The registry of reactions: that every entry can be a store's reaction, that an
/// entry's number and identifier stay its own, and how entries are found.
@Suite struct ReactionRegistryTests {
    private let entries = ReactionRegistry.entries

    @Test func everyNumberIsOneEntrysForGood() {
        // A set's code names an entry by its number, and codes are kept in addresses
        // people have passed on. So a pair here is never changed or taken away, and a
        // new entry is a new pair with the next number.
        let numbered = entries.sorted { $0.number < $1.number }.map { "\($0.number) \($0.id)" }
        #expect(numbered == [
            "1 thumbs-up", "2 heart", "3 star", "4 bookmark", "5 laugh", "6 nice",
            "7 treasure", "8 meh", "9 dislike", "10 awful", "11 f-this", "12 sad",
            "13 wow", "14 angry", "15 cringe", "16 cute", "17 interesting", "18 watch-later",
            "19 reference", "20 inspiration", "21 to-do", "22 to-buy", "23 to-share", "24 bait",
            "25 slop", "26 ads", "27 receipts", "28 red-flag", "29 cursed", "30 applause",
            "31 fire", "32 100", "33 mind-blown", "34 celebrate", "35 thanks", "36 clown",
            "37 music", "38 recipes", "39 travel", "40 art", "41 cat", "42 dog",
            "43 rabbit", "44 fox", "45 bear", "46 panda", "47 frog", "48 owl",
            "49 monkey", "50 unicorn", "51 goat", "52 snake", "53 aries", "54 taurus",
            "55 gemini", "56 cancer", "57 leo", "58 virgo", "59 libra", "60 scorpio",
            "61 sagittarius", "62 capricorn", "63 aquarius", "64 pisces", "65 gorgeous", "66 agreed",
            "67 respect", "68 winner", "69 boring", "70 crying", "71 moved", "72 scary",
            "73 tasty", "74 calm", "75 heartbreak", "76 nostalgia", "77 gift-ideas", "78 listen-later",
            "79 to-try", "80 cap", "81 garbage", "82 iconic", "83 photos", "84 films",
            "85 news", "86 code", "87 games", "88 work", "89 books", "90 fashion",
            "91 home", "92 fitness", "93 money", "94 science", "95 sports", "96 garden",
            "97 quotes", "98 memes", "99 raccoon", "100 wolf", "101 lion", "102 tiger",
            "103 penguin", "104 shark", "105 pig", "106 cow", "107 horse", "108 mouse",
            "109 hamster", "110 koala", "111 sloth", "112 otter", "113 hedgehog", "114 bee",
            "115 turtle", "116 octopus", "117 whale", "118 dolphin", "119 duck", "120 chicken",
            "121 bat", "122 rat", "123 skunk", "124 dinosaur", "125 dragon", "126 crab",
            "127 sheep", "128 elephant", "129 fish", "130 spider", "131 deer", "132 sun",
            "133 moon", "134 rising", "135 retrograde", "136 manifest", "137 full-moon", "138 earth",
            "139 air", "140 water", "141 tarot", "142 aligned",
        ])
        for entry in entries {
            #expect(ReactionRegistry.entry(numbered: entry.number) == entry)
            #expect(ReactionRegistry.entry(identifiedBy: entry.id) == entry)
        }
        #expect(ReactionRegistry.entry(numbered: 0) == nil)
        #expect(ReactionRegistry.entry(numbered: entries.count + 1) == nil)
        #expect(ReactionRegistry.entry(identifiedBy: "zebra") == nil)
    }

    @Test func thePagesCopyOfTheRegistryIsTheRegistry() throws {
        // The web page draws a set from its code, so it holds each entry's number,
        // emoji, title and meaning (`docs/reactionRegistry.js`).
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "docs/reactionRegistry.js")
        let source = try String(contentsOf: file, encoding: .utf8)
        var held: [String] = []
        for line in source.split(whereSeparator: \.isNewline) {
            guard let match = line.wholeMatch(of: /\s*\[(\d+), "([^"]+)", "([^"]+)", "([a-z]+)"\],/) else { continue }
            held.append("\(match.1) \(match.2) \(match.3) \(match.4)")
        }
        let registry = entries.sorted { $0.number < $1.number }.map {
            "\($0.number) \($0.reaction.emoji ?? "") \($0.reaction.title) \($0.meaning.rawValue)"
        }
        #expect(held == registry)
    }

    @Test func theFirstFiveNumbersAreTheStandardReactions() {
        #expect((1...5).map { ReactionRegistry.entry(numbered: $0)?.reaction } == Reaction.standard)
    }

    @Test func noTwoEntriesShareAnIdentifierATitleOrAnEmoji() {
        #expect(Set(entries.map(\.id)).count == entries.count)
        #expect(Set(entries.map { PortableFileName.composed($0.reaction.title).lowercased() }).count == entries.count)
        #expect(Set(entries.compactMap(\.reaction.emoji)).count == entries.count)
        // Nor has an entry the emoji of the record of an external reaction.
        #expect(Set(entries.compactMap(\.reaction.emoji)).isDisjoint(with: ExternalReaction.allCases.map(\.emoji)))
        #expect(Set(entries.map(\.id.rawValue)).isDisjoint(with: ExternalReaction.allCases.map(\.rawValue)))
    }

    @Test func everyEntryIsAReactionAStoreAccepts() {
        for entry in entries {
            let reaction = entry.reaction
            #expect(ReactionProblem.of(emoji: reaction.emoji, title: reaction.title, among: []) == nil, "\(reaction.title)")
            #expect(ReactionIconSet.contains(reaction.icon.name), "\(reaction.icon.name)")
            #expect(!reaction.isExternal)
            // Its folder's name is read back as its emoji and title.
            let parsed = Reaction.parse(folderName: reaction.folderName)
            #expect(parsed.emoji == reaction.emoji && parsed.emoji != nil, "\(reaction.folderName)")
            #expect(parsed.title == reaction.title, "\(reaction.folderName)")
        }
    }

    @Test func anEntrysIdentifierIsTheOneAStoreMakesFromItsTitle() {
        // So a folder named for an entry in the Finder is read as that entry.
        for entry in entries {
            var used = Set<ReactionID>()
            #expect(UniqueNameAllocator.reactionIdentifier(title: entry.reaction.title, used: &used) == entry.id)
        }
    }

    @Test func theEntriesAreInTheOrderOfTheirMeaningsAndGradesRise() {
        let order = ReactionMeaning.allCases
        #expect(entries.map { order.firstIndex(of: $0.meaning)! } == entries.map { order.firstIndex(of: $0.meaning)! }.sorted())
        for meaning in order {
            let grades = entries.filter { $0.meaning == meaning }.map(\.grade)
            if meaning == .approval || meaning == .disapproval {
                let known = grades.compactMap { $0 }
                #expect(known.count == grades.count, "\(meaning)")
                #expect(known == known.sorted(), "\(meaning)")
                #expect(known.allSatisfy { (1...5).contains($0) }, "\(meaning)")
            } else {
                #expect(grades.allSatisfy { $0 == nil }, "\(meaning)")
            }
            #expect(!grades.isEmpty, "\(meaning)")
        }
    }

    @Test func theCommonEntriesAreAsManyAsCanBeLookedOverAndHoldEveryMeaning() {
        let common = ReactionRegistry.common
        #expect((40...64).contains(common.count), "\(common.count)")
        #expect(common == entries.filter(\.isCommon))
        for meaning in ReactionMeaning.allCases {
            #expect(common.contains { $0.meaning == meaning }, "\(meaning)")
        }
        #expect(Reaction.standard.allSatisfy { standard in common.contains { $0.reaction == standard } })
        // The twelve signs of the zodiac, in their order, and a dozen animals.
        #expect(common.filter { $0.meaning == .astrology }.map(\.reaction.title) == [
            "Aries", "Taurus", "Gemini", "Cancer", "Leo", "Virgo", "Libra", "Scorpio", "Sagittarius", "Capricorn", "Aquarius", "Pisces",
        ])
        #expect(common.filter { $0.meaning == .animal }.count == 12)
    }

    @Test func fewWaysToBeAgainstAreShownBeforeAnySearch() {
        // People seldom keep what they dislike. What is shown unasked is what has an
        // appeal all the same: proof, a thing to tease a friend with, a strange thing.
        let common = ReactionRegistry.common
        #expect(common.filter { $0.meaning == .disapproval }.map(\.reaction.title) == ["F This"])
        #expect(common.filter { $0.meaning == .verdict }.map(\.reaction.title) == ["Receipts", "Cursed", "Clown"])
        // The rest are in the registry still, and found by searching.
        for identifier: ReactionID in ["meh", "dislike", "awful", "bait", "slop", "ads", "red-flag"] {
            let entry = ReactionRegistry.entry(identifiedBy: identifier)
            #expect(entry?.isCommon == false, "\(identifier)")
            #expect(ReactionRegistry.search(entry?.reaction.title ?? "").first == entry, "\(identifier)")
        }
        // Entry 11 is found by what its emoji is called as well as by its title.
        #expect(ReactionRegistry.search("middle finger").map(\.id) == ["f-this"])
        #expect(ReactionRegistry.search("f this").map(\.id) == ["f-this"])
    }

    @Test func aSearchFindsEntriesByWordsBeginningWithEachWordOfIt() {
        func found(_ text: String) -> [ReactionID] { ReactionRegistry.search(text).map(\.id) }
        #expect(found("") == entries.map(\.id))
        #expect(found("   ") == entries.map(\.id))
        // By title, whatever the case, and by the beginning of a word of it.
        #expect(found("CAT") == ["cat"])
        #expect(found("read la") == ["bookmark"])
        #expect(found("later") == ["bookmark", "watch-later", "listen-later"])
        // Not by letters inside a word: "art" finds "article", and not "heart".
        #expect(found("art") == ["art", "news"])
        // By a keyword, after those found by their title.
        #expect(found("fish") == ["fish", "pisces"])
        #expect(found("goat") == ["goat", "capricorn"])
        #expect(found("fire") == ["fire", "aries", "leo", "sagittarius"])
        #expect(found("clickbait") == ["bait"])
        // By every word given.
        #expect(found("water sign") == ["cancer", "scorpio", "pisces", "water"])
        #expect(found("cat dog").isEmpty)
        #expect(found("zebra").isEmpty)
        // By meaning.
        #expect(found("animal") == entries.filter { $0.meaning == .animal }.map(\.id))
        #expect(found("zodiac") == entries.filter { $0.meaning == .astrology }.map(\.id))
        // By the emoji itself, with or without the mark that says how it is drawn.
        #expect(found("🐱") == ["cat"])
        #expect(found("❤️") == ["heart"])
        #expect(found("❤") == ["heart"])
        // An entry beyond the common ones is found as any other.
        #expect(found("raccoon") == ["raccoon"])
        #expect(ReactionRegistry.entry(identifiedBy: "raccoon")?.isCommon == false)
    }

    @Test func aStoresReactionIsAnEntryWhileItKeepsTheEntrysEmojiAndTitle() throws {
        let love = try #require(ReactionRegistry.entry(identifiedBy: "heart"))
        #expect(ReactionRegistry.entry(of: love.reaction) == love)

        // How it is drawn changes nothing, and neither does the case of its title.
        var drawn = love.reaction
        drawn.icon = ReactionIcon(name: "music", tint: .purple)
        drawn.hasImage = true
        drawn.title = "love"
        #expect(ReactionRegistry.entry(of: drawn) == love)

        var renamed = love.reaction
        renamed.title = "Someone"
        #expect(ReactionRegistry.entry(of: renamed) == nil)

        var redrawn = love.reaction
        redrawn.emoji = "💔"
        #expect(ReactionRegistry.entry(of: redrawn) == nil)

        var bare = love.reaction
        bare.emoji = nil
        #expect(ReactionRegistry.entry(of: bare) == nil)

        let external = Reaction(id: "heart", emoji: "❤️", title: "Love", icon: love.reaction.icon, externalIdentifier: "x-like")
        #expect(ReactionRegistry.entry(of: external) == nil)

        let own = Reaction(id: "zebra", emoji: "🦓", title: "Zebra", icon: love.reaction.icon)
        #expect(ReactionRegistry.entry(of: own) == nil)
    }
}
