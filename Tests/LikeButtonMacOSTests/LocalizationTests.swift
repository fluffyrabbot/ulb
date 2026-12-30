// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import LikeButtonHost
import Testing
@testable import LikeButtonMacOS

/// The module's copy is looked up in the module's own bundle, not the application's: a
/// literal given to SwiftUI bare is looked up in the main bundle, where it is never found.
/// These hold the sources, the catalog and the bundle built from it to each other.
@Suite struct LocalizationTests {
    private static let languages: Set<String> = ["es", "vi", "zh-Hans", "zh-Hant"]

    @Test func theCatalogIsCleanEnglishAndEachKeyWhollyTranslatedOrNotAtAll() throws {
        let catalog = try Catalog.load()
        #expect(catalog.sourceLanguage == "en")
        #expect(catalog.version == "1.0")
        #expect(catalog.strings.count > 1_000)
        for (key, entry) in catalog.strings {
            #expect(!key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            let translated = Set((entry.localizations ?? [:]).keys).subtracting(["en"])
            #expect(translated.isEmpty || translated == Self.languages, "\(key) has only \(translated.sorted())")
        }
    }

    @Test func everyKeyTheSourcesLookUpIsInTheCatalogAndNoOtherIs() throws {
        let sources = try SourceFile.all()
        let used = Set(sources.flatMap(\.lookups).map { Self.shape(ofLiteral: $0.literal) })
        let listed = Set(try Catalog.load().strings.keys.map(Self.shape(ofKey:)))
        #expect(used.count > 1_000)
        #expect(used.subtracting(listed).sorted() == [], "Looked up, but not in the catalog")
        #expect(listed.subtracting(used).sorted() == [], "In the catalog, but no longer looked up")
    }

    @Test func everyLookupNamesTheModulesBundle() throws {
        for file in try SourceFile.all() {
            for lookup in file.lookups where !lookup.isInModule {
                Issue.record("\(file.name):\(lookup.line) looks \(lookup.literal) up in the application’s bundle")
            }
        }
    }

    @Test func noCopyIsGivenToAViewOrAlertBare() throws {
        for file in try SourceFile.all() {
            for bare in file.bareCopy {
                Issue.record("\(file.name):\(bare.line) shows \(bare.literal) without looking it up; use String(localized:bundle:) or verbatim text")
            }
        }
    }

    @Test func theBuiltBundleHoldsTheCatalogsTranslations() throws {
        #expect(Bundle.module != Bundle.main)
        #expect(Bundle.module.bundleURL.lastPathComponent == "UniversalLikeButton_LikeButtonMacOS.bundle")
        #expect(Bundle.module.developmentLocalization == "en")
        #expect(Bundle.module.localizations.contains("en"))

        let translated = try Catalog.load().strings.filter { !($0.value.localizations ?? [:]).isEmpty }
        #expect(translated.count >= 13)
        for language in Self.languages {
            let directory = try #require(Bundle.module.path(forResource: language, ofType: "lproj"))
            let bundle = try #require(Bundle(path: directory))
            for (key, entry) in translated {
                let expected = try #require(entry.localizations?[language]?.stringUnit?.value)
                #expect(bundle.localizedString(forKey: key, value: "missing", table: nil) == expected)
            }
        }
    }

    @Test func aLookupIsAnsweredInTheLanguageAskedFor() throws {
        let entry = try #require(try Catalog.load().strings["Storage & Custody"])
        for language in Self.languages {
            var title = LocalizedStringResource("Storage & Custody", bundle: .atURL(Bundle.module.bundleURL))
            title.locale = Locale(identifier: language)
            #expect(String(localized: title) == entry.localizations?[language]?.stringUnit?.value)
        }
        #expect(SettingsPane.storage.title == "Storage & Custody")
        #expect(LocalizedCount.items(1) == "1 item")
        #expect(LocalizedCount.items(2) == "2 items")
        #expect(LocalizedCount.saved(3, kind: "link") == "3 links")
    }

