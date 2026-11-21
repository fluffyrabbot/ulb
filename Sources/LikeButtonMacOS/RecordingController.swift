import LikeButtonCore
import Observation

/// Which external reactions are recorded, as the Settings window shows and sets it.
///
/// The setting is kept in the preferences and read from them each time, so nothing
/// here can disagree with them. The native messaging host, another process, reads the
/// same preferences for each request, and sets them when the switch in the browser asks.
@MainActor
@Observable
final class RecordingController {
    let preferences: Preferences

    init(preferences: Preferences) {
        self.preferences = preferences
    }

    /// The external reactions the person has the record of turned on.
    var recorded: Set<ExternalReaction> {
        access(keyPath: \.recorded)
        return preferences.recordedExternalReactions
    }

    func isRecorded(_ external: ExternalReaction) -> Bool {
        recorded.contains(external)
    }

    /// Turns the record of an external reaction on or off.
    func setRecorded(_ external: ExternalReaction, _ recorded: Bool) {
        withMutation(keyPath: \.recorded) { preferences.setRecorded(external, recorded) }
    }

    /// Reads the preferences again, after the native messaging host set them.
    func settingsDidChangeElsewhere() {
        withMutation(keyPath: \.recorded) { _ = preferences.defaults.synchronize() }
    }
}
