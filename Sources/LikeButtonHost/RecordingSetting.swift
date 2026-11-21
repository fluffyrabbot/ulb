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
    /// with no application beside it. The file is JSON, written whole each time.
    package static func file(_ file: URL) -> RecordingSetting {
        RecordingSetting(
            choice: { SettingsFile.read(file).choice },
            setChoice: { choice in
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(SettingsFile(choice)).write(to: file, options: .atomic)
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

    /// What the file holds. A file that is missing or cannot be read holds no choice,
    /// which is everything recorded and nothing counted, and so does what a file leaves out: one from
    /// before everything was recorded unless turned off says nothing this reads.
    private struct SettingsFile: Codable {
        var version = 2
        var recordsExternalReactions = true
        var excludedExternalReactions: [String] = []
        var countsPostsSeen = false

        init(_ choice: RecordingChoice = .everything) {
            recordsExternalReactions = choice.isRecording
            excludedExternalReactions = choice.excludedIdentifiers
            countsPostsSeen = choice.countsPostsSeen
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            recordsExternalReactions = try container.decodeIfPresent(Bool.self, forKey: .recordsExternalReactions) ?? true
            excludedExternalReactions = try container.decodeIfPresent([String].self, forKey: .excludedExternalReactions) ?? []
            countsPostsSeen = try container.decodeIfPresent(Bool.self, forKey: .countsPostsSeen) ?? false
        }

        var choice: RecordingChoice {
            RecordingChoice(
                isRecording: recordsExternalReactions, excludedIdentifiers: excludedExternalReactions, countsPostsSeen: countsPostsSeen
            )
        }

        static func read(_ file: URL) -> SettingsFile {
            guard let data = try? Data(contentsOf: file), let settings = try? JSONDecoder().decode(SettingsFile.self, from: data) else {
                return SettingsFile()
            }
            return settings
        }
    }
}
