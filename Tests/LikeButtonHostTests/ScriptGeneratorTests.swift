import Foundation
import Testing
import LikeButtonCore
@testable import LikeButtonScriptGenerator

@Suite struct ScriptGeneratorTests {
    @Test func jsonStringRoundTripsControlCharactersAndPreservesSlashes() throws {
        let original = "line one\nline two\t\u{0001} \"quote\" \\ https://example.com/é"
        let encoded = ScriptGenerator.jsonValue(original)
        #expect(!encoded.contains("\n"))
        #expect(encoded.contains("https://example.com/é"))
        #expect(try JSONDecoder().decode(String.self, from: Data(encoded.utf8)) == original)
    }

    @Test func whatIsGeneratedIsWhatTheRepositoryHolds() throws {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let files = try ScriptGenerator.files()
        #expect(files.map(\.path) == [
            "docs/tablerIconPaths.js", "docs/reactionRegistry.js", "docs/archiveProfiles.js",
            "BrowserExtension/requestDefinition.js",
        ])
        #expect(ReactionRegistry.entries.count > 100)

        for file in files {
            // A checkout on Windows may end the file's lines its own way; what is
            // generated ends them one way everywhere.
            let held = try String(contentsOf: repository.appending(path: file.path), encoding: .utf8)
                .replacingOccurrences(of: "\r\n", with: "\n")
            #expect(file.contents == held, "\(file.path) is out of sync; run `swift run like-button-script-generator`")
        }
    }
}
