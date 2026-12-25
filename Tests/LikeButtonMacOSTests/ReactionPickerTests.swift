import AppKit
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

/// The choosing of a button's reactions: where it starts, what can be chosen, what
/// it says, and what it gives the store.
@MainActor
@Suite struct ReactionPickerTests {
    /// A catalog over a temporary store, read as the application reads it: by the session
    /// of the history, whose readings bring how many items each reaction holds.
    @MainActor
    private final class Fixture {
        let temporaryStore: TemporaryStore
        let catalog: ReactionCatalog
        let history: History
        var store: ItemStore { temporaryStore.store }

        init() async throws {
            temporaryStore = try TemporaryStore()
            catalog = ReactionCatalog(store: temporaryStore.store, settings: temporaryStore.settings)
            history = History(store: temporaryStore.store, catalog: catalog)
            await history.waitUntilShown()
        }

        /// Puts a file in a reaction's folder, so the reaction holds an item.
        func keepSomething(in identifier: ReactionID) throws {
            let reaction = try #require(store.reactions().first { $0.id == identifier })
            try Data("kept".utf8).write(to: store.folder(of: reaction).appending(path: "note.txt"))
        }

        /// Reads the store again, as the application does when its folder changes, and
        /// waits for what the reading brings.
        func read() async {
            history.reload()
            await history.waitUntilShown()
        }

        /// Waits for the reading an edit of the catalog asked for.
        func waitUntilRead() async {
            await history.waitUntilShown()
        }
    }

    private func entry(_ identifier: ReactionID) throws -> ReactionRegistry.Entry {
        try #require(ReactionRegistry.entry(identifiedBy: identifier))
    }

    @Test func aStoreAsItWasMadeStartsAtTheTemplatesWithNothingChosen() async throws {
        let fixture = try await Fixture()
        let picker = ReactionPicker(catalog: fixture.catalog)
        #expect(picker.storeIsUntouched)
        #expect(picker.stage == .templates)
        #expect(picker.chosen.isEmpty)
        #expect(picker.cells.isEmpty)
        #expect(!picker.canApply)
        #expect(picker.prompt == "Take a set as it is, change it afterwards, or choose every reaction yourself.")
        #expect(picker.summary == "Until you choose, the button has Like, Love, Favorite, Read Later and Funny.")

        // Choosing every reaction oneself is a choice made, and starts from nothing.
        picker.chooseFreely()
        #expect(picker.stage == .entries)
        #expect(picker.chosen.isEmpty)
        #expect(picker.prompt == "Start with how you say yes: Like, Love, or both.")
        #expect(ReactionRegistry.entries.filter(picker.isSuggested).map(\.id) == ["thumbs-up", "heart"])
        #expect(!picker.apply())
        #expect(fixture.store.reactions() == Reaction.standard)
    }

    @Test func pickerWaitsForSessionCountsBeforeOfferingAnUntouchedStore() async throws {
        let temporary = try TemporaryStore()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        // Opened before the session's first reading has come, as it may be at launch.
        let history = History(store: temporary.store, catalog: catalog)
        let picker = ReactionPicker(catalog: catalog)

        #expect(picker.isLoadingCounts)
        #expect(!picker.storeIsUntouched)
        #expect(!picker.canApply)
        #expect(!picker.canChoose(try entry("heart")))

        await history.waitUntilShown()
        picker.countsDidLoad()
        #expect(picker.storeIsUntouched)
        #expect(picker.stage == .templates)
    }

