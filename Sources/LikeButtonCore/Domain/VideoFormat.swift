// SPDX-License-Identifier: MIT

import Foundation

/// Recognises video containers from their leading bytes or file extensions.
public enum VideoFormat {
    private static let knownExtensions: Set<String> = [
        "mp4", "m4v", "mov", "webm", "mkv", "avi", "ogv",
        "mpeg", "mpg", "ts", "m2ts", "3gp", "3g2", "wmv", "flv",
    ]

    private static let ftypMarker = Array("ftyp".utf8)
    private static let quickTimeBrand = Array("qt  ".utf8)
    private static let threeGPPrefix = Array("3gp".utf8)
    private static let threeG2Prefix = Array("3g2".utf8)
    private static let videoMajorBrands: Set<[UInt8]> = Set([
        "isom", "iso2", "iso3", "iso4", "iso5", "iso6",
        "mp41", "mp42", "avc1", "M4V ", "M4VH", "M4VP",
        "mp71", "f4v ", "mmp4", "MSNV", "NDAS", "NDSC",
        "NDSH", "NDSM", "NDSP", "NDSS", "NDXC", "NDXH",
        "NDXM", "NDXP", "NDXS", "dash",
    ].map { Array($0.utf8) })

    /// The filename extension of a video stream from its leading magic bytes, or `nil` if unrecognised.
    public static func filenameExtension(ofFileStartingWith start: Data) -> String? {
        let head = start.prefix(64)
        let bytes = [UInt8](head)
        if bytes.count >= 12, Array(bytes[4..<8]) == ftypMarker {
            let brand = Array(bytes[8..<12])
            if brand == quickTimeBrand { return "mov" }
            if videoMajorBrands.contains(brand) || brand.starts(with: threeGPPrefix) || brand.starts(with: threeG2Prefix) {
                return "mp4"
            }
            return nil
        }
        if bytes.count >= 4, Array(bytes[0..<4]) == [0x1A, 0x45, 0xDF, 0xA3] {
            return head.range(of: Data("matroska".utf8)) != nil ? "mkv" : "webm"
        }
        return nil
    }

    /// Whether a filename extension names a video file.
    public static func isVideo(filenameExtension rawExtension: String) -> Bool {
        let fileExtension = rawExtension.lowercased()
        guard !fileExtension.isEmpty else { return false }
        if knownExtensions.contains(fileExtension) { return true }
        return PlatformTypes.isVideo(filenameExtension: fileExtension)
    }

    /// Whether a file name has a video extension.
    public static func isVideo(fileName: String) -> Bool {
        isVideo(filenameExtension: (fileName as NSString).pathExtension)
    }
}
