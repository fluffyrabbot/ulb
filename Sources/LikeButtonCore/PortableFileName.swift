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
    /// The characters that separate the parts of a path or of a name somewhere.
    static let separators: Set<Unicode.Scalar> = ["/", "\\", ":", "|"]
    /// The other characters Windows refuses in a name.
    static let otherForbiddenCharacters: Set<Unicode.Scalar> = ["*", "?", "\"", "<", ">"]
    static let forbiddenCharacters = separators.union(otherForbiddenCharacters)

    /// The names Windows keeps for devices, whatever their case and whatever extension follows.
    static let deviceNames: Set<String> = Set(
        ["CON", "PRN", "AUX", "NUL"] + (1...9).flatMap { ["COM\($0)", "LPT\($0)"] }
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

    /// A string made fit to be part of a name: in the composed form; a separator
    /// becomes a hyphen, a double quotation mark a single one, and the other characters
    /// Windows refuses are left out; runs of spaces and control characters become one
    /// space, with none at either end; no dot at the start; and at most `maximumLength`
    /// characters. A dot may end it, as a sentence's does: what ends a whole name is
    /// seen to where the name is made (see `name(stem:fileExtension:)`).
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
        while result.unicodeScalars.first == "." { result.unicodeScalars.removeFirst() }
        result = String(result.prefix(maximumLength))
        while result.unicodeScalars.last == " " { result.unicodeScalars.removeLast() }
        return result
    }

    /// The whole name a stem and an extension make, joined by a dot. With no extension
    /// the stem is the name, less any dot or space it ends with, which Windows would drop.
    public static func name(stem: String, fileExtension: String) -> String {
        guard fileExtension.isEmpty else { return "\(stem).\(fileExtension)" }
        var name = stem
        while let last = name.unicodeScalars.last, last == "." || last == " " { name.unicodeScalars.removeLast() }
        return name
    }
}
