// SPDX-License-Identifier: MIT

import Foundation

/// The folders of a person's account as the freedesktop.org specifications say to find
/// them, which is how Linux desktops and browsers do: from the environment first.
public enum XDGDirectories {
    /// The home folder: `HOME` when it is an absolute path, else the account's own.
    public static func home(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        absoluteDirectory(environment["HOME"]) ?? FileManager.default.homeDirectoryForCurrentUser
    }

    /// Where programs keep their settings: `XDG_CONFIG_HOME`, else `.config` in the home folder.
    public static func configuration(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        absoluteDirectory(environment["XDG_CONFIG_HOME"])
            ?? home(environment: environment).appending(path: ".config", directoryHint: .isDirectory)
    }

    /// Where programs keep their data: `XDG_DATA_HOME`, else `.local/share` in the home folder.
    public static func data(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        absoluteDirectory(environment["XDG_DATA_HOME"])
            ?? home(environment: environment).appending(path: ".local/share", directoryHint: .isDirectory)
    }

    /// Where programs keep non-essential cached data: `XDG_CACHE_HOME`, else `.cache` in the home folder.
    public static func cache(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        absoluteDirectory(environment["XDG_CACHE_HOME"])
            ?? home(environment: environment).appending(path: ".cache", directoryHint: .isDirectory)
    }

    /// The Downloads folder: the one the desktop names in `user-dirs.dirs`, which may be
    /// called something else in the person's language, else `Downloads` in the home folder.
    public static func downloads(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let home = home(environment: environment)
        let file = configuration(environment: environment).appending(path: "user-dirs.dirs")
        if let text = try? String(contentsOf: file, encoding: .utf8),
           let named = userDirectory("XDG_DOWNLOAD_DIR", in: text, home: home) {
            return named
        }
        return home.appending(path: "Downloads", directoryHint: .isDirectory)
    }

    /// The folder a line of `user-dirs.dirs` gives a name: `NAME="$HOME/relative"` or
    /// `NAME="/absolute"`. Nil when no line gives it, or gives it in another form, or
    /// gives the home folder itself, which is how a desktop says there is none.
    static func userDirectory(_ name: String, in text: String, home: URL) -> URL? {
        for line in text.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("\(name)=") else { continue }
            var value = String(line.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces)
            guard value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") else { return nil }
            value = String(value.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
            if value.hasPrefix("$HOME/") {
                let relative = String(value.dropFirst("$HOME/".count))
                return relative.isEmpty ? nil : home.appending(path: relative, directoryHint: .isDirectory)
            }
            return value == "$HOME" ? nil : absoluteDirectory(value)
        }
        return nil
    }

    private static func absoluteDirectory(_ path: String?) -> URL? {
        guard let path, path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}
