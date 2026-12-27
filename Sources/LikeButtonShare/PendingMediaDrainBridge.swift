// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonHost

/// Bridges shared App Group pending-media drain into `LikeButtonShare` consumers (such as
/// `UniversalLikeButtoniOS`) without requiring the app target to link a duplicate `LikeButtonHost`
/// package product framework.
public enum PendingMediaDrainBridge: Sendable {
    public typealias Summary = SafariWebExtensionBridge.PendingMediaDrainSummary

    public static func drain(queueFile: URL, storeDirectory: URL) async -> Summary? {
        await SafariWebExtensionBridge.drainPendingMedia(
            queueFile: queueFile,
            storeDirectory: storeDirectory
        )
    }
}
