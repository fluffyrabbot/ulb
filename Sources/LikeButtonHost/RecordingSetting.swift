import Foundation
import LikeButtonCore

/// What the person has chosen of the record of external reactions, where it is kept.
///
/// The setting is shared between the application and the native messaging host via
/// `HostSettingsStore`, and the browser extension keeps none of its own. The host reads
/// it for each request, refuses to record what is turned off, says how it stands in
/// every reply, and mutates it atomically when a switch in the browser asks.
package struct RecordingSetting: Sendable {
    /// The choice as it stands: everything recorded, until the person chooses otherwise.
    package var choice: @Sendable () -> RecordingChoice
    /// Mutates the stored choice atomically under lock.
    package var mutateChoice: @Sendable ((inout RecordingChoice) -> Void) throws -> Void

    package init(
        choice: @escaping @Sendable () -> RecordingChoice,
        mutateChoice: @escaping @Sendable ((inout RecordingChoice) -> Void) throws -> Void
    ) {
        self.choice = choice
        self.mutateChoice = mutateChoice
    }

    package init(
        choice: @escaping @Sendable () -> RecordingChoice,
        setChoice: @escaping @Sendable (RecordingChoice) throws -> Void
    ) {
        self.choice = choice
        self.mutateChoice = { update in
            var changed = choice()
            update(&changed)
            try setChoice(changed)
        }
    }

    /// Keeps a choice in place of the one that stood.
    package func setChoice(_ newValue: RecordingChoice) throws {
        try mutateChoice { $0 = newValue }
    }

    /// Turns an external reaction's own switch on or off, and keeps that.
    package func setIncluded(_ external: ExternalReaction, _ isIncluded: Bool) throws {
        try mutateChoice { $0.setIncluded(external, isIncluded) }
    }

    /// Turns the record of every external reaction on or off at once, and keeps that.
    package func setRecording(_ isRecording: Bool) throws {
        try mutateChoice { $0.isRecording = isRecording }
    }

    /// Turns the count of posts seen on or off, and keeps that.
    package func setCountingPostsSeen(_ isCounting: Bool) throws {
        try mutateChoice { $0.countsPostsSeen = isCounting }
    }

    /// The setting kept in `settings.json` (see `HostSettingsStore`).
    package static func file(_ file: URL) -> RecordingSetting {
        HostSettingsStore(file: file).recordingSetting()
    }
}
