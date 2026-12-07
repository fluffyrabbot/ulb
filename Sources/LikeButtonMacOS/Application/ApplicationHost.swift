// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import LikeButtonHost

extension NativeMessagingHost {
    /// The host as a browser runs it from the application's own executable: unified
    /// settings shared via `HostSettingsStore`, dynamic store resolution per request,
    /// clipboard origin tracking enabled, and each picture scaled to the size the browser draws it at.
    static func live(
        settings: HostSettingsStore = .resolved(),
        backlogRescue: any BacklogRescuing = NoOpBacklogRescuer()
    ) -> NativeMessagingHost {
        .live(
            resolveStore: {
                let location = StoreLocationSetting(settings: settings).resolve()
                var isStoreMissing = false
                if case .missing = location { isStoreMissing = true }
                return (ItemStore(rootDirectory: location.directory), isStoreMissing)
            },
            settings: settings,
            supportsClipboardOrigin: true,
            picture: { ReactionArtwork.pictureData(from: $0, side: browserPictureSide) },
            backlogRescue: backlogRescue
        )
    }
}