    @Test func aPersonIsEncouragedToBeginWithLikeOrLoveAndNotHeldToIt() async throws {
        let fixture = try await Fixture()
        let picker = ReactionPicker(catalog: fixture.catalog)
        picker.chooseFreely()

        picker.toggle(try entry("heart"))
        #expect(picker.chosen.map(\.id) == ["heart"])
        // With a way to approve, nothing more is marked out.
        #expect(!ReactionRegistry.entries.contains(where: picker.isSuggested))
        #expect(picker.prompt == "Now what else would you reach for? A way to say no, a feeling, something to keep for later. 8 more fit.")

        picker.toggle(try entry("bait"))
        #expect(picker.prompt == "The first is where the clipboard shortcut saves. 7 more fit.")
        #expect(picker.cells.map(\.reaction.title) == ["Love", "Bait"])
        #expect(picker.cells.allSatisfy { $0.entry != nil })

        // Taken back, Love is offered again, and a button without it is still one.
        picker.toggle(try entry("heart"))
        #expect(picker.chosen.map(\.id) == ["bait"])
        #expect(picker.isSuggested(try entry("heart")))
        #expect(picker.prompt == "Most buttons have a Like or a Love. Yours does not have to. 8 more fit.")
        #expect(picker.canApply)
    }

    @Test func whatIsChosenIsGivenToTheStoreAndTheButtonHasItAfterwards() async throws {
        let fixture = try await Fixture()
        let picker = ReactionPicker(catalog: fixture.catalog)
        picker.chooseFreely()
        for identifier: ReactionID in ["dislike", "thumbs-up", "bait"] { picker.toggle(try entry(identifier)) }
        #expect(picker.summary == "Adds 2 reactions. Removes 4 that hold nothing.")
        #expect(picker.canApply)

        #expect(picker.apply())
        #expect(fixture.store.reactions().map(\.id) == ["dislike", "thumbs-up", "bait"])
        #expect(fixture.catalog.reactions.map(\.id) == ["dislike", "thumbs-up", "bait"])
        #expect(fixture.catalog.lastProblem == nil)

        // Opened again, once the store is read, it starts from what the button has, at the entries.
        await fixture.waitUntilRead()
        picker.begin()
        #expect(!picker.storeIsUntouched)
        #expect(picker.stage == .entries)
        #expect(picker.chosen.map(\.id) == ["dislike", "thumbs-up", "bait"])
        #expect(picker.summary == "The button already has these reactions.")
        #expect(!picker.canApply)

        // One added says so of one.
        picker.toggle(try entry("cat"))
        #expect(picker.summary == "Adds 1 reaction.")
    }

    @Test func aTemplateIsTakenInPlaceOfWhatWasChosenAndCanBeChangedAfterwards() async throws {
        let fixture = try await Fixture()
        let picker = ReactionPicker(catalog: fixture.catalog)
        picker.chooseFreely()
        picker.toggle(try entry("heart"))
        picker.showTemplates()
        #expect(picker.stage == .templates)

        let animals = try #require(ReactionTemplate.template(identifiedBy: "animals"))
        picker.take(animals)
        #expect(picker.stage == .entries)
        #expect(picker.chosen == animals.set.entries)
        #expect(picker.cells.count == Reaction.maximumCount)
        #expect(picker.remainingCount == 0)
        #expect(picker.isFull)
        #expect(picker.prompt == "The button is full. Take one off to put another on.")

        // A full button takes no more until one is taken off.
        let love = try entry("heart")
        #expect(!picker.canChoose(love))
        picker.toggle(love)
        #expect(picker.chosen == animals.set.entries)
        picker.toggle(try entry("monkey"))
        #expect(picker.canChoose(love))
        picker.toggle(love)
        #expect(picker.chosen.map(\.id) == ["cat", "dog", "rabbit", "fox", "bear", "panda", "frog", "owl", "heart"])

        #expect(picker.apply())
        #expect(fixture.store.reactions().map(\.id) == picker.chosen.map(\.id))
    }

