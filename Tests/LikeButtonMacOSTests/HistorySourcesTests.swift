import AppKit
import SwiftUI
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

/// The sites the history's items were saved from, as sections of the sidebar.
@MainActor
@Suite struct HistorySourcesTests {
    private let reactions = Reaction.standard
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// Notes a minute apart, oldest first, each saved from the page given; nil is no page.
    private func storeOfNotes(from pages: [String?]) throws -> (TemporaryStore, History) {
        let temporary = try TemporaryStore()
        for (index, page) in pages.enumerated() {
            try temporary.store.save(
                Capture(content: .text("note \(index)"), pageURL: page.flatMap { URL(string: $0) }), reaction: reactions[index % 2],
                method: .browserExtension, date: start.addingTimeInterval(Double(index) * 60)
            )
        }
        return (temporary, History(store: temporary.store))
    }

    private func texts(_ items: [Item]) -> [String] {
        items.map { if case .text(let text) = $0.payload { text } else { "?" } }
    }

    @Test func sitesAreListedMostItemsFirstThenByNameAndEachIsASection() async throws {
        let (temporary, history) = try storeOfNotes(from: [
            "https://x.com/NASA/status/1", "https://example.com/a", nil, "https://www.X.com/ESA/status/2",
            "https://beta.example/page", "https://alpha.example/page", "https://x.com/NASA/status/3",
        ])
        await history.waitUntilShown()
        // A link is of the site it leads to, as under the grouping by site.
        try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.com/article")!)), reaction: reactions[3], method: .clipboard,
            date: start.addingTimeInterval(3600)
        )
        history.reload()
        await history.waitUntilShown()
        #expect(history.sites == [
            HistorySite(name: "x.com", itemCount: 3), HistorySite(name: "example.com", itemCount: 2),
            HistorySite(name: "alpha.example", itemCount: 1), HistorySite(name: "beta.example", itemCount: 1),
        ])
        // The item with no web address is of no site.
        #expect(history.sites.map(\.itemCount).reduce(0, +) == history.items.count - 1)
        #expect(history.count(in: .site("x.com")) == 3)
        #expect(history.count(in: .site("nowhere.example")) == 0)

        history.select(history.items[0].id)
        history.section = .site("x.com")
        await history.waitUntilShown()
        #expect(history.selection.isEmpty, "another section starts with nothing selected")
        #expect(texts(history.visibleItems) == ["note 6", "note 3", "note 0"])
        #expect(history.visibleItems.allSatisfy { HistoryGrouping.site(of: $0) == "x.com" })
        // A search narrows a site's items, and a grouping heads them as any others.
        history.searchText = "esa"
        await history.waitUntilShown()
        #expect(texts(history.visibleItems) == ["note 3"])
        history.searchText = ""
        history.grouping = .site
        await history.waitUntilShown()
        #expect(history.visibleGroups.map(\.title) == ["x.com"])
        history.layout = .list
        await history.waitUntilShown()
        history.sort(by: .date)
        await history.waitUntilShown()
        #expect(texts(history.visibleItems) == ["note 0", "note 3", "note 6"])
        #expect(try temporary.store.items().count == 8)
    }

    @Test func aSiteStaysTheSectionWhenItsLastItemGoesAndUndoShowsTheItemAgain() async throws {
        let (temporary, history) = try storeOfNotes(from: ["https://x.com/a", "https://example.com/a"])
        history.section = .site("example.com")
        await history.waitUntilShown()
        let only = try #require(history.visibleItems.first)
        try await history.remove([only])
        #expect(history.section == .site("example.com"))
        #expect(history.visibleItems.isEmpty)
        #expect(history.sites == [HistorySite(name: "x.com", itemCount: 1)])
        // The sidebar still lists the site shown, with nothing in it.
        #expect(HistorySidebar.sites(shownOf: history.sites, everySite: false, section: history.section) == [
            HistorySite(name: "x.com", itemCount: 1), HistorySite(name: "example.com", itemCount: 0),
        ])
        try await history.undo()
        #expect(texts(history.visibleItems) == ["note 1"])
        #expect(history.sites.count == 2)
        #expect(try temporary.store.items().count == 2)
    }

    @Test func theSidebarListsTheSitesWithTheMostItemsUntilAskedForAllAndAlwaysTheOneShown() {
        let sites = (0..<11).map { HistorySite(name: "site\($0).example", itemCount: 20 - $0) }
        let limit = HistorySidebar.siteLimit
        #expect(limit == 8)
        #expect(HistorySidebar.sites(shownOf: sites, everySite: false, section: .all) == Array(sites.prefix(limit)))
        #expect(HistorySidebar.sites(shownOf: sites, everySite: true, section: .all) == sites)
        // The site shown is listed after the others when it is not among them.
        #expect(HistorySidebar.sites(shownOf: sites, everySite: false, section: .site(sites[10].name)) == sites.prefix(limit) + [sites[10]])
        #expect(HistorySidebar.sites(shownOf: sites, everySite: false, section: .site(sites[2].name)) == Array(sites.prefix(limit)))
        #expect(HistorySidebar.sites(shownOf: sites, everySite: true, section: .site(sites[10].name)) == sites)
        #expect(HistorySidebar.sites(shownOf: Array(sites.prefix(3)), everySite: false, section: .kind(.text)) == Array(sites.prefix(3)))
        #expect(HistorySidebar.sites(shownOf: [], everySite: false, section: .all).isEmpty)
    }

    /// The sidebar alone in a window, laid out but never shown, and the table it is drawn with.
    private func sidebar(of history: History, height: CGFloat) async throws -> (NSWindow, NSHostingView<some View>, NSTableView) {
        let size = NSSize(width: 220, height: height)
        let hosting = NSHostingView(rootView: HistorySidebar(history: history).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        var tables: [NSTableView] = []
        func collect(_ view: NSView) {
            if let table = view as? NSTableView { tables.append(table) }
            view.subviews.forEach(collect)
        }
        collect(hosting)
        return (window, hosting, try #require(tables.first))
    }

    private func draw(_ view: NSView, named name: String) throws {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let directory = ProcessInfo.processInfo.environment["LIKE_BUTTON_RENDER_DIRECTORY"] {
            let url = URL(fileURLWithPath: directory, isDirectory: true).appending(path: "\(name).png")
            try bitmap.representation(using: .png, properties: [:])?.write(to: url)
        }
    }

    @Test func theSidebarHasARowForEachSiteAndChoosingOneShowsItsItems() async throws {
        let (temporary, history) = try storeOfNotes(from: [
            "https://x.com/NASA/status/1", "https://a-very-long-subdomain-of.an-even-longer-domain-name.example/a", nil, "https://x.com/b",
        ])
        await history.waitUntilShown()
        let (window, hosting, table) = try await sidebar(of: history, height: 560)
        try draw(hosting, named: "sidebar-sources")
        // All Items, a heading and New Smart Search…, a heading and five reactions,
        // a heading and the one kind there is anything of, a heading and two sites.
        #expect(table.numberOfRows == 1 + 2 + 6 + 2 + 3)
        table.selectRowIndexes([table.numberOfRows - 2], byExtendingSelection: false)
        try await Task.sleep(for: .milliseconds(150))
        #expect(history.section == .site("x.com"))
        table.selectRowIndexes([table.numberOfRows - 1], byExtendingSelection: false)
        try await Task.sleep(for: .milliseconds(150))
        #expect(history.section == .site("a-very-long-subdomain-of.an-even-longer-domain-name.example"))
        await history.waitUntilShown()
        #expect(texts(history.visibleItems) == ["note 1"])
        try draw(hosting, named: "sidebar-sources-chosen")
        _ = window
        #expect(try temporary.store.items().count == 4)
    }

    @Test func withNoSiteTheSidebarHasNoSourcesAndWithManyItOffersTheRest() async throws {
        let (temporary, history) = try storeOfNotes(from: [nil, nil])
        await history.waitUntilShown()
        let (_, _, table) = try await sidebar(of: history, height: 560)
        #expect(history.sites.isEmpty)
        #expect(table.numberOfRows == 1 + 2 + 6 + 2)

        // With nothing saved there is no kind to list, and no heading over none.
        let nothing = try TemporaryStore()
        let (_, _, bareTable) = try await sidebar(of: History(store: nothing.store), height: 560)
        #expect(bareTable.numberOfRows == 1 + 2 + 6)

        let (many, crowded) = try storeOfNotes(from: (0..<11).map { "https://site\($0).example/page" } + ["https://site3.example/again"])
        let (_, hosting, crowdedTable) = try await sidebar(of: crowded, height: 800)
        try draw(hosting, named: "sidebar-sources-many")
        // The eight with the most items, and the row that offers all eleven.
        #expect(crowded.sites.first == HistorySite(name: "site3.example", itemCount: 2))
        #expect(crowdedTable.numberOfRows == 1 + 2 + 6 + 2 + 1 + HistorySidebar.siteLimit + 1)
        #expect(try temporary.store.items().count == 2)
        #expect(try many.store.items().count == 12)
    }
}
