// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct SmartAutomationTests {
    private let like = Reaction.standard[0]
    private let love = Reaction.standard[1]
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // Finder keeps its tags only on the systems of Apple; elsewhere `FinderTagStore` reads none and writes none.
    #if canImport(Darwin)
    @Test func finderTagsRoundTripPreservesUserTagsColorLabelsAndSkipsDataless() throws {
        let temporary = try TemporaryStore()
        let localItem = try temporary.store.save(
            Capture(content: .text("Important research note"), title: "Research Note"),
            reaction: like, method: .clipboard, date: now
        )
        let movedItem = try temporary.store.save(
            Capture(content: .text("Moved design clip"), title: "Design Clip"),
            reaction: love, method: .clipboard, date: now.addingTimeInterval(10)
        )
        let evictedItem = try temporary.store.save(
            Capture(content: .text("Cloud evicted note"), title: "Cloud Note"),
            reaction: like, method: .clipboard, date: now.addingTimeInterval(20)
        )

        let localURL = temporary.store.fileURL(of: localItem)
        let movedURL = temporary.store.fileURL(of: movedItem)
        let evictedURL = temporary.store.fileURL(of: evictedItem)

        // Seed user-authored Finder tags (including a color index) and a stale reaction tag on movedURL.
        try FinderTagStore.writeRawTags(["Personal\n4", "Tax 2026"], on: localURL)
        try FinderTagStore.writeRawTags(["ULB/\(like.title)", "CustomUserTag"], on: movedURL)
        try FinderTagStore.writeRawTags(["UntouchedCloudTag"], on: evictedURL)

        let datalessStore = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            isFileDataless: { $0.standardizedFileURL == evictedURL.standardizedFileURL }
        )
        let rawSnap = datalessStore.snapshot(preparing: false)
        let snapshot = StoreSnapshot(
            reactions: rawSnap.reactions,
            groups: rawSnap.groups,
            items: rawSnap.items,
            fileSizes: rawSnap.fileSizes,
            modificationDates: rawSnap.modificationDates,
            datalessItems: [evictedItem.id]
        )

        let settings = FinderTagMirrorSettings(isEnabled: true, mirrorReactionTitles: true, tagPrefix: "ULB/")

        // Dry run reports updates without mutating xattrs.
        let dryReport = datalessStore.syncFinderTags(snapshot: snapshot, settings: settings, dryRun: true)
        #expect(dryReport.dryRun)
        #expect(dryReport.scannedCount == 2)
        #expect(dryReport.updatedCount == 2)
        #expect(dryReport.skippedDatalessCount == 1)
        #expect(FinderTagStore.readRawTags(of: localURL) == ["Personal\n4", "Tax 2026"])

        // Live sync mirrors reaction titles, removes obsolete reaction tag from movedURL, preserves user tags & color index.
        let liveReport = datalessStore.syncFinderTags(snapshot: snapshot, settings: settings, dryRun: false)
        #expect(!liveReport.dryRun)
        #expect(liveReport.updatedCount == 2)
        #expect(liveReport.skippedDatalessCount == 1)
        #expect(liveReport.failedCount == 0)

        #expect(FinderTagStore.readRawTags(of: localURL) == ["Personal\n4", "Tax 2026", "ULB/\(like.title)"])
        #expect(FinderTagStore.readTagNames(of: movedURL) == ["CustomUserTag", "ULB/\(love.title)"])
        // Evicted file was completely untouched!
        #expect(FinderTagStore.readTagNames(of: evictedURL) == ["UntouchedCloudTag"])

        // Second sync is a zero-write idempotent no-op.
        let secondReport = datalessStore.syncFinderTags(snapshot: snapshot, settings: settings, dryRun: false)
        #expect(secondReport.updatedCount == 0)
        #expect(secondReport.unchangedCount == 2)
        #expect(secondReport.skippedDatalessCount == 1)
    }
    #endif

    @Test func archiveDigestSynthesizesSessionsTasteRatesAndSanitizedMarkdown() throws {
        let temporary = try TemporaryStore()
        // Sitting 1: two items within 5 minutes (2 days ago)
        let twoDaysAgo = now.addingTimeInterval(-2 * 86_400)
        _ = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://github.com/apple/swift"))),
                title: "Swift @everyone Language Repo"
            ),
            reaction: like, method: .browserExtension, date: twoDaysAgo
        )
        _ = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://shop.example.com/headphones"))),
                title: "Studio Monitor Headphones",
                product: ProductSnapshot(price: "$249.00", currency: "USD", brand: "AudioCo")
            ),
            reaction: love, method: .browserExtension, date: twoDaysAgo.addingTimeInterval(300)
        )
        // Sitting 2: one item 5 days ago
        let fiveDaysAgo = now.addingTimeInterval(-5 * 86_400)
        _ = try temporary.store.save(
            Capture(content: .text("Local design notes"), title: "Architecture Sketch"),
            reaction: like, method: .clipboard, date: fiveDaysAgo
        )
        // Older item outside 7-day weekly window, inside 30-day monthly window
        let twentyDaysAgo = now.addingTimeInterval(-20 * 86_400)
        _ = try temporary.store.save(
            Capture(content: .text("Last month reading"), title: "Older Paper"),
            reaction: like, method: .clipboard, date: twentyDaysAgo
        )

        var tally = ReactionRateTally()
        let recentDay = CalendarDay(twoDaysAgo)
        tally.add(SeenCount(day: recentDay, site: .gitHub, seen: 20, given: [.starOnGitHub: 4]))
        tally.add(SeenCount(day: recentDay, site: .bluesky, seen: 50, given: [.likeOnBluesky: 5]))

        let snapshot = temporary.store.snapshot(preparing: false)
        let weekly = ArchiveDigestGenerator.generate(
            period: .weekly,
            snapshot: snapshot,
            reactionRates: tally,
            now: now
        )
        #expect(weekly.totalItems == 3)
        #expect(weekly.sessionCount == 2)
        #expect(weekly.longestSessionItemCount == 2)
        #expect(weekly.tasteRates.count == 2)
        #expect(weekly.markdown.contains("# Weekly Archive Digest"))
        #expect(weekly.markdown.contains("## Taste & Selectivity Rates"))
        #expect(weekly.markdown.contains("20.0% selectivity"))
        // Discord mass mentions neutralized inside titles!
        #expect(!weekly.markdown.contains("@everyone"))
        #expect(weekly.markdown.contains("@\u{200B}everyone"))

        let monthly = ArchiveDigestGenerator.generate(
            period: .monthly,
            snapshot: snapshot,
            reactionRates: tally,
            now: now
        )
        #expect(monthly.totalItems == 4)
        #expect(monthly.markdown.contains("# Monthly Archive Digest"))
    }

    @Test func rediscoverQueueFiltersByAgeScoresHighSignalItemsAndDiversifiesSites() throws {
        let temporary = try TemporaryStore()
        // Recent item (< 30 days) must be excluded.
        _ = try temporary.store.save(
            Capture(content: .text("Too new"), title: "Recent Note"),
            reaction: like, method: .clipboard, date: now.addingTimeInterval(-10 * 86_400)
        )
        // 90-day-old offline snapshot (anniversary + high signal!)
        let oldSnapshot = try temporary.store.save(
            Capture(
                content: .text("# Long Offline Essay\nDeep technical notes preserved locally."),
                sourceURL: URL(string: "https://blog.example.org/essay"),
                title: "Deep Technical Essay"
            ),
            reaction: like, method: .offlineSnapshot, date: now.addingTimeInterval(-90 * 86_400)
        )
        // 180-day-old product from another site/reaction
        let oldProduct = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://store.example.net/chair"))),
                title: "Ergonomic Chair",
                product: ProductSnapshot(price: "$599", currency: "USD", brand: "ChairCo")
            ),
            reaction: love, method: .browserExtension, date: now.addingTimeInterval(-180 * 86_400)
        )
        // 45-day-old plain link
        let oldLink = try temporary.store.save(
            Capture(content: .link(try #require(URL(string: "https://news.example.com/item"))), title: "Old Link"),
            reaction: like, method: .browserExtension, date: now.addingTimeInterval(-45 * 86_400)
        )

        let snapshot = temporary.store.snapshot(preparing: false)
        let deck = RediscoverQueueBuilder.build(snapshot: snapshot, minimumAgeDays: 30, limit: 10, now: now)
        #expect(deck.count == 3)
        #expect(deck.first?.itemID == oldSnapshot.id)
        #expect(deck.first?.reason.contains("Offline snapshot") == true)
        #expect(Set(deck.map(\.itemID)) == Set([oldSnapshot.id, oldProduct.id, oldLink.id]))

        // Deterministic within the same calendar day.
        let deckAgain = RediscoverQueueBuilder.build(snapshot: snapshot, minimumAgeDays: 30, limit: 10, now: now)
        #expect(deck == deckAgain)

        // Higher threshold (120 days) excludes the 45-day and 90-day items.
        let olderDeck = RediscoverQueueBuilder.build(snapshot: snapshot, minimumAgeDays: 120, limit: 10, now: now)
        #expect(olderDeck.map(\.itemID) == [oldProduct.id])
    }
}
