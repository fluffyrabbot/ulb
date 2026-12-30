// SPDX-License-Identifier: MIT

import Foundation
import Testing

/// Deterministic English-canonical pseudolocalization helper for verifying string externalization,
/// format-specifier safety, and layout headroom (~35% text expansion + accented glyphs).
private enum Pseudolocalizer {
    private static let accented: [Character: Character] = [
        "A": "Å", "B": "Ɓ", "C": "Ç", "D": "Ð", "E": "É", "F": "Ƒ", "G": "Ĝ", "H": "Ĥ",
        "I": "Î", "J": "Ĵ", "K": "Ķ", "L": "Ļ", "M": "Ṁ", "N": "Ñ", "O": "Ø", "P": "Þ",
        "Q": "Ǫ", "R": "Ŕ", "S": "Š", "T": "Ţ", "U": "Û", "V": "Ṽ", "W": "Ŵ", "X": "Ẍ",
        "Y": "Ý", "Z": "Ž",
        "a": "å", "b": "ƀ", "c": "ç", "d": "ď", "e": "é", "f": "ƒ", "g": "ĝ", "h": "ĥ",
        "i": "î", "j": "ĵ", "k": "ķ", "l": "ļ", "m": "ṁ", "n": "ñ", "o": "ø", "p": "þ",
        "q": "ǫ", "r": "ŕ", "s": "š", "t": "ţ", "u": "û", "v": "ṽ", "w": "ŵ", "x": "ẍ",
        "y": "ý", "z": "ž",
    ]

    static func transform(_ input: String) -> String {
        guard !input.isEmpty else { return input }
        var out = "["
        var index = input.startIndex
        var letterCount = 0

        while index < input.endIndex {
            let ch = input[index]
            if ch == "%" {
                let specifierEnd = consumeFormatSpecifier(in: input, from: index)
                out.append(contentsOf: input[index..<specifierEnd])
                index = specifierEnd
                continue
            }
            if let mapped = accented[ch] {
                out.append(mapped)
                letterCount += 1
            } else {
                out.append(ch)
            }
            index = input.index(after: index)
        }

        let padCount = max(2, Int((Double(max(1, letterCount)) * 0.35).rounded(.up)))
        let padding = String(repeating: "·", count: min(padCount, 24))
        out.append(" ")
        out.append(padding)
        out.append("]")
        return out
    }

    static func formatSpecifiers(in input: String) -> [String] {
        var result: [String] = []
        var index = input.startIndex
        while index < input.endIndex {
            if input[index] == "%" {
                let end = consumeFormatSpecifier(in: input, from: index)
                let token = String(input[index..<end])
                if token != "%%" {
                    result.append(token)
                }
                index = end
            } else {
                index = input.index(after: index)
            }
        }
        return result
    }

    private static func consumeFormatSpecifier(in text: String, from start: String.Index) -> String.Index {
        let next = text.index(after: start)
        guard next < text.endIndex else { return next }
        if text[next] == "%" { return text.index(after: next) }

        var cursor = next
        let posStart = cursor
        while cursor < text.endIndex, text[cursor].isNumber {
            cursor = text.index(after: cursor)
        }
        if cursor < text.endIndex, text[cursor] == "$" {
            cursor = text.index(after: cursor)
        } else {
            cursor = posStart
        }

        while cursor < text.endIndex, "+- #0123456789.*hlLzjtq".contains(text[cursor]) {
            cursor = text.index(after: cursor)
        }
        if cursor < text.endIndex, "@dDuUxXoOfeEgGcCsSpPaAF".contains(text[cursor]) {
            return text.index(after: cursor)
        }
        return next
    }
}

private struct StringCatalogDocument: Decodable {
    struct Entry: Decodable {
        struct Localization: Decodable {
            struct StringUnit: Decodable {
                let state: String
                let value: String
            }
            let stringUnit: StringUnit?
        }
        let comment: String?
        let extractionState: String?
        let localizations: [String: Localization]?
    }

    let sourceLanguage: String
    let version: String
    let strings: [String: Entry]
}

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

        // How many entries of each catalog had been translated when it was last changed by
        // hand. A key added since waits for the next translation campaign; none goes back.
        let catalogs = [
            "Application/Localizable.xcstrings": 19,
            "iOS/App/Localizable.xcstrings": 8,
            "Sources/LikeButtonMacOS/Resources/Localizable.xcstrings": 13,
        ]

        for (relativePath, translatedCount) in catalogs {
            let url = repoRoot.appending(path: relativePath)
            let data = try Data(contentsOf: url)
            let catalog = try JSONDecoder().decode(StringCatalogDocument.self, from: data)
            #expect(catalog.sourceLanguage == "en", "Expected English sourceLanguage in \(relativePath)")
            #expect(catalog.version == "1.0", "Expected String Catalog v1.0 in \(relativePath)")
            #expect(!catalog.strings.isEmpty, "Expected populated entries in \(relativePath)")

            let approvedLocales: Set<String> = ["zh-Hans", "zh-Hant", "es", "vi"]
            #expect(
                catalog.strings.values.count { $0.localizations?.isEmpty == false } >= translatedCount,
                "Translations were lost from \(relativePath)"
            )

            for (key, entry) in catalog.strings {
                #expect(!key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                let locales = Set(entry.localizations?.keys.map { $0 } ?? []).subtracting(["en"])
                // Only the San Jose campaign locales are bundled, and a key has all of them
                // or, until its campaign, none. English is the key itself unless given.
                #expect(
                    locales.isEmpty || locales == approvedLocales,
                    "Locale set mismatch in \(relativePath) for key '\(key)': \(locales)"
                )
                let enValue = entry.localizations?["en"]?.stringUnit?.value ?? key
                let enCanonicalSpecs = Pseudolocalizer.formatSpecifiers(in: enValue)
                    .map { $0.replacingOccurrences(of: #"^%\d+\$"#, with: "%", options: .regularExpression) }
                    .sorted()
                for locale in locales {
                    let locValue = try #require(entry.localizations?[locale]?.stringUnit?.value)
                    #expect(!locValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty \(locale) value for '\(key)'")
                    let locCanonicalSpecs = Pseudolocalizer.formatSpecifiers(in: locValue)
                        .map { $0.replacingOccurrences(of: #"^%\d+\$"#, with: "%", options: .regularExpression) }
                        .sorted()
                    #expect(
                        locCanonicalSpecs == enCanonicalSpecs,
                        "Format specifier mismatch in \(relativePath) [\(locale)] for '\(key)': \(locCanonicalSpecs) != \(enCanonicalSpecs)"
                    )
                }
                let pseudo = Pseudolocalizer.transform(enValue)
                #expect(
                    Pseudolocalizer.formatSpecifiers(in: pseudo) == Pseudolocalizer.formatSpecifiers(in: enValue),
                    "Format specifier mismatch after pseudolocalization in \(relativePath) for '\(key)'"
                )
            }
        }
    }
}
