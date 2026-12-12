// SPDX-License-Identifier: MIT

import Foundation

/// Where the item store lives on this machine.
///
/// A new store is `Universal Like Button` in the home folder. That is no folder the
/// system guards, so neither the application nor a browser is asked for access to it,
/// and no folder that is cleared out or synchronised without the person choosing so.
/// The person may keep the store anywhere else; the application keeps that choice
/// (see `launchArgumentKey`).
public enum StoreLocation {
    /// An environment variable that replaces the default location. The native messaging
    /// host is started by the browser, which gives it no launch arguments of ours.
    public static let environmentKey = "LIKE_BUTTON_STORE_DIRECTORY"
    /// The `-StoreDirectory <path>` launch argument, for the application itself.
    public static let launchArgumentKey = "StoreDirectory"
    /// The application's reverse domain name, which also names its log subsystem.
    public static let reverseDomainName = "com.memorysynchub.universal-like-button"
    /// The name of a new store's folder in the home folder.
    public static let defaultDirectoryName = "Universal Like Button"

    /// The store's folder: the one given in place of the standard one, else `defaultDirectory`.
    public static func directory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = CommandLine.arguments
    ) -> URL {
        replacedDirectory(environment: environment, arguments: arguments) ?? defaultDirectory
    }

    /// The location given in place of the standard one, or nil when none is given.
    public static func replacedDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = CommandLine.arguments
    ) -> URL? {
        if let path = environment[environmentKey], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return launchArgumentDirectory(in: arguments)
    }

    /// The directory passed via `-\(launchArgumentKey) <path>` in `arguments`, or nil when absent.
    public static func launchArgumentDirectory(in arguments: [String] = CommandLine.arguments) -> URL? {
        var index = arguments.dropFirst().startIndex
        var chosen: URL?
        while index < arguments.endIndex {
            if arguments[index] == "-\(launchArgumentKey)" {
                let next = arguments.index(after: index)
                if next < arguments.endIndex, !arguments[next].isEmpty {
                    chosen = URL(fileURLWithPath: arguments[next], isDirectory: true)
                    index = arguments.index(after: next)
                    continue
                }
            }
            index = arguments.index(after: index)
        }
        return chosen
    }

    /// `Universal Like Button` in the home folder.
    public static var defaultDirectory: URL {
        URL.currentUserHomeDirectory.appending(path: defaultDirectoryName, directoryHint: .isDirectory)
    }

    /// Whether `directory` is the standard home folder store. Such a folder is made
    /// again when it is missing; a folder the person chose is not, since it may be on
    /// a disk not connected.
    public static func isStandard(_ directory: URL) -> Bool {
        comparablePath(of: directory) == comparablePath(of: defaultDirectory)
    }

    package static func createStoreDirectory(_ directory: URL) throws {
        guard isSelectableDirectory(directory.deletingLastPathComponent()), VerifiedPath.isComponent(directory.lastPathComponent)
        else { throw CocoaError(.fileWriteInvalidFileName) }
        try VerifiedPath.ensureDirectory(directory, create: true)
    }

    /// Makes the folder an export writes to, refusing one that is the store, inside it
    /// or around it, or that the person could not have chosen for a store.
    public static func prepareExportDirectory(_ url: URL, outside store: URL) throws {
        try VerifiedPath.validate(url)
        guard VerifiedPath.isComponent(url.lastPathComponent),
              isSelectableDirectory(url.deletingLastPathComponent())
        else { throw CocoaError(.fileWriteInvalidFileName) }
        let path = comparablePath(of: url)
        let root = comparablePath(of: store)
        guard path != root, !path.hasPrefix(root + "/"), !root.hasPrefix(path + "/")
        else { throw CocoaError(.fileWriteInvalidFileName) }
        try VerifiedPath.ensureDirectory(url, create: true)
        guard isSelectableDirectory(url) else { throw CocoaError(.fileWriteInvalidFileName) }
    }

    package static func isSelectableDirectory(_ directory: URL) -> Bool {
        guard (try? VerifiedPath.ensureDirectory(directory)) != nil else { return false }
        let path = comparablePath(of: directory.resolvingSymlinksInPath())
        #if (os(iOS) && !targetEnvironment(macCatalyst)) || os(tvOS) || os(visionOS) || os(watchOS)
        return permitsStorePath(path, appliesDesktopProtection: false)
        #else
        return permitsStorePath(path, appliesDesktopProtection: true)
        #endif
    }

    package static func permitsStorePath(_ path: String, appliesDesktopProtection: Bool) -> Bool {
        guard path != "/" else { return false }
        guard appliesDesktopProtection else { return true }
        let path = path.lowercased()
        let protected = ["/system", "/library", "/usr", "/bin", "/sbin", "/dev", "/applications", "/private/etc"]
        if path == "/private" || path == "/private/var" || path == "/var" { return false }
        for base in ["/private/var/", "/var/"] where path.hasPrefix(base) && !path.hasPrefix(base + "folders/") {
            return false
        }
        return !protected.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// Where the application keeps its own files, apart from its caches and every store:
    /// Application Support on macOS, `LOCALAPPDATA` on Windows, `XDG_CONFIG_HOME` elsewhere.
    public static func supportDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        #if canImport(Darwin)
        URL.applicationSupportDirectory
        #elseif os(Windows)
        if let path = environment["LOCALAPPDATA"], !path.isEmpty { return URL(fileURLWithPath: path, isDirectory: true) }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: "AppData/Local", directoryHint: .isDirectory)
        #else
        XDGDirectories.configuration(environment: environment)
        #endif
    }

    /// A folder's path in the one form two folders are compared in: standardized, with
    /// no separator at its end.
    public static func comparablePath(of directory: URL) -> String {
        var path = directory.standardizedFileURL.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
