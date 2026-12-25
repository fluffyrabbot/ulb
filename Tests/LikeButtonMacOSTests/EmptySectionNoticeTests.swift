import AppKit
import SwiftUI
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

/// What the window says of a section with no items, and what the sidebar lists of
/// sections that have none.
@MainActor
@Suite struct EmptySectionNoticeTests {
    private let reactions = Reaction.standard

    private func notice(of section: HistorySection, in catalog: ReactionCatalog) -> EmptySectionNotice {
        EmptySectionNotice(of: section, reaction: catalog.reaction)
    }

    @Test func anEmptyHistorySaysHowAnythingIsSaved() throws {
        let temporary = try TemporaryStore()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let everything = notice(of: .all, in: catalog)
        #expect(everything == .ofEverything)
        #expect(everything.title == "Nothing here yet")
        #expect(everything.description.contains("onto the floating button"))
        #expect(everything.folderReaction == nil)
    }

    @Test func hiddenButtonGuidanceUsesTheMenuAndNamesTheChosenReaction() throws {
        let temporary = try TemporaryStore()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        for section in [HistorySection.all, .reaction(reactions[4].id), .reaction("gone")] {
            let empty = EmptySectionNotice(of: section, buttonVisible: false, reaction: catalog.reaction)
            #expect(empty.description.contains("Save Clipboard As"))
            #expect(!empty.description.contains("floating button"))
            if section == .reaction(reactions[4].id) {
                #expect(empty.description.contains(reactions[4].title))
                #expect(empty.folderReaction == reactions[4])
            }
        }
    }

    @Test func loadingAnEmptyArchiveAndAnEmptySectionAreDistinctFromAnUnmatchedSearch() async throws {
        let temporary = try TemporaryStore()
        let (preferences, cleanup) = try temporaryPreferences()
        defer { cleanup() }
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let history = History(store: temporary.store, catalog: catalog, preferences: preferences)
        #expect(EmptyHistoryContent.forHistory(history) == .loading)
        await history.waitUntilShown()
        #expect(EmptyHistoryContent.forHistory(history) == .section(.ofEverything))
        preferences.isButtonVisible = false
        let hidden = EmptySectionNotice(of: .all, buttonVisible: false, reaction: catalog.reaction)
        #expect(EmptyHistoryContent.forHistory(history) == .section(hidden))
        history.section = .reaction(reactions[4].id)
        #expect(EmptyHistoryContent.forHistory(history) == .loading)
        await history.waitUntilShown()
        let section = EmptySectionNotice(of: history.section, buttonVisible: false, reaction: catalog.reaction)
        #expect(EmptyHistoryContent.forHistory(history) == .section(section))
        history.searchText = "no matches"
        #expect(EmptyHistoryContent.forHistory(history) == .loading)
        await history.waitUntilShown()
        #expect(EmptyHistoryContent.forHistory(history) == .search("no matches"))
        history.searchText = ""
        await history.waitUntilShown()
        #expect(EmptyHistoryContent.forHistory(history) == .section(section))
    }

    /// A folder that could not be read is not one where nothing was saved: the window says
    /// which it is, why, and offers it in Finder.
    @Test func aFolderThatCouldNotBeReadIsNotSaidToBeEmpty() throws {
        let temporary = try TemporaryStore()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let love = reactions[1], funny = reactions[4]
        let unreadable = [love.folderName: "Permission denied"]

        let own = EmptySectionNotice(of: .reaction(love.id), unreadableFolders: unreadable, reaction: catalog.reaction)
        #expect(own.title == "\(love.title) could not be read")
        #expect(own.description == "“\(love.folderName)” (Permission denied) could not be read, so its items are not shown. Check its permissions in Finder.")
        #expect(own.folderReaction == love)

        // Another reaction's folder says nothing of this one's.
        #expect(EmptySectionNotice(of: .reaction(funny.id), unreadableFolders: unreadable, reaction: catalog.reaction)
            == notice(of: .reaction(funny.id), in: catalog))

        let everything = EmptySectionNotice(of: .all, unreadableFolders: unreadable, reaction: catalog.reaction)
        #expect(everything.title == "Some items could not be read")
        #expect(everything != .ofEverything)

        let store = EmptySectionNotice(of: .all, unreadableFolders: ["": "Permission denied"], reaction: catalog.reaction)
        #expect(store.description.hasPrefix("The folder your items are kept in could not be read (Permission denied)."))