    /// The core's own English names are written out again beside their lookups. Were one
    /// changed in the core alone, the two would part here.
    @Test func theCoresNamesAreTheOnesLookedUp() throws {
        var names: [(shown: String, core: String)] = []
        names += ArchiveProfile.all.flatMap {
            [($0.localizedTitle, $0.title), ($0.localizedSummary, $0.summary), ($0.localizedBehaviorSummary, $0.behaviorSummary)]
        }
        names += ReactionTemplate.all.map { ($0.localizedTitle, $0.title) }
        names += ReactionMeaning.allCases.map { ($0.localizedTitle, $0.title) }
        names += ReactionTint.allCases.map { ($0.localizedTitle, $0.rawValue.capitalized) }
        names += SymbolStyle.allCases.map { ($0.localizedTitle, $0.title) }
        names += BucketWriteLayout.allCases.flatMap { [($0.localizedDisplayName, $0.displayName), ($0.localizedShortLabel, $0.shortLabel)] }
        names += BucketNamingPreset.allCases.flatMap { [($0.localizedDisplayName, $0.displayName), ($0.localizedShortLabel, $0.shortLabel)] }
        names += ExternalReaction.Gesture.allCases.map { ($0.localizedRecordTitle, $0.recordTitle) }
        names += SitePreservationPolicy.all.flatMap { [($0.localizedSummary, $0.summary), ($0.tier.localizedTitle, $0.tier.title)] }
        names += EntityKind.allCases.map { ($0.localizedTitle, $0.title) }
        names += TranscriptCueSource.allCases.map { ($0.localizedTitle, $0.title) }
        names += AspectRatioCategory.allCases.map { ($0.localizedTitle, $0.title) }
        names += [StorageCustodyClass.canonicalDurable, .durableConfiguration, .rebuildableDisposable].map { ($0.localizedTitle, $0.title) }
        names += MarkdownExportMediaMode.allCases.map { ($0.localizedTitle, $0.title) }
        names += ArchiveImportFormat.allCases.map { ($0.localizedTitle, $0.title) }
        names += BacklogBackfillSource.allCases.flatMap {
            [($0.localizedTitle, $0.title), ($0.localizedIdentifierLabel, $0.identifierLabel), ($0.localizedTokenLabel, $0.tokenLabel)]
        }
        names += ColorSwatch.filterPresets.map { ($0.localizedName, $0.name) }
        names += SavedSmartSearch.starterTemplates().map { ($0.localizedTemplateName, $0.name) }

        let catalog = try Catalog.load()
        for name in names {
            #expect(name.shown == name.core)
            #expect(catalog.strings[name.core] != nil, "\(name.core) is not in the catalog")
        }
        for external in ExternalReaction.allCases {
            #expect(external.localizedRecordTitle == external.recordTitle)
        }
    }

    // MARK: - Keys and literals

    /// What is left of a key when its placeholders are all alike: a source does not say
    /// whether an interpolation is a number or text.
    private static func shape(ofKey key: String) -> String {
        key.replacing(/%(?:\d+\$)?(?:@|lld|d)/, with: "\u{FFFC}").replacing("%%", with: "%")
    }

    private static func shape(ofLiteral literal: String) -> String {
        var text = literal
        if text.hasPrefix("\"\"\"") {
            // The closing quotes' indentation is taken off every line.
            var lines = text.dropFirst(3).dropLast(3).split(separator: "\n", omittingEmptySubsequences: false).dropFirst()
            let indentation = lines.popLast()?.count ?? 0
            text = lines.map { String($0.dropFirst(indentation)) }.joined(separator: "\n")
        } else {
            text = String(text.dropFirst().dropLast())
        }
        var shape = ""
        var index = text.startIndex
        while index < text.endIndex {
            guard text[index] == "\\" else {
                shape.append(text[index])
                index = text.index(after: index)
                continue
            }
            index = text.index(after: index)
            switch text[index] {
            case "(":
                shape.append("\u{FFFC}")
                index = SourceFile.end(ofParenthesisAt: index, in: text)
                continue
            case "n": shape.append("\n")
            case "t": shape.append("\t")
            default: shape.append(text[index])
            }
            index = text.index(after: index)
        }
        return shape
    }
}

