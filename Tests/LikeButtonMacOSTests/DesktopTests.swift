import Foundation
import LikeButtonCore
import LikeButtonHost
import Testing
@testable import LikeButtonMacOS

@MainActor
@Suite struct DesktopTests {
    @Test func whatTheHistoryTheStoreLocationAndTheBrowserPaneOpenGoesThroughTheDesktopGiven() async throws {
        let temporary = try TemporaryStore()
        try temporary.store.prepareReactions()
        let like = try #require(temporary.store.reactions().first)
        let saved = try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.com/saved")!)),
            reaction: like,
            method: .drop
        )

        var openedURLs: [URL] = []
        var revealedURLs: [[URL]] = []
        var presentedErrors: [any Error] = []
        var quickLookReloadCount = 0

        let desktop = Desktop(
            openURL: { openedURLs.append($0) },
            revealInFinder: { revealedURLs.append($0) },
            presentError: { presentedErrors.append($0) },
            reloadQuickLook: { quickLookReloadCount += 1 }
        )
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let history = History(store: temporary.store, catalog: catalog, desktop: desktop)
        await history.waitUntilShown()

        HistoryActions.open([saved], in: history)
        #expect(openedURLs == [URL(string: "https://example.com/saved")!])

        HistoryActions.showInFinder([saved], in: history)
        #expect(revealedURLs.last == [temporary.store.fileURL(of: saved)])

        struct TestError: Error {}
        HistoryActions.perform(in: history) {
            throw TestError()
        }
        #expect(presentedErrors.count == 1)
        #expect(quickLookReloadCount == 1)

        let storeLocation = StoreLocationController(
            directory: temporary.store.rootDirectory,
            setting: StoreLocationSetting(settings: temporary.settings),
            desktop: desktop
        )
        storeLocation.showInFinder()
        #expect(revealedURLs.last == [temporary.store.rootDirectory])

        let connection = BrowserConnection(settings: temporary.settings, desktop: desktop) {
            BrowserIntegration.Installation(browserNames: [])
        }
        // The listing is opened through the same means as everything else, where the
        // extension has one; while it has none there is nothing to open.
        let opened = openedURLs.count
        connection.openStoreListing()
        #expect(openedURLs.count == opened + (BrowserConnection.storeListingAddress == nil ? 0 : 1))
    }
}
