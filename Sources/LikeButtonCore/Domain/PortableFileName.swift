// SPDX-License-Identifier: MIT

import Foundation

/// What a file or folder name may hold so that every platform's file systems take it.
///
/// Windows is the strictest: it refuses nine characters and every control character,
/// drops a dot or space a name ends with, and keeps some names for devices. A name the
/// application makes follows all of that on every platform, so a store carried to
/// another one arrives whole. Names are written in one Unicode form, the composed
/// one (NFC), since Linux and Windows take the two forms of an accented letter for
/// two names.
///
/// A name a person gives a file or folder by hand is taken as it is.
public enum PortableFileName {
    /// Maximum single path-component byte length enforced across macOS, Linux, and Windows.
    public static let maximumFileNameUTF8Bytes = 255

    /// The characters that separate the parts of a path or of a name somewhere.
    static let separators: Set<Unicode.Scalar> = ["/", "\\", ":", "|"]
    /// The other characters Windows refuses in a name.
    static let otherForbiddenCharacters: Set<Unicode.Scalar> = ["*", "?", "\"", "<", ">"]
    static let forbiddenCharacters = separators.union(otherForbiddenCharacters)

    /// The names Windows keeps for devices, whatever their case and whatever extension follows.
    static let deviceNames: Set<String> = Set(
        ["CON", "PRN", "AUX", "NUL"] + (0...9).flatMap { ["COM\($0)", "LPT\($0)"] }
    )

    /// Whether Windows keeps a name for a device: `NUL`, and `nul.txt` as well.
    public static func isDeviceName(_ name: String) -> Bool {
        let stem = name.prefix { $0 != "." }.trimmingCharacters(in: .whitespaces)
        return deviceNames.contains(stem.uppercased())
    }

    /// Whether a character can be no part of a name: one Windows refuses, or a control
    /// character. A character is judged by all it is made of, so one of these with an
    /// accent put on it is refused as well.
    public static func isForbidden(_ character: Character) -> Bool {
        character.unicodeScalars.contains { forbiddenCharacters.contains($0) || $0.properties.generalCategory == .control }
    }

    /// A string in the Unicode form names are written in.
    public static func composed(_ string: String) -> String {
        string.precomposedStringWithCanonicalMapping
    }

    /// Truncates `string` cleanly at grapheme-cluster boundaries so its UTF-8 encoding does
    /// not exceed `limit` bytes.
    public static func truncatedToUTF8Bytes(_ string: String, limit: Int) -> String {
        guard limit > 0 else { return "" }
        var result = ""
        var bytes = 0
        for character in string {
            let charBytes = character.utf8.count
            if bytes + charBytes > limit { break }
            result.append(character)
            bytes += charBytes
        }
        return result
    }

    /// A string made fit to be part of a name: in the composed form; a separator
    /// becomes a hyphen, a double quotation mark a single one, and the other characters
    /// Windows refuses are left out; runs of spaces and control characters become one
    /// space, with none at either end; no dot at the start; and at most `maximumLength`
    /// characters. A dot may end it, as a sentence's does: what ends a whole name is
    /// seen to where the name is made (see `name(stem:suffix:fileExtension:)`).
    public static func safe(_ string: String, maximumLength: Int) -> String {
        var scalars = String.UnicodeScalarView()
        var lastWasSpace = true
        for scalar in composed(string).unicodeScalars {
            if separators.contains(scalar) {
                scalars.append("-")
                lastWasSpace = false
            } else if scalar == "\"" {
                scalars.append("'")
                lastWasSpace = false
            } else if otherForbiddenCharacters.contains(scalar) {
                continue
            } else if scalar.properties.isWhitespace || scalar.properties.generalCategory == .control {
                if !lastWasSpace { scalars.append(" ") }
                lastWasSpace = true
            } else {
                scalars.append(scalar)
                lastWasSpace = false
            }
        }
        var result = String(scalars)
        while let first = result.unicodeScalars.first, first == "." || first == " " {
            result.unicodeScalars.removeFirst()
        }
        result = String(result.prefix(maximumLength))
        while result.unicodeScalars.last == " " { result.unicodeScalars.removeLast() }
        return result
    }

    /// The whole name a stem, optional collision suffix, and extension make, bounded to
    /// `maximumFileNameUTF8Bytes - reservedTrailingUTF8Bytes` UTF-8 bytes without splitting
    /// multi-byte characters or losing `suffix`/extension.
    /// With no extension, any trailing dot or space Windows would strip is removed.
    public static func name(
        stem: String,
        suffix: String = "",
        fileExtension: String,
        reservedTrailingUTF8Bytes: Int = 0
    ) -> String {
        let effectiveMax = max(16, maximumFileNameUTF8Bytes - max(0, reservedTrailingUTF8Bytes))
        var ext = fileExtension
        if ext.utf8.count > 64 {
            ext = truncatedToUTF8Bytes(ext, limit: 64)
        }
        let extensionPart = ext.isEmpty ? "" : ".\(ext)"
        let budget = max(1, effectiveMax - suffix.utf8.count - extensionPart.utf8.count)
        var boundedStem = truncatedToUTF8Bytes(stem, limit: budget)
        if extensionPart.isEmpty && suffix.isEmpty {
            while let last = boundedStem.unicodeScalars.last, last == "." || last == " " {
                boundedStem.unicodeScalars.removeLast()
            }
        }
        var whole = "\(boundedStem)\(suffix)\(extensionPart)"
        if extensionPart.isEmpty {
            while let last = whole.unicodeScalars.last, last == "." || last == " " {
                whole.unicodeScalars.removeLast()
            }
        }
        if isDeviceName(whole) {
            let escapedStem: String
            if let dot = boundedStem.firstIndex(of: ".") {
                escapedStem = "\(boundedStem[..<dot])_\(boundedStem[dot...])"
            } else {
                escapedStem = "\(boundedStem)_"
            }
            let reboundedStem = truncatedToUTF8Bytes(escapedStem, limit: budget)
            whole = "\(reboundedStem)\(suffix)\(extensionPart)"
            if extensionPart.isEmpty {
                while let last = whole.unicodeScalars.last, last == "." || last == " " {
                    whole.unicodeScalars.removeLast()
                }
            }
        }
        if whole.utf8.count > effectiveMax {
            whole = truncatedToUTF8Bytes(whole, limit: effectiveMax)
        }
        return whole
    }
}
