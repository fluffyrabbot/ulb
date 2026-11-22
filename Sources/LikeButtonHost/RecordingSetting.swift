import Foundation
import LikeButtonCore

/// What the person has chosen of the record of external reactions, where it is kept.
///
/// The setting is the application's: it is kept wherever the platform's application
/// keeps its settings, and the browser extension keeps none of its own. The host
/// reads it for each request, refuses to record what is turned off, says how it stands
/// in every reply, and sets it when a switch in the browser asks.
package struct RecordingSetting: Sendable {
    /// The choice as it stands: everything recorded, until the person chooses otherwise.
    package var choice: @Sendable () -> RecordingChoice
    /// Keeps a choice in place of the one that stood.
    package var setChoice: @Sendable (RecordingChoice) throws -> Void

    package init(
        choice: @escaping @Sendable () -> RecordingChoice,
        setChoice: @escaping @Sendable (RecordingChoice) throws -> Void
    ) {
        self.choice = choice
        self.setChoice = setChoice
    }

    /// Turns an external reaction's own switch on or off, and keeps that.
    package func setIncluded(_ external: ExternalReaction, _ isIncluded: Bool) throws {
        var changed = choice()
        changed.setIncluded(external, isIncluded)
        try setChoice(changed)
    }

    /// Turns the record of every external reaction on or off at once, and keeps that.
    package func setRecording(_ isRecording: Bool) throws {
        var changed = choice()
        changed.isRecording = isRecording
        try setChoice(changed)
    }

    /// Turns the count of posts seen on or off, and keeps that.
    package func setCountingPostsSeen(_ isCounting: Bool) throws {
        var changed = choice()
        changed.countsPostsSeen = isCounting
        try setChoice(changed)
    }

    /// The setting kept in a file, for a platform whose host is a program of its own
    /// with no application beside it. The file is JSON, written whole each time, and
    /// holds the host's other settings too (see `HostSettingsFile`).
    package static func file(_ file: URL) -> RecordingSetting {
        RecordingSetting(
            choice: { HostSettingsFile.read(file).choice },
            setChoice: { choice in
                // Read first, so that the other settings in the file are kept as they are.
                var settings = HostSettingsFile.read(file)
                settings.choice = choice
                try settings.write(to: file)
            }
        )
    }

    /// An environment variable that names a file to keep the setting in, in place of
    /// wherever the platform's application keeps it. As with the store's location, the
    /// browser starts the host and gives it no launch arguments of ours; the tests use
    /// it to leave a person's own setting alone.
    package static let environmentKey = "LIKE_BUTTON_SETTINGS_FILE"

    /// The setting kept in the file the environment names, or nil when it names none.
    package static func replaced(environment: [String: String] = ProcessInfo.processInfo.environment) -> RecordingSetting? {
        guard let path = environment[environmentKey], !path.isEmpty else { return nil }
        return .file(URL(fileURLWithPath: path))
    }

    /// The file `like-button-host` keeps the setting in: `settings.json` in a directory
    /// of its own where programs keep their settings on the platform (see
    /// `BrowserIntegration.supportDirectory`).
    package static func hostCommandFile(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        BrowserIntegration.supportDirectory(environment: environment)
            .appending(path: StoreLocation.reverseDomainName, directoryHint: .isDirectory)
            .appending(path: "settings.json")
    }
}