private struct Catalog: Decodable {
    struct Entry: Decodable {
        struct Localization: Decodable {
            struct StringUnit: Decodable { let value: String }
            let stringUnit: StringUnit?
        }
        let localizations: [String: Localization]?
    }

    let sourceLanguage: String
    let version: String
    let strings: [String: Entry]

    static func load() throws -> Catalog {
        let file = SourceFile.module.appending(path: "Resources/Localizable.xcstrings")
        return try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: file))
    }
}

/// A source of the module, read for the copy it shows.
private struct SourceFile {
    struct Copy {
        let literal: String
        let line: Int
        let isInModule: Bool
    }

    static let module = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Sources/LikeButtonMacOS")

    let name: String
    /// The literals looked up in a catalog.
    let lookups: [Copy]
    /// The literals with words in them given to a view, a menu or an alert as they are.
    let bareCopy: [Copy]

    static func all() throws -> [SourceFile] {
        let files = FileManager.default.enumerator(at: module, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return try files.filter { $0.pathExtension == "swift" }.map { try SourceFile($0) }
    }

    private init(_ file: URL) throws {
        name = file.lastPathComponent
        // Without its comments, whose examples are no copy.
        let text = try String(contentsOf: file, encoding: .utf8).replacing(/(?m)^[ \t]*\/\/.*$/, with: "")
        func copy(at quote: String.Index) -> Copy {
            let end = Self.end(ofLiteralAt: quote, in: text)
            return Copy(
                literal: String(text[quote..<end]),
                line: text[..<quote].count { $0 == "\n" } + 1,
                isInModule: text[end...].starts(with: /,\s*bundle: \.module\b/)
            )
        }
        func copies(after opening: some RegexComponent) -> [Copy] {
            text.ranges(of: opening).map { copy(at: $0.upperBound) }
        }
        let views = copies(after: /\b(?:Text|Button|Label|Toggle|Picker|Section|Menu|LabeledContent|TextField|SecureField|Stepper|DisclosureGroup|ProgressView|Link)\(\s*(?=")/)
        lookups = copies(after: /\bString\(\s*localized:\s*(?=")/) + views.filter(\.isInModule)
        bareCopy = (
            views.filter { !$0.isInModule }
                + copies(after: /\.(?:help|accessibilityLabel|accessibilityValue|accessibilityHint|alert|confirmationDialog|navigationTitle)\(\s*(?=")/)
                + copies(after: /\b(?:title|withTitle|prompt|message|messageText|informativeText|toolTip|description)(?::| =)\s*(?=")/)
        ).filter { copy in
            // The application's name, and examples of an address or a key to type, are the
            // same in every language.
            let isSameEverywhere = copy.literal.hasPrefix("\"https://")
                || ["\"ULB1…\"", "\"Universal Like Button\""].contains(copy.literal)
            return !isSameEverywhere && copy.literal.replacing(/\\\(.*?\)+/, with: "").contains(/[A-Za-z]{2}/)
        }
    }

    /// The end of the literal whose opening quote is at `start`.
    static func end(ofLiteralAt start: String.Index, in text: String) -> String.Index {
        let quote = text[start...].hasPrefix("\"\"\"") ? "\"\"\"" : "\""
        var index = text.index(start, offsetBy: quote.count)
        while !text[index...].hasPrefix(quote) {
            if text[index] == "\\" {
                index = text.index(after: index)
                if text[index] == "(" {
                    index = end(ofParenthesisAt: index, in: text)
                    continue
                }
            }
            index = text.index(after: index)
        }
        return text.index(index, offsetBy: quote.count)
    }

    /// The end of the parenthesis opened at `start`, past any literal inside it.
    static func end(ofParenthesisAt start: String.Index, in text: String) -> String.Index {
        var depth = 0
        var index = start
        repeat {
            switch text[index] {
            case "\"":
                index = end(ofLiteralAt: index, in: text)
                continue
            case "(": depth += 1
            case ")": depth -= 1
            default: break
            }
            index = text.index(after: index)
        } while depth > 0
        return index
    }
}
