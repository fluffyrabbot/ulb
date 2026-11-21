import Foundation
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// Recognises video containers from their leading bytes or file extensions.
public enum VideoFormat {
    private static let knownExtensions: Set<String> = [
        "mp4", "m4v", "mov", "webm", "mkv", "avi", "ogv",
        "mpeg", "mpg", "ts", "m2ts", "3gp", "3g2", "wmv", "flv",
    ]

    /// The filename extension of a video stream from its leading magic bytes, or `nil` if unrecognised.
    public static func filenameExtension(ofFileStartingWith start: Data) -> String? {
        let bytes = [UInt8](start)
        if bytes.count >= 12, Array(bytes[4..<8]) == Array("ftyp".utf8) {
            return Array(bytes[8..<12]) == Array("qt  ".utf8) ? "mov" : "mp4"
        }
        if bytes.count >= 4, Array(bytes[0..<4]) == [0x1A, 0x45, 0xDF, 0xA3] {
            return start.range(of: Data("matroska".utf8)) != nil ? "mkv" : "webm"
        }
        return nil
    }

    /// Whether a filename extension names a video file.
    public static func isVideo(filenameExtension rawExtension: String) -> Bool {
        let fileExtension = rawExtension.lowercased()
        guard !fileExtension.isEmpty else { return false }
        if knownExtensions.contains(fileExtension) { return true }
        #if canImport(UniformTypeIdentifiers)
        guard let type = UTType(filenameExtension: fileExtension) else { return false }
        return type.conforms(to: .movie) || type.conforms(to: .video)
        #else
        return false
        #endif
    }

    /// Whether a file name has a video extension.
    public static func isVideo(fileName: String) -> Bool {
        isVideo(filenameExtension: (fileName as NSString).pathExtension)
    }
}
