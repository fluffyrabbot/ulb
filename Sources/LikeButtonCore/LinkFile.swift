import Foundation

/// A link kept as a file that the platform's file manager opens in a browser.
///
/// Apple platforms have the `.webloc` file, a property list holding the address under
/// `URL`. Windows has the `.url` file, an Internet shortcut, which Linux desktops and
/// the Finder open too. A new link is written in the form its own platform opens;
/// both forms are read on every platform, so a store carried from one to another keeps
/// its links.
enum LinkFile {
    static let propertyListExtension = "webloc"
    static let internetShortcutExtension = "url"

    /// The extension of the file a new link is written to on this platform.
    static var filenameExtension: String {
        #if canImport(Darwin)
        propertyListExtension
        #else
        internetShortcutExtension
        #endif
    }

    /// Whether files with this extension, in any case, are read as links.
    static func isLink(filenameExtension: String) -> Bool {
        [propertyListExtension, internetShortcutExtension].contains(filenameExtension.lowercased())
    }

    /// The contents of a new link file, in the form `filenameExtension` names.
    static func contents(linkingTo url: URL) throws -> Data {
        #if canImport(Darwin)
        return try PropertyListSerialization.data(fromPropertyList: ["URL": url.absoluteString], format: .xml, options: 0)
        #else
        return internetShortcut(linkingTo: url)
        #endif
    }

    /// An Internet shortcut: an `InternetShortcut` section whose `URL` key is the address.
    static func internetShortcut(linkingTo url: URL) -> Data {
        Data("[InternetShortcut]\r\nURL=\(url.absoluteString)\r\n".utf8)
    }

    /// The address a link file holds, read in the form its extension names; nil when
    /// the file cannot be read as that form.
    static func url(in file: URL) -> URL? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        switch file.pathExtension.lowercased() {
        case propertyListExtension:
            guard let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let address = list["URL"] as? String
            else { return nil }
            return URL(string: address)
        case internetShortcutExtension:
            guard let text = String(data: data, encoding: .utf8) else { return nil }
            var isInShortcutSection = false
            for line in text.split(whereSeparator: \.isNewline) {
                let line = line.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("[") {
                    isInShortcutSection = line.caseInsensitiveCompare("[InternetShortcut]") == .orderedSame
                } else if isInShortcutSection, line.prefix(4).caseInsensitiveCompare("URL=") == .orderedSame {
                    let address = line.dropFirst(4).trimmingCharacters(in: .whitespaces)
                    return address.isEmpty ? nil : URL(string: address)
                }
            }
            return nil
        default:
            return nil
        }
    }
}
