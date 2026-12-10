// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import LikeButtonHost

/// What the native messaging host announces from its own process, each passed on to
/// the part of the application it concerns: items stored, a browser connected, a
/// setting changed, a copy on a page, a count of the rates, and a check of a site.
@MainActor
final class HostAnnouncements {
    private let notificationCenter: NotificationCenter
    private nonisolated(unsafe) var observers: [any NSObjectProtocol] = []

    init(
        notificationCenter: NotificationCenter = DistributedNotificationCenter.default(),
        settingsFilePath: String,
        onItemsDidChange: @escaping @MainActor (NativeMessagingHost.Announcement) -> Void = { _ in },
        onBrowserDidConnect: @escaping @MainActor () -> Void = {},
        onSettingsDidChange: @escaping @MainActor () -> Void = {},
        onPageCopy: @escaping @MainActor (PageCopy) -> Void = { _ in },
        onReactionRatesDidChange: @escaping @MainActor () -> Void = {},
        onSiteChecksDidChange: @escaping @MainActor () -> Void = {},
        onPendingMediaDidChange: @escaping @MainActor () -> Void = {}
    ) {
        self.notificationCenter = notificationCenter

        // The native messaging host is another process; it announces what it stores.
        observers.append(
            notificationCenter.addObserver(
                forName: NativeMessagingHost.itemsDidChangeNotification, object: nil, queue: nil
            ) { notification in
                guard let announcement = NativeMessagingHost.Announcement(userInfo: notification.userInfo) else { return }
                Self.deliverOnMain { onItemsDidChange(announcement) }
            }
        )

        // And that a browser reached it, which says the extension is connected.
        observers.append(
            notificationCenter.addObserver(
                forName: NativeMessagingHost.browserDidConnectNotification, object: nil, queue: nil
            ) { notification in
                let notifiedPath = notification.userInfo?[NativeMessagingHost.settingsFileNotificationKey] as? String
                guard notifiedPath == nil || notifiedPath == settingsFilePath else { return }
                Self.deliverOnMain(onBrowserDidConnect)
            }
        )

        // So does it announce a setting it changed, as the switch in the browser has it do.
        observers.append(
            notificationCenter.addObserver(
                forName: NativeMessagingHost.settingsDidChangeNotification, object: nil, queue: nil
            ) { notification in
                let notifiedPath = notification.userInfo?[NativeMessagingHost.settingsFileNotificationKey] as? String
                guard notifiedPath == nil || notifiedPath == settingsFilePath else { return }
                Self.deliverOnMain(onSettingsDidChange)
            }
        )

        // And a copy made on a page, while the origin of the clipboard is noted.
        observers.append(
            notificationCenter.addObserver(
                forName: NativeMessagingHost.pageCopyNotification, object: nil, queue: nil
            ) { notification in
                let notifiedPath = notification.userInfo?[NativeMessagingHost.settingsFileNotificationKey] as? String
                guard notifiedPath == nil || notifiedPath == settingsFilePath else { return }
                guard let copy = PageCopy(userInfo: notification.userInfo) else { return }
                Self.deliverOnMain { onPageCopy(copy) }
            }
        )

        observers.append(
            notificationCenter.addObserver(
                forName: NativeMessagingHost.reactionRatesDidChangeNotification, object: nil, queue: nil
            ) { notification in
                let notifiedPath = notification.userInfo?[NativeMessagingHost.settingsFileNotificationKey] as? String
                guard notifiedPath == nil || notifiedPath == settingsFilePath else { return }
                Self.deliverOnMain(onReactionRatesDidChange)
            }
        )

        observers.append(
            notificationCenter.addObserver(
                forName: NativeMessagingHost.siteChecksDidChangeNotification, object: nil, queue: nil
            ) { notification in
                let notifiedPath = notification.userInfo?[NativeMessagingHost.settingsFileNotificationKey] as? String
                guard notifiedPath == nil || notifiedPath == settingsFilePath else { return }
                Self.deliverOnMain(onSiteChecksDidChange)
            }
        )

        observers.append(
            notificationCenter.addObserver(
                forName: NativeMessagingHost.pendingMediaDidChangeNotification, object: nil, queue: nil
            ) { notification in
                let notifiedPath = notification.userInfo?[NativeMessagingHost.settingsFileNotificationKey] as? String
                guard notifiedPath == nil || notifiedPath == settingsFilePath else { return }
                Self.deliverOnMain(onPendingMediaDidChange)
            }
        )
    }

    convenience init(
        parts: ApplicationParts,
        notificationCenter: NotificationCenter = DistributedNotificationCenter.default()
    ) {
        self.init(
            notificationCenter: notificationCenter,
            settingsFilePath: HostSettingsStore.comparablePath(of: parts.settings.file),
            onItemsDidChange: { [weak parts] announcement in
                parts?.itemsDidChangeElsewhere(announcement)
            },
            onBrowserDidConnect: { [weak parts] in
                parts?.browserConnection.contactDidChangeElsewhere()
            },
            onSettingsDidChange: { [weak parts] in
                parts?.recordingController.settingsDidChangeElsewhere()
                parts?.captureBar.settingDidChangeElsewhere()
                parts?.clipboardOrigin.settingDidChangeElsewhere()
            },
            onPageCopy: { [weak parts] copy in
                parts?.clipboardOrigin.notePageCopy(copy)
            },
            onReactionRatesDidChange: { [weak parts] in
                parts?.reactionRatesDidChangeElsewhere()
            },
            onSiteChecksDidChange: { [weak parts] in
                parts?.recordingController.siteChecksDidChangeElsewhere()
            },
            onPendingMediaDidChange: { [weak parts] in
                parts?.drainPendingMedia()
            }
        )
    }

    func stop() {
        for observer in observers {
            notificationCenter.removeObserver(observer)
        }
        observers.removeAll()
    }

    deinit {
        for observer in observers {
            notificationCenter.removeObserver(observer)
        }
    }

    private nonisolated static func deliverOnMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            Task { @MainActor in work() }
        }
    }
}