    @Test func anEntryBeyondTheCommonOnesIsShownWhileItIsChosen() async throws {
        let fixture = try await Fixture()
        let picker = ReactionPicker(catalog: fixture.catalog)
        func shown(_ meaning: ReactionMeaning) -> [ReactionID] {
            picker.sections.first { $0.meaning == meaning }?.entries.map(\.id) ?? []
        }
        #expect(picker.sections.map(\.meaning) == ReactionMeaning.allCases)
        #expect(picker.sections.flatMap(\.entries) == ReactionRegistry.common)
        #expect(!shown(.astrology).contains("sun"))

        picker.take(try #require(ReactionTemplate.template(identifiedBy: "astrology")))
        // The signs, then what the template holds beyond them, in the registry's order. Fire is an approval.
        #expect(shown(.astrology).count == 20)
        #expect(shown(.astrology).suffix(8) == ["sun", "moon", "rising", "retrograde", "manifest", "earth", "air", "water"])
        #expect(shown(.approval).contains("fire"))
        #expect(Set(picker.chosen.map(\.id)).isSubset(of: Set(picker.sections.flatMap(\.entries).map(\.id))))
    }

    @Test func aSearchFindsTheRestAndReturnChoosesTheFirstFound() async throws {
        let fixture = try await Fixture()
        let picker = ReactionPicker(catalog: fixture.catalog)
        picker.chooseFreely()
        #expect(picker.found == nil)
        picker.searchText = "   "
        #expect(picker.found == nil)

        picker.searchText = "racc"
        #expect(picker.found?.map(\.id) == ["raccoon"])
        picker.chooseFirstFound()
        #expect(picker.chosen.map(\.id) == ["raccoon"])
        #expect(picker.searchText.isEmpty)
        #expect(picker.sections.first { $0.meaning == .animal }?.entries.contains { $0.id == "raccoon" } == true)

        // What is already chosen is not taken back by Return, and nothing found is nothing done.
        picker.searchText = "raccoon"
        picker.chooseFirstFound()
        #expect(picker.chosen.map(\.id) == ["raccoon"])
        #expect(picker.searchText == "raccoon")
        picker.searchText = "zebra"
        #expect(picker.found?.isEmpty == true)
        picker.chooseFirstFound()
        #expect(picker.chosen.map(\.id) == ["raccoon"])

        // Going to the templates ends the search.
        picker.showTemplates()
        #expect(picker.searchText.isEmpty)
    }

    @Test func whatHoldsItemsOrIsThePersonsOwnStaysAndTakesItsRoom() async throws {
        let fixture = try await Fixture()
        try fixture.keepSomething(in: "star")
        let zebra = try fixture.store.addReaction(emoji: "🦓", title: "Zebra", icon: ReactionIcon(name: "paw", tint: .gray)).id
        await fixture.read()
        let picker = ReactionPicker(catalog: fixture.catalog)

        // The store has been used, so the choosing starts from what the button has.
        #expect(!picker.storeIsUntouched)
        #expect(picker.stage == .entries)
        #expect(picker.chosen.map(\.id) == ["thumbs-up", "heart", "star", "bookmark", "laugh"])
        #expect(picker.cells.map(\.reaction.id) == ["thumbs-up", "heart", "star", "bookmark", "laugh", zebra])
        #expect(picker.cells.last?.entry == nil)
        #expect(picker.summary == "The button already has these reactions.")

        // Favorite holds an item: taken off, it stays all the same, after the chosen.
        picker.toggle(try entry("star"))
        #expect(picker.cells.map(\.reaction.id) == ["thumbs-up", "heart", "bookmark", "laugh", "star", zebra])
        #expect(picker.cells.filter { $0.entry == nil }.map(\.reaction.title) == ["Favorite", "Zebra"])
        #expect(picker.summary == "Favorite and Zebra stay.")
        #expect(picker.remainingCount == 3)

        // Three more fit beside the six, and no fourth.
        for identifier: ReactionID in ["meh", "dislike", "awful"] { picker.toggle(try entry(identifier)) }
        #expect(picker.isFull)
        #expect(!picker.canChoose(try entry("bait")))
        #expect(picker.summary == "Adds 3 reactions. Favorite and Zebra stay.")

        #expect(picker.apply())
        #expect(fixture.store.reactions().map(\.id) == ["thumbs-up", "heart", "bookmark", "laugh", "meh", "dislike", "awful", "star", zebra])
        #expect(try fixture.store.items().map(\.id) == ["⭐️ Favorite/note.txt"])
    }

    @Test func givingTheStoreTheReactionsLeadsToTheCardOfTheButton() async throws {
        let fixture = try await Fixture()
        let picker = ReactionPicker(catalog: fixture.catalog)
        #expect(!picker.canShowCard)
        picker.chooseFreely()
        for identifier: ReactionID in ["nice", "thumbs-up", "heart", "star", "meh"] { picker.toggle(try entry(identifier)) }
        #expect(!picker.canShowCard)

        #expect(picker.apply())
        await fixture.waitUntilRead()
        #expect(picker.stage == .card)
        #expect(picker.buttonSet.code == "1.0.6.1.2.3.8")
        #expect(ReactionStyle(of: picker.buttonSet).title == "The Connoisseur")
        #expect(picker.prompt.hasPrefix("This is your button as others may see it."))
        #expect(!picker.canShowCard)

        // Change… goes back to the entries with what the button has, and the card
        // can be gone to again while nothing is changed.
        picker.showEntries()
        #expect(picker.stage == .entries)
        #expect(picker.chosen.map(\.id) == ["nice", "thumbs-up", "heart", "star", "meh"])
        #expect(!picker.canApply)
        #expect(picker.canShowCard)
        picker.toggle(try entry("cat"))
        #expect(!picker.canShowCard)
        picker.toggle(try entry("cat"))
        picker.showCard()
        #expect(picker.stage == .card)
    }

    @Test func theCardTellsOfWhatAPersonMadeOnlyHowMany() async throws {
        let fixture = try await Fixture()
        try fixture.store.addReaction(emoji: "🦓", title: "Someone I Know", icon: ReactionIcon(name: "paw", tint: .gray))
        var love = try #require(fixture.store.reactions().first { $0.id == "heart" })
        love.title = "Private"
        try fixture.store.updateReaction(love)
        await fixture.read()
        let page = try #require(URL(string: "https://example.com/button/"))
        let picker = ReactionPicker(catalog: fixture.catalog, pageAddress: page)

        #expect(picker.buttonSet.entries.map(\.id) == ["thumbs-up", "star", "bookmark", "laugh"])
        #expect(picker.buttonSet.customCount == 2)
        let address = try #require(picker.address)
        #expect(address.absoluteString == "https://example.com/button/#set=1.2.1.3.4.5")
        #expect(!address.absoluteString.contains("Private") && !address.absoluteString.contains("Someone"))
        #expect(ReactionStyle(of: picker.buttonSet).lines.last == "Plus 2 made by hand.")

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        #expect(picker.copyAddress(to: pasteboard))
        #expect(pasteboard.string(forType: .string) == "https://example.com/button/#set=1.2.1.3.4.5")
        #expect(pasteboard.string(forType: .URL) == "https://example.com/button/#set=1.2.1.3.4.5")
    }

    @Test func noLinkIsOfferedWhileNoPageIsPublished() async throws {
        let fixture = try await Fixture()
        let picker = ReactionPicker(catalog: fixture.catalog, pageAddress: nil)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("kept", forType: .string)
        #expect(picker.address == nil)
        #expect(!picker.copyAddress(to: pasteboard))
        #expect(pasteboard.string(forType: .string) == "kept")
        // Matches ReactionSet.publishedPageAddress when configured.
        #expect(ReactionPicker(catalog: fixture.catalog).address == ReactionSet.publishedPageAddress.map { picker.buttonSet.address(onPageAt: $0) })
    }

    @Test func theCardIsCopiedAsAPictureOfTheSizeSitesShowALinksPictureAt() async throws {
        let fixture = try await Fixture()
        try fixture.store.addReaction(emoji: "🦓", title: "Zebra", icon: ReactionIcon(name: "paw", tint: .gray))
        await fixture.read()
        let picker = ReactionPicker(catalog: fixture.catalog, pageAddress: URL(string: "https://example.com/button/"))
        picker.take(try #require(ReactionTemplate.template(identifiedBy: "for-and-against")))
        picker.toggle(try entry("f-this"))
        picker.toggle(try entry("bait"))
        picker.toggle(try entry("sagittarius"))
        #expect(picker.apply())

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        #expect(picker.copyPicture(to: pasteboard))
        let data = try #require(pasteboard.data(forType: .png))
        let picture = try #require(NSBitmapImageRep(data: data))
        #expect(picture.pixelsWide == 1200)
        #expect(picture.pixelsHigh == 630)
        // Its corner is the card's white, whatever appearance the tests run in.
        let corner = try #require(picture.colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
        #expect(corner.redComponent > 0.98 && corner.greenComponent > 0.98 && corner.blueComponent > 0.98)
        if let directory = ProcessInfo.processInfo.environment["LIKE_BUTTON_RENDER_DIRECTORY"] {
            try data.write(to: URL(fileURLWithPath: directory, isDirectory: true).appending(path: "reaction-card.png"))
        }
    }

    // MARK: - A set someone else told

    @Test func aSharedSetIsOfferedChosenAndTheStoreIsGivenNothingUntilItIsUsed() async throws {
        let fixture = try await Fixture()
        let picker = ReactionPicker(catalog: fixture.catalog)
        #expect(picker.stage == .templates)
        let set = try #require(ReactionSet(code: "1.0.11.1.24"))

        #expect(picker.offer(set))
        #expect(picker.stage == .entries)
        #expect(picker.offered == set)
        #expect(picker.chosen.map(\.id) == ["f-this", "thumbs-up", "bait"])
        #expect(picker.prompt == "The Judge, a button shared with you. Nothing changes until you use it.")
        #expect(picker.summary == "Adds 2 reactions. Removes 4 that hold nothing.")
        // An entry beyond the common ones is shown while it is chosen, so it can be taken back.
        #expect(picker.sections.flatMap(\.entries).contains(try entry("bait")))
        #expect(fixture.store.reactions() == Reaction.standard)

        #expect(picker.apply())
        #expect(picker.stage == .card)
        #expect(picker.offered == nil)
        #expect(fixture.store.reactions().map(\.id) == ["f-this", "thumbs-up", "bait"])
    }

    @Test func aChangeToWhatWasOfferedMakesItThePersonsOwnChoosing() async throws {
        let fixture = try await Fixture()
        let picker = ReactionPicker(catalog: fixture.catalog)
        #expect(picker.offer(try #require(ReactionSet(code: "1.0.2.9"))))
        #expect(picker.prompt.hasPrefix("The Minimalist, a button shared with you."))

        picker.toggle(try entry("cat"))
        #expect(picker.offered == nil)
        #expect(picker.chosen.map(\.id) == ["heart", "dislike", "cat"])
        #expect(picker.prompt == "The first is where the clipboard shortcut saves. 6 more fit.")

        // Going back to the templates, or beginning again, ends an offer too.
        #expect(picker.offer(try #require(ReactionSet(code: "1.0.2.9"))))
        picker.showTemplates()
        #expect(picker.offered == nil)
        #expect(picker.offer(try #require(ReactionSet(code: "1.0.2.9"))))
        picker.begin()
        #expect(picker.offered == nil)
        #expect(picker.chosen.isEmpty)
    }

    @Test func whatOfASharedSetIsNotHereIsSaid() async throws {
        let fixture = try await Fixture()
        try fixture.keepSomething(in: "star")
        let zebra = try fixture.store.addReaction(emoji: "🦓", title: "Zebra", icon: ReactionIcon(name: "paw", tint: .gray)).id
        await fixture.read()
        let picker = ReactionPicker(catalog: fixture.catalog)

        // Nine animals and two the other person made: seven fit beside Favorite, which
        // holds an item, and Zebra, which is this person's own.
        let animals = try #require(ReactionTemplate.template(identifiedBy: "animals"))
        let set = ReactionSet(entries: animals.set.entries, customCount: 2)
        #expect(picker.offer(set))
        #expect(picker.chosen == Array(animals.set.entries.prefix(7)))
        #expect(picker.cells.map(\.reaction.id) == ["cat", "dog", "rabbit", "fox", "bear", "panda", "frog", "star", zebra])
        #expect(picker.prompt == "The Zookeeper, a button shared with you. Nothing changes until you use it. "
            + "2 of its reactions have no room on yours. 2 more were made by hand, and a link does not tell those.")
        #expect(picker.summary == "Adds 7 reactions. Removes 4 that hold nothing. Favorite and Zebra stay.")

        #expect(picker.offer(ReactionSet(entries: Array(animals.set.entries.prefix(8)), customCount: 1)))
        #expect(picker.prompt == "The Zookeeper, a button shared with you. Nothing changes until you use it. "
            + "One of its reactions has no room on yours. One more was made by hand, and a link does not tell those.")

        #expect(picker.apply())
        #expect(fixture.store.reactions().map(\.id) == ["cat", "dog", "rabbit", "fox", "bear", "panda", "frog", "star", zebra])
        #expect(try fixture.store.items().map(\.id) == ["⭐️ Favorite/note.txt"])
    }

