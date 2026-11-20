import Foundation

/// Chooses the most faithful capture from the representations of one dragged or copied item.
///
/// Order of preference: a file on disk, encoded image bytes, a web address, plain text.
/// A web address that accompanies a file or an image becomes the capture's source address.
public enum CaptureClassifier {
    public static let fileURLType = "public.file-url"
    public static let urlType = "public.url"
    public static let urlNameType = "public.url-name"
    public static let plainTextType = "public.utf8-plain-text"

    /// Image formats in the order they are preferred when a source offers several.
    /// TIFF is last: AppKit offers it for every image and it is the largest encoding.
    public static let preferredImageTypes = [
        "public.png", "public.jpeg", "public.heic", "com.compuserve.gif", "org.webmproject.webp",
    ]
    public static let leastPreferredImageType = "public.tiff"

    public static func capture(from representations: [Representation]) -> Capture? {
        let fileURL = url(ofType: fileURLType, in: representations).map(filePathURL)
        let webURL = url(ofType: urlType, in: representations).flatMap { $0.isFileURL ? nil : $0 }
        let title = string(ofType: urlNameType, in: representations)
        let text = string(ofType: plainTextType, in: representations)

        if let fileURL {
            return Capture(content: .file(fileURL), sourceURL: webURL, title: title)
        }
        if let image = bestImage(in: representations) {
            return Capture(
                content: .image(image.data, typeIdentifier: image.typeIdentifier),
                sourceURL: webURL,
                title: title
            )
        }
        if let webURL {
            return Capture(content: .link(webURL), title: title)
        }
        if let text {
            if let link = webAddress(text) {
                return Capture(content: .link(link))
            }
            return Capture(content: .text(text))
        }
        return nil
    }

    static func bestImage(in representations: [Representation]) -> Representation? {
        let images = representations.filter { representation in
            !representation.data.isEmpty
                && ImageFormat.isImage(typeIdentifier: representation.typeIdentifier)
        }
        func rank(_ representation: Representation) -> Int {
            if let index = preferredImageTypes.firstIndex(of: representation.typeIdentifier) {
                return index
            }
            return representation.typeIdentifier == leastPreferredImageType
                ? preferredImageTypes.count + 1
                : preferredImageTypes.count
        }
        return images.enumerated().min { left, right in
            (rank(left.element), left.offset) < (rank(right.element), right.offset)
        }?.element
    }

    /// The text as a web address, if the whole text is one `http` or `https` address.
    static func webAddress(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host() != nil
        else { return nil }
        return url
    }

    private static func string(ofType typeIdentifier: String, in representations: [Representation]) -> String? {
        guard let data = representations.first(where: { $0.typeIdentifier == typeIdentifier })?.data,
              let string = String(data: data, encoding: .utf8)
        else { return nil }
        return string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : string
    }

    private static func url(ofType typeIdentifier: String, in representations: [Representation]) -> URL? {
        guard let string = string(ofType: typeIdentifier, in: representations) else { return nil }
        return URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The address of a file as a path. Apple platforms also name a file by reference
    /// (`file:///.file/id=…`), which is resolved to its path.
    private static func filePathURL(_ url: URL) -> URL {
        #if canImport(Darwin)
        ((url as NSURL).filePathURL ?? url).standardizedFileURL
        #else
        url.standardizedFileURL
        #endif
    }
}
