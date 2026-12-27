// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct Wave5LocalizationTests {
    @Test func pseudolocalizerTransformsTextExpandsLengthAndPreservesFormatSpecifiers() {
        let sample = "Saved %@ under %2$@ (%lld items, 100%% done)."
        let transformed = Pseudolocalizer.transform(sample)
        #expect(transformed.hasPrefix("["))
        #expect(transformed.hasSuffix("]"))
        #expect(transformed.count > sample.count)
        #expect(transformed.contains("%@"))
        #expect(transformed.contains("%2$@"))
        #expect(transformed.contains("%lld"))
        #expect(transformed.contains("%%"))
        #expect(Pseudolocalizer.formatSpecifiers(in: transformed) == Pseudolocalizer.formatSpecifiers(in: sample))
        #expect(Pseudolocalizer.transform("") == "")
    }

    @Test func macOSAndIOSStringCatalogsAreValidEnglishCanonicalAndPseudolocalizeCleanly() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let catalogPaths = [
            "Application/Localizable.xcstrings",
            "iOS/App/Localizable.xcstrings",
        ]

        for relativePath in catalogPaths {
            let url = repoRoot.appending(path: relativePath)
            let data = try Data(contentsOf: url)
            let catalog = try JSONDecoder().decode(StringCatalogDocument.self, from: data)
            #expect(catalog.sourceLanguage == "en", "Expected English sourceLanguage in \(relativePath)")
            #expect(catalog.version == "1.0", "Expected String Catalog v1.0 in \(relativePath)")
            #expect(!catalog.strings.isEmpty, "Expected populated entries in \(relativePath)")

            for (key, entry) in catalog.strings {
                #expect(!key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                let locales = Set(entry.localizations?.keys.map { $0 } ?? [])
                // No unreviewed machine-translated non-English locales should be bundled.
                #expect(locales.isSubset(of: ["en"]), "Unexpected non-English locale in \(relativePath) for key '\(key)': \(locales)")
                let enValue = try #require(entry.localizations?["en"]?.stringUnit?.value)
                let pseudo = Pseudolocalizer.transform(enValue)
                #expect(
                    Pseudolocalizer.formatSpecifiers(in: pseudo) == Pseudolocalizer.formatSpecifiers(in: enValue),
                    "Format specifier mismatch after pseudolocalization in \(relativePath) for '\(key)'"
                )
            }
        }
    }
}
