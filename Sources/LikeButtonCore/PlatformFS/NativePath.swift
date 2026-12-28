// SPDX-License-Identifier: MIT

import Foundation

extension URL {
    static var currentUserHomeDirectory: URL {
        #if os(iOS)
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        #else
        FileManager.default.homeDirectoryForCurrentUser
        #endif
    }

    /// The path of a file as the platform's own programs write it: on Windows from its
    /// drive, with backslashes.
    package var nativePath: String {
        #if os(Windows)
        var path = withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? path(percentEncoded: false)
        path = path.replacingOccurrences(of: "/", with: "\\")
        // An address writes a drive as `/C:`; a path has no slash before it.
        if path.hasPrefix("\\"), path.dropFirst().first?.isLetter == true, path.dropFirst(2).first == ":" {
            path.removeFirst()
        }
        return path
        #else
        return path(percentEncoded: false)
        #endif
    }

    /// Resolves file-reference URLs (`file:///.file/id=…` on Darwin) to standardized file path URLs.
    var resolvedFilePathURL: URL {
        #if canImport(Darwin)
        ((self as NSURL).filePathURL ?? self).standardizedFileURL
        #else
        standardizedFileURL
        #endif
    }

    #if os(Windows)
    /// Calls `body` with the path as Windows' own calls take it: UTF-16 ending with a zero.
    package func withWindowsPath<Result>(_ body: (UnsafePointer<UInt16>) throws -> Result) rethrows -> Result {
        var path = nativePath
        while path.count > 3 && path.hasSuffix("\\") { path.removeLast() }
        return try path.withCString(encodedAs: UTF16.self, body)
    }
    #endif

    /// Reads the file's bytes, returning `nil` only when no file exists at this URL
    /// and rethrowing any other I/O or permission error.
    package func dataIfPresent() throws -> Data? {
        do {
            return try VerifiedPath.data(self, limit: 16 * 1024 * 1024)
        } catch where VerifiedPath.isMissingFileError(error) {
            return nil
        }
    }
}
