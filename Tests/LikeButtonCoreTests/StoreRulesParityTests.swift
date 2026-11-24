import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct StoreRulesParityTests {
    struct StoreRules: Decodable {
        struct Limits: Decodable {
            let maximumReactionCount: Int
            let maximumReactionTitleLength: Int
            let maximumItemTitleLength: Int
        }

        struct StandardReactionSpec: Decodable {
            struct Icon: Decodable {
                let name: String
                let tint: String
            }

            let id: String
            let emoji: String
            let title: String
            let icon: Icon
        }

        struct FileNameSafeCase: Decodable {
            let input: String
            let expected: String
        }

        struct FreeNameCase: Decodable {
            let existing: [String]
            let stem: String
            let extensionName: String
            let expected: String

            enum CodingKeys: String, CodingKey {
                case existing
                case stem
                case extensionName = "extension"
                case expected
            }
        }

        struct ReactionProblemCase: Decodable {
            let title: String
            let emoji: String?
            let excluding: String?
            let expected: String?
        }

        let limits: Limits
        let tintColors: [String: String]
        let standardReactions: [StandardReactionSpec]
        let fileNameSafeCases: [FileNameSafeCase]
        let freeNameCases: [FreeNameCase]
        let reactionProblemCases: [ReactionProblemCase]
    }

    private static func loadRules() throws -> StoreRules {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(contentsOf: repository.appending(path: "TestSupport/storeRules.json"))
        return try JSONDecoder().decode(StoreRules.self, from: data)
    }

    @Test func limitsTintsAndStandardReactionsMatchStoreRules() throws {
        let rules = try Self.loadRules()
        #expect(rules.limits.maximumReactionCount == Reaction.maximumCount)
        #expect(rules.limits.maximumReactionTitleLength == Reaction.maximumTitleLength)
        #expect(rules.limits.maximumItemTitleLength == ItemStore.maximumTitleLength)

        let swiftTints = Dictionary(uniqueKeysWithValues: ReactionTint.allCases.map { ($0.rawValue, $0.hexadecimal) })
        #expect(rules.tintColors == swiftTints)

        #expect(rules.standardReactions.count == Reaction.standard.count)
        for (spec, reaction) in zip(rules.standardReactions, Reaction.standard) {
            #expect(spec.id == reaction.id.rawValue)
            #expect(spec.emoji == reaction.emoji)
            #expect(spec.title == reaction.title)
            #expect(spec.icon.name == reaction.icon.name)
            #expect(spec.icon.tint == reaction.icon.tint.rawValue)
        }
    }

    @Test func portableFileNameSafeAndFreeNameMatchStoreRules() throws {
        let rules = try Self.loadRules()
        for testCase in rules.fileNameSafeCases {
            let actual = PortableFileName.safe(testCase.input, maximumLength: rules.limits.maximumItemTitleLength)
            #expect(actual == testCase.expected, "input: \(testCase.input)")
        }

        // The name is the one the store's own placing of a file comes to, in a folder
        // that holds the names taken.
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "LikeButtonTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try Data().write(to: scratch.appending(path: "probe"))
        let foldsCase = FileManager.default.fileExists(atPath: scratch.appending(path: "PROBE").path)

        for (number, testCase) in rules.freeNameCases.enumerated() {
            // A name taken in another case is taken only where the file system folds
            // case, which the page's store takes every file system to do.
            if !foldsCase, testCase.existing.contains(where: { $0 != $0.lowercased() }) { continue }
            let folder = scratch.appending(path: "case-\(number)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in testCase.existing {
                try Data().write(to: folder.appending(path: name))
            }
            let staged = scratch.appending(path: "staged-\(number)")
            try Data().write(to: staged)
            let placed = try UniqueNameAllocator.place(
                staged, in: folder, stem: testCase.stem, fileExtension: testCase.extensionName
            )
            #expect(placed.lastPathComponent == testCase.expected, "stem: \(testCase.stem)")
        }
    }

    @Test func reactionProblemMatchesStoreRules() throws {
        let rules = try Self.loadRules()
        for testCase in rules.reactionProblemCases {
            let problem = ReactionProblem.of(
                emoji: testCase.emoji,
                title: testCase.title,
                among: Reaction.standard,
                excluding: testCase.excluding.map { ReactionID($0) }
            )
            #expect(problem?.message == testCase.expected, "title: \(testCase.title)")
        }
    }
}
