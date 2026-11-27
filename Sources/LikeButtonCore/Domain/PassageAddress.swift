// SPDX-License-Identifier: MIT

import Foundation

/// The address of a passage on a page: the page's own, with a text fragment that names
/// the passage, which a browser scrolls to and marks when the address is opened.
///
/// A short passage is named whole, and a longer one by its first and last words. A
/// browser finds each of those within one block of the page (a paragraph, a list
/// item, a table's cell) and never across two, so they are taken from one block each:
/// a block ends where the copied text has a new line or a tab. A first block of a
/// word or two, such as a short heading, is likely to be found earlier on the page as
/// well, so it is given as what stands before the passage, and the passage is named
/// from the block after it.
///
/// A page that has since changed, or that has the same words earlier, opens as it is
/// or at the earlier place. `PageTests/passages` holds the passages a browser is seen
/// to go to.
public enum PassageAddress {
    /// The most words a passage has and is still named whole.
    static let mostWordsNamedWhole = 8
    /// How many words name each end of a longer passage.
    static let wordsNamingAnEnd = 4
    /// The fewest words a first block has and still names where the passage starts.
    static let fewestWordsNamingTheStart = 3
    /// The longest fragment made, in characters: an address is not for holding a text.
    static let maximumDirectiveLength = 600

    public static func address(of text: String, on page: URL) -> URL? {
        guard WebURL(page) != nil else { return nil }
        let blocks = text.split(whereSeparator: { $0.isNewline || $0 == "\t" })
            .map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
            .filter { !$0.isEmpty }
        guard let first = blocks.first else { return nil }
        var precedingWords = ""
        var named = blocks[...]
        if blocks.count > 1, first.count < fewestWordsNamingTheStart {
            precedingWords = encoded(first) + "-,"
            named = blocks.dropFirst()
        }
        guard let start = named.first, let end = named.last else { return nil }
        let directive: String
        if named.count == 1, start.count <= mostWordsNamedWhole {
            directive = precedingWords + encoded(start)
        } else {
            directive = precedingWords + encoded(start.prefix(wordsNamingAnEnd)) + "," + encoded(end.suffix(wordsNamingAnEnd))
        }
        guard directive.count <= maximumDirectiveLength,
              var components = URLComponents(url: page, resolvingAgainstBaseURL: false)
        else { return nil }
        // A fragment the page's address has already is kept, without any passage it named.
        let anchor = (components.percentEncodedFragment ?? "").components(separatedBy: ":~:")[0]
        components.percentEncodedFragment = "\(anchor):~:text=\(directive)"
        return components.url
    }

    /// What a text fragment leaves as it is. A hyphen, a comma and an ampersand part
    /// one term of a fragment from the next, so in a word they are encoded.
    private static let unencoded = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._~"
    )

    private static func encoded(_ words: some Sequence<String>) -> String {
        words.joined(separator: " ").addingPercentEncoding(withAllowedCharacters: unencoded) ?? ""
    }
}
