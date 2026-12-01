import Foundation
import Testing
@testable import LikeButtonPageAssets

@Suite struct PageAssetGeneratorTests {
    @Test func jsonStringRoundTripsControlCharactersAndPreservesSlashes() throws {
        let original = "line one\nline two\t\u{0001} \"quote\" \\ https://example.com/é"
        let encoded = PageAssetGenerator.jsonValue(original)
        #expect(!encoded.contains("\n"))
        #expect(encoded.contains("https://example.com/é"))
        #expect(try JSONDecoder().decode(String.self, from: Data(encoded.utf8)) == original)
    }

    @Test func whatIsGeneratedIsWhatThePageHolds() throws {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let pageDirectory = repository.appending(path: "docs", directoryHint: .isDirectory)

        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appending(path: "page-assets-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let counts = try PageAssetGenerator.write(to: temporaryDirectory)
        #expect(counts.iconCount == PageAssetGenerator.pageIconNames.count)
        #expect(counts.registryCount > 100)

        for fileName in ["tablerIconPaths.js", "reactionRegistry.js", "archiveProfiles.js"] {
            let actual = try String(contentsOf: temporaryDirectory.appending(path: fileName), encoding: .utf8)
            // A checkout on Windows may end the page's lines its own way; what is
            // generated ends them one way everywhere.
            let expected = try String(contentsOf: pageDirectory.appending(path: fileName), encoding: .utf8)
                .replacingOccurrences(of: "\r\n", with: "\n")
            #expect(actual == expected, "\(fileName) is out of sync; run `swift run like-button-page-assets docs`")
        }
    }
}