    @Test func aSetWithNoEntryOfTheRegistryIsNotOffered() async throws {
        let fixture = try await Fixture()
        let picker = ReactionPicker(catalog: fixture.catalog)
        picker.chooseFreely()
        picker.toggle(try entry("heart"))
        for code in ["1.0", "1.3", "1.0.9999"] {
            #expect(!picker.offer(try #require(ReactionSet(code: code))), "\(code)")
        }
        #expect(picker.offered == nil)
        #expect(picker.chosen.map(\.id) == ["heart"])
    }

    @Test func anAddressTheApplicationIsOpenedWithOffersItsSetOnlyIfThereIsSomethingToOffer() throws {
        func addresses(_ texts: [String]) throws -> [URL] {
            try texts.map { try #require(URL(string: $0)) }
        }
        let offered = ReactionPicker.setOffered(by: try addresses(["universal-like-button://set/1.2.41.42"]))
        #expect(offered == ReactionSet(code: "1.2.41.42"))
        // An address that tells no set, another kind of address, and a set with none of
        // the registry's reactions offer nothing: seen live, the last of these opened
        // the choosing afresh and put aside the one that was open.
        let nothing = [
            "universal-like-button://set/1.0.x", "universal-like-button://save/1.0.1", "universal-like-button://set/1.3",
            "universal-like-button://set/1.0", "universal-like-button://set/1.0.9999", "https://example.com/#set=1.0.1",
        ]
        #expect(ReactionPicker.setOffered(by: try addresses(nothing)) == nil)
        #expect(ReactionPicker.setOffered(by: []) == nil)
        // Of several, the first with something to offer.
        let several = try addresses(nothing + ["universal-like-button://set/1.0.2", "universal-like-button://set/1.0.1"])
        #expect(ReactionPicker.setOffered(by: several)?.entries.map(\.id) == ["heart"])
    }

    @Test func aCopiedLinkOrCodeIsTakenFromThePasteboardAndOtherTextIsNot() async throws {
        let fixture = try await Fixture()
        let picker = ReactionPicker(catalog: fixture.catalog)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        // Nothing on it, and text that tells no set.
        #expect(!picker.offerSet(from: pasteboard))
        for text in ["Like, Love", "https://example.com/#install", "https://example.com/#set=1.0", ""] {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            #expect(!picker.offerSet(from: pasteboard), "\(text)")
        }
        #expect(picker.stage == .templates)
        #expect(picker.chosen.isEmpty)

        let telling = [
            "https://example.com/button/#set=1.0.41.42", " 1.0.41.42\n", "universal-like-button://set/1.0.41.42",
        ]
        for text in telling {
            picker.begin()
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            #expect(picker.offerSet(from: pasteboard), "\(text)")
            #expect(picker.chosen.map(\.id) == ["cat", "dog"], "\(text)")
            #expect(picker.stage == .entries)
        }
        #expect(fixture.store.reactions() == Reaction.standard)
    }

    @Test func theApplicationDeclaresTheSchemeOfTheAddressesItAnswers() throws {
        // `Application/Info.plist` is written from `project.yml` when the application is built.
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "project.yml")
        let lines = try String(contentsOf: file, encoding: .utf8).split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        let schemes = try #require(lines.firstIndex(of: "CFBundleURLSchemes:"))
        #expect(lines[schemes + 1] == "- \(ReactionSet.applicationScheme)")
        // A scheme is letters, digits, "+", "-" and ".", and begins with a letter (RFC 3986).
        #expect(ReactionSet.applicationScheme.wholeMatch(of: /[a-z][a-z0-9+.-]*/) != nil)
    }

