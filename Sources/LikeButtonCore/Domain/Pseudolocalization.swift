// SPDX-License-Identifier: MIT

import Foundation

/// Deterministic English-canonical pseudolocalization utility for verifying string externalization,
/// format-specifier safety, and layout headroom (~35% text expansion + accented glyphs) without
/// shipping unreviewed machine-translated locales.
public enum Pseudolocalizer: Sendable {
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

    /// Transforms an English string into an accented, length-expanded pseudolocalized string
    /// while preserving Apple `String(format:)` placeholders (`%@`, `%lld`, `%1$@`, `%%`, etc.).
    public static func transform(_ input: String) -> String {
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

        // Pad ~35% length expansion to stress narrow & RTL UI surfaces.
        let padCount = max(2, Int((Double(max(1, letterCount)) * 0.35).rounded(.up)))
        let padding = String(repeating: "·", count: min(padCount, 24))
        out.append(" ")
        out.append(padding)
        out.append("]")
        return out
    }

    /// Extracts ordered printf/Foundation format specifiers from `input` for parity checks.
    public static func formatSpecifiers(in input: String) -> [String] {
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
        // Optional positional index e.g. `1$`
        let posStart = cursor
        while cursor < text.endIndex, text[cursor].isNumber {
            cursor = text.index(after: cursor)
        }
        if cursor < text.endIndex, text[cursor] == "$" {
            cursor = text.index(after: cursor)
        } else {
            cursor = posStart
        }

        // Flags, width, precision, length modifiers
        while cursor < text.endIndex, "+- #0123456789.*hlLzjtq".contains(text[cursor]) {
            cursor = text.index(after: cursor)
        }
        if cursor < text.endIndex, "@dDuUxXoOfeEgGcCsSpPaAF".contains(text[cursor]) {
            return text.index(after: cursor)
        }
        return next
    }
}

/// Structural validator for Apple `.xcstrings` String Catalogs (v1.0).
public struct StringCatalogDocument: Decodable, Sendable {
    public struct Entry: Decodable, Sendable {
        public struct Localization: Decodable, Sendable {
            public struct StringUnit: Decodable, Sendable {
                public let state: String
                public let value: String
            }
            public let stringUnit: StringUnit?
        }
        public let comment: String?
        public let extractionState: String?
        public let localizations: [String: Localization]?
    }

    public let sourceLanguage: String
    public let version: String
    public let strings: [String: Entry]
}