        #expect(EmptySectionNotice.unreadable([:]) == nil)
        #expect(EmptySectionNotice.unreadable([love.folderName: "Permission denied", funny.folderName: "Operation not permitted"])
            == "2 folders could not be read, so their items are not shown: “\(love.folderName)” (Permission denied), “\(funny.folderName)” (Operation not permitted). Check their permissions in Finder.")
    }

    /// History learns which folders could not be read from the store, and forgets them once they can be.
    @Test(.enabled(if: geteuid() != 0))
    func historyKnowsWhichFoldersCouldNotBeRead() async throws {
        let temporary = try TemporaryStore()
        let (preferences, cleanup) = try temporaryPreferences()
        defer { cleanup() }
        let love = reactions[1]
        let folder = temporary.store.rootDirectory.appending(path: love.folderName, directoryHint: .isDirectory)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path(percentEncoded: false))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path(percentEncoded: false)) }
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let history = History(store: temporary.store, catalog: catalog, preferences: preferences)
        await history.waitUntilShown()
        #expect(history.contents.unreadableFolders == [love.folderName: "Permission denied"])
        #expect(EmptyHistoryContent.forHistory(history)
            == .section(EmptySectionNotice(of: .all, unreadableFolders: history.contents.unreadableFolders, reaction: catalog.reaction)))

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path(percentEncoded: false))
        history.apply(temporary.store.snapshot())
        #expect(history.contents.unreadableFolders.isEmpty)
    }

    /// The report this guards against: an empty reaction said what an empty history
    /// says, of the button and of some reaction's folder, and not which.
    @Test func anEmptyReactionIsNamedAndOffersItsFolder() throws {
        let temporary = try TemporaryStore()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let funny = reactions[4]
        let empty = notice(of: .reaction(funny.id), in: catalog)
        #expect(empty.title == "Nothing under Funny yet")
        #expect(empty.description == "Drag an image, a link, a file or text onto Funny on the floating button, or put a file into its folder.")
        #expect(empty.folderReaction == funny)

        // By the name it has now, not the one it began with.
        var renamed = funny
        renamed.title = "Comedy"
        catalog.update(renamed)
        #expect(notice(of: .reaction(funny.id), in: catalog).title == "Nothing under Comedy yet")
        #expect(notice(of: .reaction(funny.id), in: catalog).folderReaction?.title == "Comedy")

        // A reaction that is gone has nothing to be named by.
        #expect(notice(of: .reaction("applause"), in: catalog) == .ofEverything)
    }

    /// Nothing is dragged onto a reaction given on a site, and nothing put into its
    /// folder by hand: its notice says where its records come from.
    @Test func anEmptyExternalReactionSaysWhereItsRecordsComeFrom() throws {
        let temporary = try TemporaryStore()
        let subject = ExternalReaction.Subject(address: URL(string: "https://x.com/NASA/status/1")!, key: "1")
        try temporary.store.record(.likeOnX, givenTo: subject, title: "NASA on X", pageURL: nil, pageTitle: nil, date: Date())
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let liked = try #require(catalog.externalReactions.first)
        let empty = notice(of: .reaction(liked.id), in: catalog)
        #expect(empty.title == "Nothing under Liked on X yet")
        #expect(empty.description == "Likes on X are recorded here from a browser with the extension, unless their record is turned off in the Site Recording pane of Settings.")
        #expect(empty.description.contains("Site Recording pane of Settings"))
        #expect(!empty.description.contains("Drag"))
        #expect(empty.folderReaction == nil)
    }

    @Test func anEmptyKindAndAnEmptySiteAreNamed() throws {
        let temporary = try TemporaryStore()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        #expect(ItemKind.allCases.map { notice(of: .kind($0), in: catalog).title } == [
            "No images yet", "No videos yet", "No links yet", "No text yet", "No other files yet",
        ])
        let videos = notice(of: .kind(.videos), in: catalog)
        #expect(videos.symbolName == ItemKind.videos.symbolName)
        #expect(videos.folderReaction == nil)

        let site = notice(of: .site("example.com"), in: catalog)
        #expect(site.title == "Nothing from example.com")
        #expect(site.folderReaction == nil)
    }

    /// The kinds the sidebar lists, by how many items each has.
    private func kinds(_ counts: [ItemKind: Int], section: HistorySection = .all) -> [ItemKind] {
        HistorySidebar.kinds(shownWith: { counts[$0] ?? 0 }, section: section)
    }

    @Test func theSidebarListsTheKindsThatHaveItems() {
        #expect(kinds([:]).isEmpty)
        #expect(kinds([.text: 3, .images: 1]) == [.images, .text])
        #expect(kinds([.images: 1, .videos: 2, .links: 3, .text: 4, .files: 5]) == ItemKind.allCases)
        // The kind a person is looking at stays listed when its last item is gone.
        #expect(kinds([.text: 3], section: .kind(.videos)) == [.videos, .text])
        #expect(kinds([:], section: .kind(.links)) == [.links])
        #expect(kinds([.text: 3], section: .reaction("heart")) == [.text])
    }

    @Test func theSidebarOfAStoreListsOnlyTheKindsInIt() async throws {
        let temporary = try TemporaryStore()
        try temporary.store.save(Capture(content: .text("a note")), reaction: reactions[0], method: .clipboard)
        try temporary.store.save(Capture(content: .link(URL(string: "https://example.com/")!)), reaction: reactions[1], method: .drop)
        let history = History(store: temporary.store)
        await history.waitUntilShown()
        #expect(HistorySidebar.kinds(shownWith: { history.count(in: .kind($0)) }, section: history.section) == [.links, .text])
    }

    @Test func aSiteIsMarkedWithItsFirstLetterOnAColourThatIsAlwaysTheSame() {
        #expect(SiteTile.letter(of: "example.com") == "E")
        #expect(SiteTile.letter(of: "9to5mac.com") == "9")
        #expect(SiteTile.letter(of: "éclair.example") == "É")
        #expect(SiteTile.letter(of: "-.-") == nil)
        #expect(SiteTile.letter(of: "") == nil)

        // FNV-1a of the name, worked out apart from the application: the language's
        // own hash of a string differs from one run to the next.
        #expect(SiteTile.colors.count == 9)
        #expect(SiteTile.colorIndex(of: "example.com") == 5)
        #expect(SiteTile.colorIndex(of: "x.com") == 4)
        #expect(SiteTile.colorIndex(of: "github.com") == 2)
        #expect(SiteTile.colorIndex(of: "apple.com") == 8)
        #expect(SiteTile.colorIndex(of: "") < SiteTile.colors.count)
    }
}