    @Test func theWindowOffersASharedButtonAmongTheTemplatesAndShowsOneOffered() async throws {
        let fixture = try await Fixture()
        let picker = ReactionPicker(catalog: fixture.catalog)
        let window = ReactionPickerWindow(picker: picker)
        defer { window.close() }
        #expect(window.picker === picker)
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()
        _ = try render(window, named: "reaction-picker-templates")

        let animals = try #require(ReactionTemplate.template(identifiedBy: "animals"))
        #expect(picker.offer(ReactionSet(entries: [try entry("f-this")] + animals.set.entries, customCount: 2)))
        content.layoutSubtreeIfNeeded()
        #expect(content.frame.size == ReactionPickerView.size)
        _ = try render(window, named: "reaction-picker-offered")
        window.appearance = NSAppearance(named: .darkAqua)
        content.layoutSubtreeIfNeeded()
        _ = try render(window, named: "reaction-picker-offered-dark")
    }

    @Test func namesAreListedAsASentenceListsThem() {
        #expect(ReactionPicker.list([]) == "")
        #expect(ReactionPicker.list(["A"]) == "A")
        #expect(ReactionPicker.list(["A", "B"]) == "A and B")
        #expect(ReactionPicker.list(["A", "B", "C"]) == "A, B and C")
    }

