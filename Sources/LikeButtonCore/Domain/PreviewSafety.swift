// SPDX-License-Identifier: MIT

import Foundation

/// Security gate excluding untrusted web-archive formats from live Quick Look (`QLPreviewPanel`)
/// and OS thumbnailers (`QLThumbnailGenerator`) so saved or adopted HTML/WebArchive files cannot
/// execute active content or trigger silent external subresource loads during preview.
public enum PreviewSafety: Sendable {
    /// File extensions excluded from live system preview and thumbnail rendering.
    public static let excludedSystemPreviewExtensions: Set<String> = [
        "html",
        "htm",
        "xhtml",
        "mhtml",
        "mht",
        "webarchive",
    ]

    public static func isExcludedFromSystemPreview(filenameExtension ext: String) -> Bool {
        excludedSystemPreviewExtensions.contains(ext.lowercased())
    }

    public static func isExcludedFromSystemPreview(url: URL) -> Bool {
        isExcludedFromSystemPreview(filenameExtension: url.pathExtension)
    }

    public static func isExcludedFromSystemPreview(item: Item) -> Bool {
        switch item.payload {
        case .file(let fileName):
            isExcludedFromSystemPreview(filenameExtension: (fileName as NSString).pathExtension)
        case .image, .link, .text:
            false
        }
    }
}
