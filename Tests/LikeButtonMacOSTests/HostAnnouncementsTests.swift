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
        var pendingMediaChangeCount = 0

        let announcements = HostAnnouncements(
            notificationCenter: center,
            settingsFilePath: activeSettingsPath,
            onItemsDidChange: { itemsAnnouncements.append($0) },
            onBrowserDidConnect: { browserConnectCount += 1 },
            onSettingsDidChange: { settingsChangeCount += 1 },
            onPageCopy: { pageCopies.append($0) },
            onReactionRatesDidChange: { ratesChangeCount += 1 },
            onPendingMediaDidChange: { pendingMediaChangeCount += 1 }
        )

        center.post(
            name: NativeMessagingHost.itemsDidChangeNotification,
            object: nil,
            userInfo: NativeMessagingHost.Announcement(reactionIdentifier: "like", storePath: "/tmp/store").userInfo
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
            userInfo: PageCopy(
                pageURL: URL(string: "https://example.com/article")!,
                pageTitle: "Example Article",
                date: Date(timeIntervalSince1970: 1_700_000_000)
            ).userInfo
        )
        #expect(pageCopies.count == 1)
        #expect(pageCopies.first?.pageURL.absoluteString == "https://example.com/article")
        #expect(pageCopies.first?.pageTitle == "Example Article")

        center.post(name: NativeMessagingHost.reactionRatesDidChangeNotification, object: nil)
        #expect(ratesChangeCount == 1)

        center.post(
            name: NativeMessagingHost.pendingMediaDidChangeNotification,
            object: nil,
            userInfo: [NativeMessagingHost.settingsFileNotificationKey: otherSettingsPath]
        )
        #expect(pendingMediaChangeCount == 0)

        center.post(
            name: NativeMessagingHost.pendingMediaDidChangeNotification,
            object: nil,
            userInfo: [NativeMessagingHost.settingsFileNotificationKey: activeSettingsPath]
        )
        #expect(pendingMediaChangeCount == 1)

        announcements.stop()
        center.post(name: NativeMessagingHost.reactionRatesDidChangeNotification, object: nil)
        #expect(ratesChangeCount == 1)
        center.post(
            name: NativeMessagingHost.pendingMediaDidChangeNotification,
            object: nil,
            userInfo: [NativeMessagingHost.settingsFileNotificationKey: activeSettingsPath]
        )
        #expect(pendingMediaChangeCount == 1)
    }

    @Test func whatTheHostAnnouncesReachesTheApplicationsOwnParts() throws {
        let temporary = try TemporaryStore()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let parts = ApplicationParts(
            storeDirectory: temporary.store.rootDirectory, settings: temporary.settings, preferences: preferences
        )
        defer { parts.stop() }
        let center = NotificationCenter()
        let announcements = HostAnnouncements(parts: parts, notificationCenter: center)
        defer { announcements.stop() }

        // The host writes the browser's contact into `browser-contacts.json`, then announces it.
        #expect(parts.browserConnection.contacts.isEmpty)
        try temporary.settings.recordBrowserContact(SourceApplication(identifier: nil, name: "Brave"))
        center.post(
            name: NativeMessagingHost.browserDidConnectNotification,
            object: nil,
            userInfo: [NativeMessagingHost.settingsFileNotificationKey: "/elsewhere/settings.json"]
        )
        #expect(parts.browserConnection.contacts.isEmpty)
        center.post(
            name: NativeMessagingHost.browserDidConnectNotification,
            object: nil,
            userInfo: [
                NativeMessagingHost.settingsFileNotificationKey: HostSettingsStore.comparablePath(of: temporary.settings.file),
            ]
        )
        #expect(parts.browserConnection.contacts.map(\.browserName) == ["Brave"])
    }
}