    @Test func theWindowIsOfOneSizeAtBothStagesAndIsDrawn() async throws {
        let fixture = try await Fixture()
        let picker = ReactionPicker(catalog: fixture.catalog)
        let window = ReactionPickerWindow(picker: picker)
        defer { window.close() }
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()
        #expect(window.title == "Choose Reactions")
        #expect(content.frame.size == ReactionPickerView.size)
        _ = try render(window, named: "reaction-picker-templates")

        picker.chooseFreely()
        picker.toggle(try entry("heart"))
        picker.toggle(try entry("meh"))
        picker.toggle(try entry("cat"))
        content.layoutSubtreeIfNeeded()
        #expect(content.frame.size == ReactionPickerView.size)
        _ = try render(window, named: "reaction-picker-entries")

        // In the dark appearance too.
        window.appearance = NSAppearance(named: .darkAqua)
        content.layoutSubtreeIfNeeded()
        _ = try render(window, named: "reaction-picker-entries-dark")

        // And at the card, once the reactions are given and the store read.
        #expect(picker.apply())
        await fixture.waitUntilRead()
        content.layoutSubtreeIfNeeded()
        #expect(content.frame.size == ReactionPickerView.size)
        _ = try render(window, named: "reaction-picker-card-dark")
        window.appearance = NSAppearance(named: .aqua)
        content.layoutSubtreeIfNeeded()
        _ = try render(window, named: "reaction-picker-card")
    }
}
