import Foundation
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// An image format, named by its uniform type identifier, with the file name extensions
/// and media types that stand for it.
///
/// The formats listed here are known on every platform, and answer the same way on
/// each. Where the system keeps its own registry of types, as Apple's do, a format
/// this list lacks is looked up there.
public struct ImageFormat: Sendable, Equatable {
    /// The uniform type identifier, for example `public.png`.
    public let typeIdentifier: String
    /// The extensions of the format's files, in lower case. A new file gets the first.
    public let filenameExtensions: [String]
    /// The media types servers and `data:` addresses give the format, in lower case.
    public let mediaTypes: [String]

    public static let known: [ImageFormat] = [
        ImageFormat(typeIdentifier: "public.png", filenameExtensions: ["png"], mediaTypes: ["image/png"]),
        ImageFormat(typeIdentifier: "public.jpeg", filenameExtensions: ["jpeg", "jpg", "jpe"], mediaTypes: ["image/jpeg"]),
        ImageFormat(typeIdentifier: "com.compuserve.gif", filenameExtensions: ["gif"], mediaTypes: ["image/gif"]),
        ImageFormat(typeIdentifier: "org.webmproject.webp", filenameExtensions: ["webp"], mediaTypes: ["image/webp"]),
        ImageFormat(typeIdentifier: "public.heic", filenameExtensions: ["heic"], mediaTypes: ["image/heic"]),
        ImageFormat(typeIdentifier: "public.heif", filenameExtensions: ["heif"], mediaTypes: ["image/heif"]),
        ImageFormat(typeIdentifier: "public.avif", filenameExtensions: ["avif"], mediaTypes: ["image/avif"]),
        ImageFormat(typeIdentifier: "public.tiff", filenameExtensions: ["tiff", "tif"], mediaTypes: ["image/tiff"]),
        ImageFormat(typeIdentifier: "com.microsoft.bmp", filenameExtensions: ["bmp"], mediaTypes: ["image/bmp"]),
        ImageFormat(typeIdentifier: "com.microsoft.ico", filenameExtensions: ["ico"], mediaTypes: ["image/vnd.microsoft.icon"]),
        ImageFormat(typeIdentifier: "public.svg-image", filenameExtensions: ["svg", "svgz"], mediaTypes: ["image/svg+xml"]),
    ]

    private static let byTypeIdentifier = Dictionary(known.map { ($0.typeIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
    private static let byFilenameExtension = Dictionary(
        known.flatMap { format in format.filenameExtensions.map { ($0, format) } }, uniquingKeysWith: { first, _ in first }
    )
    private static let byMediaType = Dictionary(
        known.flatMap { format in format.mediaTypes.map { ($0, format) } }, uniquingKeysWith: { first, _ in first }
    )

    /// Whether a uniform type identifier names an image format.
    public static func isImage(typeIdentifier: String) -> Bool {
        if byTypeIdentifier[typeIdentifier] != nil { return true }
        #if canImport(UniformTypeIdentifiers)
        return UTType(typeIdentifier)?.conforms(to: .image) ?? false
        #else
        return false
        #endif
    }

    /// Whether files with this extension, in any case, are images.
    public static func isImage(filenameExtension: String) -> Bool {
        if byFilenameExtension[filenameExtension.lowercased()] != nil { return true }
        #if canImport(UniformTypeIdentifiers)
        return UTType(filenameExtension: filenameExtension)?.conforms(to: .image) ?? false
        #else
        return false
        #endif
    }

    /// The extension a new file of this format gets, or nil for a format not known here.
    public static func filenameExtension(ofTypeIdentifier typeIdentifier: String) -> String? {
        if let format = byTypeIdentifier[typeIdentifier] { return format.filenameExtensions.first }
        #if canImport(UniformTypeIdentifiers)
        return UTType(typeIdentifier)?.preferredFilenameExtension
        #else
        return nil
        #endif
    }

    /// The uniform type identifier of the image format a media type names, in any
    /// case; nil when the media type names no image format known here.
    public static func typeIdentifier(ofMediaType mediaType: String) -> String? {
        if let format = byMediaType[mediaType.lowercased()] { return format.typeIdentifier }
        #if canImport(UniformTypeIdentifiers)
        guard let type = UTType(mimeType: mediaType), type.conforms(to: .image) else { return nil }
        return type.identifier
        #else
        return nil
        #endif
    }

    /// The uniform type identifier of the image format a file starts with the bytes
    /// of, judged from its signature alone; nil when the bytes start no format
    /// listed here. SVG has no signature and is never the answer.
    public static func typeIdentifier(ofFileStartingWith start: Data) -> String? {
        let bytes = [UInt8](start.prefix(32))
        func starts(with signature: [UInt8], at offset: Int = 0) -> Bool {
            bytes.count >= offset + signature.count && Array(bytes[offset..<(offset + signature.count)]) == signature
        }
        if starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "public.png" }
        if starts(with: [0xFF, 0xD8, 0xFF]) { return "public.jpeg" }
        if starts(with: Array("GIF87a".utf8)) || starts(with: Array("GIF89a".utf8)) { return "com.compuserve.gif" }
        if starts(with: Array("RIFF".utf8)), starts(with: Array("WEBP".utf8), at: 8) { return "org.webmproject.webp" }
        if starts(with: [0x49, 0x49, 0x2A, 0x00]) || starts(with: [0x4D, 0x4D, 0x00, 0x2A]) { return "public.tiff" }
        if starts(with: Array("BM".utf8)), bytes.count >= 14 { return "com.microsoft.bmp" }
        if starts(with: [0x00, 0x00, 0x01, 0x00]), bytes.count >= 6, bytes[4] != 0 || bytes[5] != 0 { return "com.microsoft.ico" }
        // The ISO base media formats name themselves by the brand in their first box.
        if starts(with: Array("ftyp".utf8), at: 4), bytes.count >= 12 {
            switch String(decoding: bytes[8..<12], as: UTF8.self) {
            case "avif", "avis": return "public.avif"
            case "heic", "heix", "heim", "heis", "hevc", "hevx": return "public.heic"
            case "mif1", "msf1": return "public.heif"
            default: return nil
            }
        }
        return nil
    }
}
