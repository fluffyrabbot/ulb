// SPDX-License-Identifier: MIT

import Foundation

/// The version a build states of itself, as the commands, the application and the
/// Model Context Protocol server report it.
package enum BuildVersion {
    /// What the application shows where its bundle states no version, as when it is
    /// run from the package.
    package static let fallback = "0.6.0"

    /// The version the bundle states. The host on Linux and Windows has no bundle and
    /// says so, not a version it might not be.
    package static var stated: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development"
    }
}
