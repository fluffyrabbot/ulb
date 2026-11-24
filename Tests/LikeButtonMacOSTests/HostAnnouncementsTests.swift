import Foundation
import LikeButtonCore
import LikeButtonHost
import Testing
@testable import LikeButtonMacOS

@MainActor
@Suite struct HostAnnouncementsTests {
    @Test func eachAnnouncementOfTheHostIsPassedOnOnceAndOnlyWhereItIsOfTheseSettings() throws {
        let center = NotificationCenter()
        let activeSettingsPath = "/tmp/ulb-active-settings.json"
        let otherSettingsPath = "/tmp/ulb-other-settings.json"

        var itemsAnnouncements: [NativeMessagingHost.Announcement] = []
        var browserConnectCount = 0
        var settingsChangeCount = 0
        var pageCopies: [PageCopy] = []
        var ratesChangeCount = 0

        let bridge = HostAnnouncements(
            notificationCenter: center,
            settingsFilePath: activeSettingsPath,
            onItemsDidChange: { itemsAnnouncements.append($0) },
            onBrowserDidConnect: { browserConnectCount += 1 },
            onSettingsDidChange: { settingsChangeCount += 1 },
            onPageCopy: { pageCopies.append($0) },
            onReactionRatesDidChange: { ratesChangeCount += 1 }
        )

        center.post(
            name: NativeMessagingHost.itemsDidChangeNotification,
            object: nil,
            userInfo: [
                "store": "/tmp/store",
                "reaction": "like",
            ]
        )
        #expect(itemsAnnouncements.count == 1)
        #expect(itemsAnnouncements.first?.storePath == "/tmp/store")
        #expect(itemsAnnouncements.first?.reactionIdentifier == "like")

        center.post(
            name: NativeMessagingHost.browserDidConnectNotification,
            object: nil,
            userInfo: [NativeMessagingHost.settingsFileNotificationKey: otherSettingsPath]
        )
        #expect(browserConnectCount == 0)

        center.post(
            name: NativeMessagingHost.browserDidConnectNotification,
            object: nil,
            userInfo: [NativeMessagingHost.settingsFileNotificationKey: activeSettingsPath]
        )
        #expect(browserConnectCount == 1)

        center.post(
            name: NativeMessagingHost.settingsDidChangeNotification,
            object: nil,
            userInfo: [NativeMessagingHost.settingsFileNotificationKey: otherSettingsPath]
        )
        #expect(settingsChangeCount == 0)

        center.post(
            name: NativeMessagingHost.settingsDidChangeNotification,
            object: nil,
            userInfo: [NativeMessagingHost.settingsFileNotificationKey: activeSettingsPath]
        )
        #expect(settingsChangeCount == 1)

        center.post(
            name: NativeMessagingHost.pageCopyNotification,
            object: nil,
            userInfo: [
                "page": "https://example.com/article",
                "title": "Example Article",
                "time": "1700000000000",
            ]
        )
        #expect(pageCopies.count == 1)
        #expect(pageCopies.first?.pageURL.absoluteString == "https://example.com/article")
        #expect(pageCopies.first?.pageTitle == "Example Article")

        center.post(name: NativeMessagingHost.reactionRatesDidChangeNotification, object: nil)
        #expect(ratesChangeCount == 1)

        bridge.stop()
        center.post(name: NativeMessagingHost.reactionRatesDidChangeNotification, object: nil)
        #expect(ratesChangeCount == 1)
    }
}
