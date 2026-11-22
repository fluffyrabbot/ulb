import Foundation
import LikeButtonCore
import LikeButtonHost

extension NativeMessagingHost {
    /// The host as a browser runs it from the application's own executable: the store
    /// kept where the application keeps it, reactions drawn and external reactions
    /// recorded as the person set them in the application, and each picture scaled to
    /// the size the browser draws it at.
    static func live() -> NativeMessagingHost {
        let location = StoreLocationSetting().resolve()
        var isStoreMissing = false
        if case .missing = location { isStoreMissing = true }
        return .live(
            storeDirectory: location.directory,
            isStoreMissing: isStoreMissing,
            symbolStyle: { Preferences().symbolStyle },
            recording: .ofApplication(),
            reactionBar: .ofApplication(),
            clipboardOrigin: .ofApplication(),
            browserDidConnect: BrowserContact.recorder(),
            picture: { ReactionArtwork.pictureData(from: $0, side: browserPictureSide) }
        )
    }
}

extension ReactionBarSetting {
    /// The setting as the application keeps it, in its preferences, read and set as
    /// the record's is (see `RecordingSetting.ofApplication`).
    static func ofApplication(
        defaults: @escaping @Sendable () -> UserDefaults = { .standard },
        settingsDidChange: @escaping @Sendable () -> Void = {
            DistributedNotificationCenter.default().postNotificationName(
                NativeMessagingHost.settingsDidChangeNotification, object: nil, userInfo: nil, deliverImmediately: true
            )
        }
    ) -> ReactionBarSetting {
        ReactionBarSetting(
            orientation: { Preferences(defaults: defaults()).reactionBarOrientation },
            setOrientation: { orientation in
                let preferences = Preferences(defaults: defaults())
                preferences.reactionBarOrientation = orientation
                preferences.defaults.synchronize()
                settingsDidChange()
            }
        )
    }
}

extension ClipboardOriginSetting {
    /// The setting as the application keeps it, in its preferences, read and set as
    /// the record's is (see `RecordingSetting.ofApplication`).
    static func ofApplication(
        defaults: @escaping @Sendable () -> UserDefaults = { .standard },
        settingsDidChange: @escaping @Sendable () -> Void = {
            DistributedNotificationCenter.default().postNotificationName(
                NativeMessagingHost.settingsDidChangeNotification, object: nil, userInfo: nil, deliverImmediately: true
            )
        }
    ) -> ClipboardOriginSetting {
        ClipboardOriginSetting(
            isNoting: { Preferences(defaults: defaults()).notesClipboardOrigin },
            setNoting: { noting in
                let preferences = Preferences(defaults: defaults())
                preferences.notesClipboardOrigin = noting
                preferences.defaults.synchronize()
                settingsDidChange()
            }
        )
    }
}

extension RecordingSetting {
    /// The setting as the application keeps it, in its preferences. The host is another
    /// process of the same executable: what it sets is written through before the
    /// process ends, and a running application is told to read its preferences again.
    static func ofApplication(
        defaults: @escaping @Sendable () -> UserDefaults = { .standard },
        settingsDidChange: @escaping @Sendable () -> Void = {
            DistributedNotificationCenter.default().postNotificationName(
                NativeMessagingHost.settingsDidChangeNotification, object: nil, userInfo: nil, deliverImmediately: true
            )
        }
    ) -> RecordingSetting {
        RecordingSetting(
            choice: { Preferences(defaults: defaults()).recordingChoice },
            setChoice: { choice in
                let preferences = Preferences(defaults: defaults())
                preferences.recordingChoice = choice
                preferences.defaults.synchronize()
                settingsDidChange()
            }
        )
    }
}
