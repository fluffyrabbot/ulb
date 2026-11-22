import Foundation
import LikeButtonCore

/// What the file of the host's settings holds, for a platform whose host is a program
/// of its own with no application beside it: the record of external reactions and the
/// count of posts seen (see `RecordingSetting`), and the orientation of the reaction bar
/// (see `ReactionBarSetting`). Each setting reads the file and writes it whole with its
/// own part changed, so the others are kept.
///
/// A file that is missing or cannot be read holds no choice, which is everything
/// recorded, nothing counted and the bar in a row, and so does what a file leaves out:
/// one from before everything was recorded unless turned off says nothing this reads.
struct HostSettingsFile: Codable {
    var version = 2
    var recordsExternalReactions = true
    var excludedExternalReactions: [String] = []
    var countsPostsSeen = false
    var reactionBarOrientation = Orientation.horizontal

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        recordsExternalReactions = try container.decodeIfPresent(Bool.self, forKey: .recordsExternalReactions) ?? true
        excludedExternalReactions = try container.decodeIfPresent([String].self, forKey: .excludedExternalReactions) ?? []
        countsPostsSeen = try container.decodeIfPresent(Bool.self, forKey: .countsPostsSeen) ?? false
        // An orientation this host does not know leaves the bar in a row and the rest as it reads.
        reactionBarOrientation = (try? container.decodeIfPresent(String.self, forKey: .reactionBarOrientation))
            .flatMap(Orientation.init(rawValue:)) ?? .horizontal
    }

    var choice: RecordingChoice {
        get {
            RecordingChoice(
                isRecording: recordsExternalReactions, excludedIdentifiers: excludedExternalReactions, countsPostsSeen: countsPostsSeen
            )
        }
        set {
            recordsExternalReactions = newValue.isRecording
            excludedExternalReactions = newValue.excludedIdentifiers
            countsPostsSeen = newValue.countsPostsSeen
        }
    }

    static func read(_ file: URL) -> HostSettingsFile {
        guard let data = try? Data(contentsOf: file), let settings = try? JSONDecoder().decode(HostSettingsFile.self, from: data) else {
            return HostSettingsFile()
        }
        return settings
    }

    func write(to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: file, options: .atomic)
    }
}
