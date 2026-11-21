import Foundation
import LikeButtonCore

/// Which external reactions the person has the record of turned on.
///
/// The setting is the application's: it is kept wherever the platform's application
/// keeps its settings, and the browser extension keeps none of its own. The host
/// reads it for each request, refuses to record what is turned off, says how it stands
/// in every reply, and sets it when the switch in the browser asks.
package struct RecordingSetting: Sendable {
    /// The external reactions that are recorded. None until the person turns one on.
    package var recorded: @Sendable () -> Set<ExternalReaction>
    /// Turns the record of an external reaction on or off, and keeps that.
    package var setRecorded: @Sendable (ExternalReaction, Bool) throws -> Void

    package init(
        recorded: @escaping @Sendable () -> Set<ExternalReaction>,
        setRecorded: @escaping @Sendable (ExternalReaction, Bool) throws -> Void
    ) {
        self.recorded = recorded
        self.setRecorded = setRecorded
    }

    /// The identifiers of what is recorded with one turned on or off, in order. An
    /// identifier this version does not know is one a later version kept, and stays.
    package static func identifiers(_ kept: [String], setting external: ExternalReaction, recorded: Bool) -> [String] {
        var identifiers = Set(kept)
        if recorded {
            identifiers.insert(external.rawValue)
        } else {
            identifiers.remove(external.rawValue)
        }
        return identifiers.sorted()
    }

    /// The setting kept in a file, for a platform whose host is a program of its own
    /// with no application beside it. The file is JSON, written whole each time.
    package static func file(_ file: URL) -> RecordingSetting {
        RecordingSetting(
            recorded: { Set(SettingsFile.read(file).recordedExternalReactions.compactMap(ExternalReaction.init(rawValue:))) },
            setRecorded: { external, recorded in
                var settings = SettingsFile.read(file)
                settings.recordedExternalReactions = identifiers(settings.recordedExternalReactions, setting: external, recorded: recorded)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(settings).write(to: file, options: .atomic)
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

    /// What the file holds. A file that is missing or cannot be read holds nothing,
    /// which is everything turned off.
    private struct SettingsFile: Codable {
        var version = 1
        var recordedExternalReactions: [String] = []

        static func read(_ file: URL) -> SettingsFile {
            guard let data = try? Data(contentsOf: file), let settings = try? JSONDecoder().decode(SettingsFile.self, from: data) else {
                return SettingsFile()
            }
            return settings
        }
    }
}
