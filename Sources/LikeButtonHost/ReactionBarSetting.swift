import Foundation
import LikeButtonCore

/// Whether the reaction bar in the browser is laid out in a row or a column, where it
/// is kept.
///
/// As with the record of external reactions (see `RecordingSetting`), the setting is
/// the application's and the extension keeps none of its own: the host reads it for
/// each request, says how it stands in every reply, and sets it when the choice in the
/// browser asks.
package struct ReactionBarSetting: Sendable {
    /// The orientation as it stands: a row, until the person chooses otherwise.
    package var orientation: @Sendable () -> Orientation
    /// Keeps an orientation in place of the one that stood.
    package var setOrientation: @Sendable (Orientation) throws -> Void

    package init(
        orientation: @escaping @Sendable () -> Orientation,
        setOrientation: @escaping @Sendable (Orientation) throws -> Void
    ) {
        self.orientation = orientation
        self.setOrientation = setOrientation
    }

    /// A row, which cannot be changed: for a host given no place to keep the setting.
    package static let row = ReactionBarSetting(
        orientation: { .horizontal },
        setOrientation: { _ in throw CocoaError(.featureUnsupported) }
    )

    /// The setting kept in `settings.json` beside the record's (see `HostSettingsStore`).
    package static func file(_ file: URL) -> ReactionBarSetting {
        HostSettingsStore(file: file).reactionBarSetting()
    }
}
