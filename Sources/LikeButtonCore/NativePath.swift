import Foundation

extension URL {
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

    #if os(Windows)
    /// Calls `body` with the path as Windows' own calls take it: UTF-16 ending with a zero.
    package func withWindowsPath<Result>(_ body: (UnsafePointer<UInt16>) throws -> Result) rethrows -> Result {
        try nativePath.withCString(encodedAs: UTF16.self, body)
    }
    #endif
}
