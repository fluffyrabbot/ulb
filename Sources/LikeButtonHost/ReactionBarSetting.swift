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

    /// The setting kept in the file of the host's settings, beside the record's (see
    /// `HostSettingsFile`).
    package static func file(_ file: URL) -> ReactionBarSetting {
        ReactionBarSetting(
            orientation: { HostSettingsFile.read(file).reactionBarOrientation },
            setOrientation: { orientation in
                var settings = HostSettingsFile.read(file)
                settings.reactionBarOrientation = orientation
                try settings.write(to: file)
            }
        )
    }

    /// The setting kept in the file the environment names for the record's setting
    /// (see `RecordingSetting.environmentKey`), or nil when it names none.
    package static func replaced(environment: [String: String] = ProcessInfo.processInfo.environment) -> ReactionBarSetting? {
        guard let path = environment[RecordingSetting.environmentKey], !path.isEmpty else { return nil }
        return .file(URL(fileURLWithPath: path))
    }
}
