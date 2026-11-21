import LikeButtonCore
import Observation

/// What is recorded of the reactions given on sites, as the Settings window and the
/// menu show and set it.
///
/// The setting is kept in the preferences and read from them each time, so nothing
/// here can disagree with them. The native messaging host, another process, reads the
/// same preferences for each request, and sets them when a switch in the browser asks.
@MainActor
@Observable
final class RecordingController {
    let preferences: Preferences

    init(preferences: Preferences) {
        self.preferences = preferences
    }

    /// What the person has chosen: everything recorded, until they choose otherwise.
    var choice: RecordingChoice {
        access(keyPath: \.choice)
        return preferences.recordingChoice
    }

    /// Whether anything is recorded: the one switch over all the others. Setting it
    /// is an answer to the notice, which speaks of this switch.
    var isRecording: Bool {
        get { choice.isRecording }
        set {
            withMutation(keyPath: \.choice) {
                var changed = preferences.recordingChoice
                changed.isRecording = newValue
                preferences.recordingChoice = changed
                preferences.hasAnsweredRecordingNotice = true
            }
        }
    }

    /// Whether the posts seen on sites are counted, for the Rates pane: off until the
    /// person turns it on.
    var countsPostsSeen: Bool {
        get { choice.countsPostsSeen }
        set {
            withMutation(keyPath: \.choice) {
                var changed = preferences.recordingChoice
                changed.countsPostsSeen = newValue
                preferences.recordingChoice = changed
            }
        }
    }

    /// Whether an external reaction's own switch is on, whatever the one over all says.
    func includes(_ external: ExternalReaction) -> Bool {
        choice.includes(external)
    }

    /// Turns an external reaction's own switch on or off.
    func setIncluded(_ external: ExternalReaction, _ isIncluded: Bool) {
        withMutation(keyPath: \.choice) {
            var changed = preferences.recordingChoice
            changed.setIncluded(external, isIncluded)
            preferences.recordingChoice = changed
        }
    }

    /// Whether the notice that reactions given on sites are recorded is still to be
    /// answered.
    var showsNotice: Bool {
        access(keyPath: \.choice)
        return !preferences.hasAnsweredRecordingNotice
    }

    /// Answers the notice by leaving everything recorded.
    func keepRecording() {
        withMutation(keyPath: \.choice) { preferences.hasAnsweredRecordingNotice = true }
    }

    /// Reads the preferences again, after the native messaging host set them.
    func settingsDidChangeElsewhere() {
        withMutation(keyPath: \.choice) { _ = preferences.defaults.synchronize() }
    }
}
