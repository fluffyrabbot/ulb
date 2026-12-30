// SPDX-License-Identifier: MIT

import Foundation

/// Errors thrown when sanitizing an explicit bounded HTML capture.
public enum InertWebArchiveError: Error, Equatable, Sendable, LocalizedError {
    case emptyInput
    case exceedsSizeLimit(actualBytes: Int, maximumBytes: Int)

    public var errorDescription: String? {
        switch self {
        case .emptyInput:
            "No HTML content was provided to save."
        case .exceedsSizeLimit(let actual, let maximum):
            "HTML capture (\(actual) bytes) exceeds the bounded capture limit of \(maximum) bytes."
        }
    }
}

/// Result of offline, script-stripping extraction from an `.html`, `.htm`, `.xhtml`, `.mhtml`,
/// or `.webarchive` file without ever invoking WebKit, Quick Look, or network requests.
public struct InertWebExtraction: Codable, Sendable, Equatable {
    public let title: String?
    public let plainText: String
    public let sourceURL: URL?
    /// Count of blocked or omitted active/external resources (scripts, iframes, embeds,
    /// external images/stylesheets/media tags, and WebArchive subresources).
    public let omittedResourceCount: Int
    /// Whether the extracted text was capped at `InertWebArchiveExtractor.maximumExtractedTextChars`.
    public let wasTruncated: Bool

    public init(
        title: String?,
        plainText: String,
        sourceURL: URL?,
        omittedResourceCount: Int,
        wasTruncated: Bool
    ) {
        self.title = title
        self.plainText = plainText
        self.sourceURL = sourceURL
        self.omittedResourceCount = omittedResourceCount
        self.wasTruncated = wasTruncated
    }

    /// Combined searchable text (title + plain text), or `nil` when empty.
    public var searchableText: String? {
        let parts = [title, plainText]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: "\n")
    }
}

/// Inert HTML output produced by `InertWebArchiveExtractor.sanitizeBoundedHTML`.
public struct BoundedHTMLSnapshot: Sendable, Equatable {
    public let sanitizedHTML: Data
    public let extracted: InertWebExtraction
    public let omittedResourceCount: Int

    public init(sanitizedHTML: Data, extracted: InertWebExtraction, omittedResourceCount: Int) {
        self.sanitizedHTML = sanitizedHTML
        self.extracted = extracted
        self.omittedResourceCount = omittedResourceCount
    }
}

/// Bounded, offline, zero-WebKit text extractor and inert HTML sanitizer shared by
/// offline History/CLI search, Inspector previews, and explicit bounded `.html` captures.
///
/// Guarantees:
/// - Refuses symlinks and cloud-evicted (`SF_DATALESS` / `FILE_ATTRIBUTE_OFFLINE`) files.
/// - Linear-time single-pass HTML scanning (no backtracking regexes on untrusted web input).
/// - Parses Safari `.webarchive` files strictly via `PropertyListSerialization` (zero WebKit).
/// - Strips scripts, iframes, embeds, event handlers, and `javascript:`/`vbscript:` URIs.
public enum InertWebArchiveExtractor: Sendable {
    /// Maximum file size read during offline search/preview extraction (8 MiB).
    public static let maximumInputBytes = 8 * 1024 * 1024
    /// Maximum extracted plain-text characters retained per document (64 KiB).
    public static let maximumExtractedTextChars = 64 * 1024
    /// Maximum HTML payload accepted for explicit bounded capture (16 MiB — safely under
    /// `NativeMessageFraming`'s 64 MiB incoming native-messaging limit).
    public static let maximumBoundedCaptureBytes = 16 * 1024 * 1024

    private static let inertCharsetMetaTag = #"<meta charset="utf-8">"#

    private static let inertCSPMetaTag =
        #"<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline';">"#

    private static let rawTextContainerTags: Set<String> = [
        "script", "style", "title", "textarea", "iframe", "noscript", "xmp", "noembed", "noframes",
    ]

    private static let droppedContainerTags: Set<String> = [
        "script", "style", "noscript", "template", "svg", "iframe", "object", "math", "xmp", "noembed", "noframes",
    ]

    private static let sanitizeDroppedContainerTags: Set<String> = [
        "script", "iframe", "object", "noscript", "xmp", "noembed", "noframes",
    ]

    private static let droppedVoidTags: Set<String> = [
        "embed",
    ]

    private static let countedActiveTags: Set<String> = [
        "script", "iframe", "object", "embed",
    ]

    private static let externalResourceTags: Set<String> = [
        "img", "link", "video", "audio", "source", "track",
    ]

    private static let blockBreakTags: Set<String> = [
        "p", "div", "br", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6",
        "article", "section", "header", "footer", "blockquote", "pre", "hr",
        "td", "th", "dt", "dd", "figcaption", "main", "aside", "nav",
    ]

    /// Extracts inert title, plain text, source URL, and omitted-resource count from a local
    /// `.html`, `.htm`, `.xhtml`, `.mhtml`, `.mht`, or `.webarchive` file without faulting
    /// cloud-evicted files or following symlinks.
    public static func extract(
        from fileURL: URL,
        isFileDataless: (URL) -> Bool = FileAvailability.isDataless
    ) -> InertWebExtraction? {
        guard PreviewSafety.isExcludedFromSystemPreview(url: fileURL) else { return nil }
        guard !isFileDataless(fileURL) else { return nil }
        guard let data = try? VerifiedPath.localData(fileURL, limit: maximumInputBytes),
              !data.isEmpty
        else { return nil }

        switch fileURL.pathExtension.lowercased() {
        case "webarchive":
            return extractWebArchive(data: data)
        case "mhtml", "mht":
            return extractMHTML(data: data)
        default:
            return extractHTML(data: data, sourceURL: nil, baseOmittedResourceCount: 0)
        }
    }

    private static let applePlistDeclaration = #"<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">"#

    /// Parses a Safari `.webarchive` binary/XML property list strictly via `PropertyListSerialization`,
    /// rejecting XML DTD/entity declarations (`<!DOCTYPE` / `<!ENTITY`) to match `LinkFile`.
    public static func extractWebArchive(data: Data) -> InertWebExtraction? {
        guard !data.isEmpty, data.count <= maximumInputBytes else { return nil }
        var plistData = data
        if !data.starts(with: Data("bplist00".utf8)) {
            guard var xml = String(data: data, encoding: .utf8), !xml.contains("\0"),
                  xml.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<")
            else { return nil }
            xml = xml.replacingOccurrences(of: applePlistDeclaration, with: "")
            guard !xml.localizedCaseInsensitiveContains("<!DOCTYPE"),
                  !xml.localizedCaseInsensitiveContains("<!ENTITY")
            else { return nil }
            plistData = Data(xml.utf8)
        }
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
              let mainResource = plist["WebMainResource"] as? [String: Any],
              let mainData = mainResource["WebResourceData"] as? Data
        else { return nil }

        let sourceURL = (mainResource["WebResourceURL"] as? String).flatMap { WebURL(string: $0)?.url }
        let encodingName = mainResource["WebResourceTextEncodingName"] as? String
        let subresourceCount = (plist["WebSubresources"] as? [Any])?.count ?? 0
        let subframeCount = (plist["WebSubframeArchives"] as? [Any])?.count ?? 0
        let baseOmitted = subresourceCount + subframeCount

        let mimeType = (mainResource["WebResourceMIMEType"] as? String)?.lowercased() ?? "text/html"
        if mimeType.hasPrefix("text/plain") {
            let decoded = decodeString(mainData, encodingName: encodingName) ?? ""
            let (capped, truncated) = capText(normalizeWhitespace(decoded))
            return InertWebExtraction(
                title: nil,
                plainText: capped,
                sourceURL: sourceURL,
                omittedResourceCount: baseOmitted,
                wasTruncated: truncated
            )
        }

        let htmlString = decodeString(mainData, encodingName: encodingName) ?? ""
        return extractHTMLString(htmlString, sourceURL: sourceURL, baseOmittedResourceCount: baseOmitted)
    }

    /// Extracts the primary HTML text from an MHTML archive, counting secondary parts as omitted.
    public static func extractMHTML(data: Data) -> InertWebExtraction? {
        guard !data.isEmpty, data.count <= maximumInputBytes else { return nil }
        guard let raw = decodeString(data, encodingName: nil) else { return nil }

        // Locate MIME boundary if present; otherwise fall back to scanning HTML directly.
        if let boundary = extractMIMEBoundary(from: raw) {
            let parts = raw.components(separatedBy: "--\(boundary)")
            var htmlBody: String?
            var sourceURL: URL?
            var omittedParts = 0

            for part in parts.dropFirst() {
                if part.hasPrefix("--") { break }
                guard let splitRange = part.range(of: "\r\n\r\n") ?? part.range(of: "\n\n") else { continue }
                let headerBlock = String(part[..<splitRange.lowerBound])
                let bodyBlock = String(part[splitRange.upperBound...])
                let lowerHeaders = headerBlock.lowercased()
                if htmlBody == nil, lowerHeaders.contains("content-type:") && lowerHeaders.contains("text/html") {
                    sourceURL = extractHeaderURL(named: "content-location:", from: headerBlock)
                    if lowerHeaders.contains("content-transfer-encoding: quoted-printable") {
                        htmlBody = decodeQuotedPrintable(bodyBlock)
                    } else if lowerHeaders.contains("content-transfer-encoding: base64") {
                        let cleaned = bodyBlock.filter { !$0.isWhitespace }
                        if let decoded = Data(base64Encoded: cleaned), let text = decodeString(decoded, encodingName: nil) {
                            htmlBody = text
                        } else {
                            htmlBody = bodyBlock
                        }
                    } else {
                        htmlBody = bodyBlock
                    }
                } else {
                    omittedParts += 1
                }
            }
            if let htmlBody {
                return extractHTMLString(htmlBody, sourceURL: sourceURL, baseOmittedResourceCount: omittedParts)
            }
        }
        return extractHTMLString(raw, sourceURL: nil, baseOmittedResourceCount: 0)
    }

    /// Extracts inert title, plain text, and omitted-resource count from raw HTML bytes.
    public static func extractHTML(
        data: Data,
        sourceURL: URL? = nil,
        baseOmittedResourceCount: Int = 0
    ) -> InertWebExtraction? {
        guard !data.isEmpty, data.count <= maximumInputBytes else { return nil }
        guard let html = decodeString(data, encodingName: nil) else { return nil }
        return extractHTMLString(html, sourceURL: sourceURL, baseOmittedResourceCount: baseOmittedResourceCount)
    }

    /// Sanitizes an explicit bounded HTML capture by enforcing `maximumBoundedCaptureBytes`,
    /// stripping active/executable elements, inline event handlers, and `javascript:`/`vbscript:`
    /// URLs, injecting a strict inert Content-Security-Policy header, and returning both the
    /// sanitized HTML and its inert text preview with omitted-resource accounting.
    public static func sanitizeBoundedHTML(
        _ data: Data,
        sourceURL: URL? = nil,
        title: String? = nil
    ) throws -> BoundedHTMLSnapshot {
        guard !data.isEmpty else { throw InertWebArchiveError.emptyInput }
        guard data.count <= maximumBoundedCaptureBytes else {
            throw InertWebArchiveError.exceedsSizeLimit(
                actualBytes: data.count,
                maximumBytes: maximumBoundedCaptureBytes
            )
        }
        let rawHTML = decodeString(data, encodingName: nil) ?? ""
        let trimmed = rawHTML.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw InertWebArchiveError.emptyInput }

        let (sanitized, strippedActiveCount) = stripActiveHTML(rawHTML)
        let extracted = extractHTMLString(rawHTML, sourceURL: sourceURL, baseOmittedResourceCount: 0)
        let effectiveTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? extracted.title
        let totalOmitted = max(strippedActiveCount, extracted.omittedResourceCount)
        let finalExtraction = InertWebExtraction(
            title: effectiveTitle,
            plainText: extracted.plainText,
            sourceURL: sourceURL ?? extracted.sourceURL,
            omittedResourceCount: totalOmitted,
            wasTruncated: extracted.wasTruncated
        )
        return BoundedHTMLSnapshot(
            sanitizedHTML: Data(sanitized.utf8),
            extracted: finalExtraction,
            omittedResourceCount: totalOmitted
        )
    }

    // MARK: - Shared Index-Based HTML Tokenizer (Zero Array Copy)

    private enum HTMLToken {
        case tag(Substring)
        case rawText(tagName: String, content: Substring)
        case text(Substring)
    }

    private enum OpenTagScanState {
        case tagName
        case beforeAttrName
        case attrName
        case afterAttrName
        case beforeAttrValue
        case quotedAttrValue(UnicodeScalar)
        case unquotedAttrValue
    }

    private static func isASCIILetter(_ scalar: UnicodeScalar) -> Bool {
        (scalar.value >= 0x41 && scalar.value <= 0x5A) || (scalar.value >= 0x61 && scalar.value <= 0x7A)
    }

    private static func isASCIIWhitespace(_ scalar: UnicodeScalar) -> Bool {
        scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" || scalar == "\u{0C}"
    }

    private static func asciiLowercased(_ scalar: UnicodeScalar) -> UInt32 {
        (scalar.value >= 0x41 && scalar.value <= 0x5A) ? (scalar.value + 0x20) : scalar.value
    }

    private static func forEachHTMLToken(
        in html: String,
        _ body: (HTMLToken) -> Void
    ) {
        let scalars = html.unicodeScalars
        let end = scalars.endIndex
        var i = scalars.startIndex

        while i < end {
            if scalars[i] == "<" {
                let n1 = scalars.index(after: i)
                guard n1 < end else {
                    body(.text(html[i..<end]))
                    i = end
                    continue
                }

                let c1 = scalars[n1]

                // HTML comment <!-- ... -->
                if c1 == "!" {
                    let n2 = scalars.index(after: n1)
                    if n2 < end, scalars[n2] == "-" {
                        let n3 = scalars.index(after: n2)
                        if n3 < end, scalars[n3] == "-" {
                            var c = scalars.index(after: n3)
                            var closed = false
                            while c < end {
                                if scalars[c] == "-" {
                                    let c1 = scalars.index(after: c)
                                    if c1 < end, scalars[c1] == "-" {
                                        let c2 = scalars.index(after: c1)
                                        if c2 < end, scalars[c2] == ">" {
                                            i = scalars.index(after: c2)
                                            closed = true
                                            break
                                        }
                                    }
                                }
                                c = scalars.index(after: c)
                            }
                            if !closed { i = end }
                            continue
                        }
                    }
                }

                // Declarations (<!...) and processing instructions (<?...) always end at the first '>'.
                if c1 == "!" || c1 == "?" {
                    var j = n1
                    while j < end, scalars[j] != ">" {
                        j = scalars.index(after: j)
                    }
                    if j < end {
                        body(.tag(html[n1..<j]))
                        i = scalars.index(after: j)
                    } else {
                        i = end
                    }
                    continue
                }

                // Closing tags (</letter...) and malformed closing bogus comments (</...) end at the first '>'.
                if c1 == "/" {
                    let n2 = scalars.index(after: n1)
                    var j = n1
                    while j < end, scalars[j] != ">" {
                        j = scalars.index(after: j)
                    }
                    if n2 < end, isASCIILetter(scalars[n2]), j < end {
                        body(.tag(html[n1..<j]))
                    }
                    i = j < end ? scalars.index(after: j) : end
                    continue
                }

                // Opening tag: must begin with an ASCII letter; quotes open only at the start of an attribute value.
                if isASCIILetter(c1) {
                    let tagStart = n1
                    var j = tagStart
                    var state: OpenTagScanState = .tagName
                    while j < end {
                        let c = scalars[j]
                        switch state {
                        case .tagName:
                            if c == ">" {
                                break
                            } else if c == "/" || isASCIIWhitespace(c) || c.properties.isWhitespace {
                                state = .beforeAttrName
                            }
                            j = scalars.index(after: j)
                        case .beforeAttrName:
                            if c == ">" {
                                break
                            } else if c == "/" || isASCIIWhitespace(c) || c.properties.isWhitespace {
                                j = scalars.index(after: j)
                            } else {
                                state = .attrName
                                j = scalars.index(after: j)
                            }
                        case .attrName:
                            if c == ">" {
                                break
                            } else if c == "=" {
                                state = .beforeAttrValue
                                j = scalars.index(after: j)
                            } else if c == "/" {
                                state = .beforeAttrName
                                j = scalars.index(after: j)
                            } else if isASCIIWhitespace(c) || c.properties.isWhitespace {
                                state = .afterAttrName
                                j = scalars.index(after: j)
                            } else {
                                j = scalars.index(after: j)
                            }
                        case .afterAttrName:
                            if c == ">" {
                                break
                            } else if c == "=" {
                                state = .beforeAttrValue
                                j = scalars.index(after: j)
                            } else if c == "/" {
                                state = .beforeAttrName
                                j = scalars.index(after: j)
                            } else if isASCIIWhitespace(c) || c.properties.isWhitespace {
                                j = scalars.index(after: j)
                            } else {
                                state = .attrName
                                j = scalars.index(after: j)
                            }
                        case .beforeAttrValue:
                            if c == ">" {
                                break
                            } else if isASCIIWhitespace(c) || c.properties.isWhitespace {
                                j = scalars.index(after: j)
                            } else if c == "\"" || c == "'" {
                                state = .quotedAttrValue(c)
                                j = scalars.index(after: j)
                            } else {
                                state = .unquotedAttrValue
                                j = scalars.index(after: j)
                            }
                        case .quotedAttrValue(let q):
                            if c == q {
                                state = .beforeAttrName
                            }
                            j = scalars.index(after: j)
                        case .unquotedAttrValue:
                            if c == ">" {
                                break
                            } else if isASCIIWhitespace(c) || c.properties.isWhitespace {
                                state = .beforeAttrName
                            }
                            j = scalars.index(after: j)
                        }
                        if case .quotedAttrValue = state {
                            continue
                        }
                        if j < end, scalars[j] == ">" {
                            break
                        }
                    }

                    guard j < end else {
                        i = end
                        break
                    }

                    let tagSlice = html[tagStart..<j]
                    body(.tag(tagSlice))
                    i = scalars.index(after: j)

                    let parsed = parseTagHeader(String(tagSlice))
                    if !parsed.isClosing, !parsed.isSelfClosing, rawTextContainerTags.contains(parsed.name) {
                        let expectedName = Array(parsed.name.unicodeScalars.map(\.value))
                        let rawStart = i
                        var p = rawStart
                        var foundClose = false
                        while p < end {
                            if scalars[p] == "<" {
                                let slashIdx = scalars.index(after: p)
                                if slashIdx < end, scalars[slashIdx] == "/" {
                                    var k = scalars.index(after: slashIdx)
                                    var matched = true
                                    for expectedScalar in expectedName {
                                        if k >= end || asciiLowercased(scalars[k]) != expectedScalar {
                                            matched = false
                                            break
                                        }
                                        k = scalars.index(after: k)
                                    }
                                    if matched,
                                       k == end || scalars[k] == ">" || scalars[k] == "/" || isASCIIWhitespace(scalars[k])
                                    {
                                        if rawStart < p {
                                            body(.rawText(tagName: parsed.name, content: html[rawStart..<p]))
                                        }
                                        var closeEnd = k
                                        while closeEnd < end, scalars[closeEnd] != ">" {
                                            closeEnd = scalars.index(after: closeEnd)
                                        }
                                        if closeEnd < end {
                                            body(.tag(html[slashIdx..<closeEnd]))
                                            i = scalars.index(after: closeEnd)
                                        } else {
                                            body(.tag(html[slashIdx..<end]))
                                            i = end
                                        }
                                        foundClose = true
                                        break
                                    }
                                }
                            }
                            p = scalars.index(after: p)
                        }
                        if !foundClose {
                            if rawStart < end {
                                body(.rawText(tagName: parsed.name, content: html[rawStart..<end]))
                            }
                            i = end
                        }
                    }
                    continue
                }

                // Any other '<' (e.g. "1 < 2") is literal text.
                let textStart = i
                i = n1
                while i < end, scalars[i] != "<" {
                    i = scalars.index(after: i)
                }
                body(.text(html[textStart..<i]))
            } else {
                let textStart = i
                while i < end, scalars[i] != "<" {
                    i = scalars.index(after: i)
                }
                body(.text(html[textStart..<i]))
            }
        }
    }

    // MARK: - Linear HTML Text Extractor

    static func extractHTMLString(
        _ html: String,
        sourceURL: URL?,
        baseOmittedResourceCount: Int
    ) -> InertWebExtraction {
        var output = ""
        output.reserveCapacity(min(html.utf8.count, maximumExtractedTextChars + 256))
        var titleBuffer = ""
        var capturedTitle: String?
        var inTitle = false
        var skippedTag: String?
        var omittedResources = baseOmittedResourceCount
        var truncated = false

        func appendText(_ chunk: String) {
            if inTitle {
                if titleBuffer.count < 512 {
                    titleBuffer.append(chunk)
                }
                return
            }
            guard !truncated else { return }
            let remaining = (maximumExtractedTextChars + 1024) - output.count
            if remaining <= 0 {
                truncated = true
                return
            }
            if chunk.count > remaining {
                output.append(contentsOf: chunk.prefix(remaining))
                truncated = true
            } else {
                output.append(chunk)
            }
        }

        forEachHTMLToken(in: html) { token in
            switch token {
            case .tag(let rawTagSlice):
                let parsed = parseTagHeader(String(rawTagSlice))
                guard !parsed.name.isEmpty else { return }

                if let activeSkip = skippedTag {
                    if parsed.isClosing, parsed.name == activeSkip {
                        skippedTag = nil
                    }
                    return
                }

                if parsed.isClosing {
                    if parsed.name == "title", inTitle {
                        inTitle = false
                        let decoded = normalizeInlineWhitespace(decodeEntities(titleBuffer))
                        if !decoded.isEmpty, capturedTitle == nil {
                            capturedTitle = decoded
                        }
                        titleBuffer = ""
                    } else if blockBreakTags.contains(parsed.name) {
                        appendText("\n")
                    }
                    return
                }

                if countedActiveTags.contains(parsed.name) {
                    omittedResources += 1
                } else if externalResourceTags.contains(parsed.name),
                          hasExternalResourceReference(in: parsed.attributesRaw)
                {
                    omittedResources += 1
                }

                if droppedVoidTags.contains(parsed.name) {
                    return
                }

                if droppedContainerTags.contains(parsed.name) {
                    if !parsed.isSelfClosing {
                        skippedTag = parsed.name
                    }
                    return
                }

                if parsed.name == "title", !parsed.isSelfClosing {
                    inTitle = true
                    titleBuffer = ""
                } else if blockBreakTags.contains(parsed.name) {
                    appendText("\n")
                }
            case .rawText(_, let rawSlice), .text(let rawSlice):
                if skippedTag == nil {
                    let decoded = decodeEntities(String(rawSlice))
                    appendText(decoded)
                }
            }
        }

        let normalized = normalizeWhitespace(output)
        let (finalText, capped) = capText(normalized)
        return InertWebExtraction(
            title: capturedTitle,
            plainText: finalText,
            sourceURL: sourceURL,
            omittedResourceCount: omittedResources,
            wasTruncated: truncated || capped
        )
    }

    // MARK: - Linear HTML Sanitizer

    private static func isDoctypeDeclaration(_ rawTag: String) -> Bool {
        let trimmed = rawTag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.hasPrefix("!doctype") else { return false }
        let rest = trimmed.dropFirst("!doctype".count)
        return rest.isEmpty || rest.first?.isWhitespace == true
    }

    private static func isDroppedMetaTag(_ attributesRaw: String) -> Bool {
        for (name, value) in parseAttributes(attributesRaw) {
            let lowerName = name.lowercased()
            if lowerName == "charset" {
                return true
            }
            if lowerName == "http-equiv" {
                let decoded = decodeAttributeEntitiesForSecurityCheck(value)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                if decoded == "refresh"
                    || decoded == "content-security-policy"
                    || decoded == "content-type"
                {
                    return true
                }
            }
        }
        return false
    }

    private static func stripActiveHTML(_ html: String) -> (html: String, strippedCount: Int) {
        var result = ""
        result.reserveCapacity(html.utf8.count + inertCharsetMetaTag.utf8.count + inertCSPMetaTag.utf8.count + 48)
        var strippedCount = 0
        var injectedHeaderMeta = false
        var seenNonWhitespace = false
        var skippedTag: String?

        func ensureHeaderMetaInjected() {
            guard !injectedHeaderMeta else { return }
            result.append(inertCharsetMetaTag)
            result.append("\n")
            result.append(inertCSPMetaTag)
            result.append("\n")
            injectedHeaderMeta = true
        }

        forEachHTMLToken(in: html) { token in
            switch token {
            case .tag(let rawTagSlice):
                let rawTag = String(rawTagSlice)
                let parsed = parseTagHeader(rawTag)

                if parsed.rawPrefixIsDeclaration {
                    if !seenNonWhitespace, !injectedHeaderMeta, isDoctypeDeclaration(rawTag) {
                        result.append("<!DOCTYPE html>\n")
                        ensureHeaderMetaInjected()
                        seenNonWhitespace = true
                    } else {
                        strippedCount += 1
                    }
                    return
                }

                seenNonWhitespace = true
                ensureHeaderMetaInjected()

                if let activeSkip = skippedTag {
                    if parsed.isClosing, parsed.name == activeSkip {
                        skippedTag = nil
                    }
                    return
                }

                guard !parsed.name.isEmpty else { return }

                if !parsed.isClosing, droppedVoidTags.contains(parsed.name) {
                    strippedCount += 1
                    return
                }

                if !parsed.isClosing, sanitizeDroppedContainerTags.contains(parsed.name) {
                    strippedCount += 1
                    if !parsed.isSelfClosing {
                        skippedTag = parsed.name
                    }
                    return
                }

                if parsed.name == "base" || parsed.name == "animate" || parsed.name == "set" {
                    strippedCount += 1
                    return
                }

                if parsed.name == "meta", !parsed.isClosing, isDroppedMetaTag(parsed.attributesRaw) {
                    strippedCount += 1
                    return
                }

                if parsed.isClosing {
                    if sanitizeDroppedContainerTags.contains(parsed.name) || droppedVoidTags.contains(parsed.name) {
                        return
                    }
                    result.append("</\(parsed.name)>")
                    return
                }

                let (cleanAttrs, attrStripped) = sanitizeAttributes(parsed.attributesRaw)
                strippedCount += attrStripped
                result.append("<\(parsed.name)")
                if !cleanAttrs.isEmpty {
                    result.append(" ")
                    result.append(cleanAttrs)
                }
                result.append(parsed.isSelfClosing ? "/>" : ">")
            case .rawText(let tagName, let rawSlice):
                if skippedTag == nil {
                    seenNonWhitespace = true
                    ensureHeaderMetaInjected()
                    let text = String(rawSlice)
                    if tagName == "style" {
                        result.append(text.replacingOccurrences(of: "<", with: "\\3c "))
                    } else {
                        result.append(text.replacingOccurrences(of: "<", with: "&lt;"))
                    }
                }
            case .text(let rawSlice):
                if skippedTag == nil {
                    if !seenNonWhitespace, rawSlice.unicodeScalars.allSatisfy(\.properties.isWhitespace) {
                        result.append(contentsOf: rawSlice)
                    } else {
                        seenNonWhitespace = true
                        ensureHeaderMetaInjected()
                        result.append(String(rawSlice).replacingOccurrences(of: "<", with: "&lt;"))
                    }
                }
            }
        }

        ensureHeaderMetaInjected()
        return (result, strippedCount)
    }

    private struct ParsedTag {
        let name: String
        let isClosing: Bool
        let isSelfClosing: Bool
        let rawPrefixIsDeclaration: Bool
        let attributesRaw: String
    }

    private static func parseTagHeader(_ rawTag: String) -> ParsedTag {
        let trimmed = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else {
            return ParsedTag(name: "", isClosing: false, isSelfClosing: false, rawPrefixIsDeclaration: false, attributesRaw: "")
        }
        if first == "!" || first == "?" {
            return ParsedTag(name: "", isClosing: false, isSelfClosing: false, rawPrefixIsDeclaration: true, attributesRaw: "")
        }
        let isClosing = first == "/"
        var body = isClosing ? trimmed.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
        let isSelfClosing = !isClosing && body.hasSuffix("/")
        if isSelfClosing {
            body = String(body.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var nameEnd = body.startIndex
        while nameEnd < body.endIndex {
            let ch = body[nameEnd]
            if ch.isWhitespace || ch == "/" { break }
            nameEnd = body.index(after: nameEnd)
        }
        let name = String(body[..<nameEnd]).lowercased()
        let attrs = String(body[nameEnd...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return ParsedTag(
            name: name,
            isClosing: isClosing,
            isSelfClosing: isSelfClosing,
            rawPrefixIsDeclaration: false,
            attributesRaw: attrs
        )
    }

    private static func hasExternalResourceReference(in attributesRaw: String) -> Bool {
        let lower = attributesRaw.lowercased()
        guard lower.contains("src") || lower.contains("href") || lower.contains("srcset") || lower.contains("poster") else { return false }
        for (attrName, attrValue) in parseAttributes(attributesRaw) {
            let key = attrName.lowercased()
            guard key == "src" || key == "href" || key == "srcset" || key == "poster" else { continue }
            let val = attrValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !val.isEmpty, !val.hasPrefix("#"), !val.hasPrefix("data:") {
                return true
            }
        }
        return false
    }

    private static func isSafeAttributeName(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            !scalar.properties.isWhitespace
                && scalar.properties.generalCategory != .control
                && scalar != "\""
                && scalar != "'"
                && scalar != "<"
                && scalar != ">"
                && scalar != "/"
                && scalar != "="
                && scalar != "`"
        }
    }

    private static func sanitizeAttributes(_ attributesRaw: String) -> (String, Int) {
        guard !attributesRaw.isEmpty else { return ("", 0) }
        var kept: [String] = []
        var stripped = 0
        for (name, value) in parseAttributes(attributesRaw) {
            guard isSafeAttributeName(name) else {
                stripped += 1
                continue
            }
            let lowerName = name.lowercased()
            // Drop all inline event handlers (onclick, onerror, onload, etc.)
            if lowerName.hasPrefix("on") {
                stripped += 1
                continue
            }
            // Drop dangerous URI schemes in URL-bearing attributes (including entity-obfuscated forms).
            if ["href", "src", "xlink:href", "action", "formaction", "poster", "srcdoc", "data"].contains(lowerName) {
                if lowerName == "srcdoc" {
                    stripped += 1
                    continue
                }
                let decodedValue = decodeAttributeEntitiesForSecurityCheck(value)
                let collapsed = decodedValue.unicodeScalars
                    .filter { !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0) }
                    .map(String.init)
                    .joined()
                    .lowercased()
                if collapsed.hasPrefix("javascript:") || collapsed.hasPrefix("vbscript:") || collapsed.hasPrefix("data:text/html") {
                    stripped += 1
                    continue
                }
            }
            var escaped = ""
            escaped.reserveCapacity(value.count)
            for scalar in value.unicodeScalars {
                if scalar == "\"" {
                    escaped.append("&quot;")
                } else {
                    escaped.unicodeScalars.append(scalar)
                }
            }
            kept.append("\(name)=\"\(escaped)\"")
        }
        return (kept.joined(separator: " "), stripped)
    }

    private static func parseAttributes(_ raw: String) -> [(name: String, value: String)] {
        var result: [(String, String)] = []
        let scalars = Array(raw.unicodeScalars)
        let count = scalars.count
        var i = 0
        while i < count {
            while i < count, scalars[i].properties.isWhitespace || scalars[i] == "/" { i += 1 }
            guard i < count else { break }
            let nameStart = i
            while i < count, !scalars[i].properties.isWhitespace, scalars[i] != "/", scalars[i] != "=" { i += 1 }
            let name = String(String.UnicodeScalarView(scalars[nameStart..<i]))
            if name.isEmpty {
                i += 1
                continue
            }
            while i < count, scalars[i].properties.isWhitespace { i += 1 }
            if i < count, scalars[i] == "=" {
                i += 1
                while i < count, scalars[i].properties.isWhitespace { i += 1 }
                guard i < count else {
                    result.append((name, ""))
                    break
                }
                let value: String
                if scalars[i] == "\"" || scalars[i] == "'" {
                    let q = scalars[i]
                    i += 1
                    let valStart = i
                    while i < count, scalars[i] != q { i += 1 }
                    value = String(String.UnicodeScalarView(scalars[valStart..<i]))
                    if i < count { i += 1 }
                } else {
                    let valStart = i
                    while i < count, !scalars[i].properties.isWhitespace { i += 1 }
                    value = String(String.UnicodeScalarView(scalars[valStart..<i]))
                }
                result.append((name, value))
            } else {
                result.append((name, ""))
            }
        }
        return result
    }

    /// Single-pass HTML5-faithful entity decoder for security checks on attribute values:
    /// decodes arbitrary-length numeric references (decimal/hex, optional semicolon, arbitrary zero-padding)
    /// and key named references (`&colon;`, `&Tab;`, `&NewLine;`, `&amp;`, `&lt;`, `&gt;`, `&quot;`, `&apos;`).
    private static func decodeAttributeEntitiesForSecurityCheck(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        out.reserveCapacity(text.count)
        let scalars = Array(text.unicodeScalars)
        let count = scalars.count
        var i = 0
        while i < count {
            if scalars[i] == "&", i + 1 < count {
                if scalars[i + 1] == "#" {
                    var j = i + 2
                    let isHex = j < count && (scalars[j] == "x" || scalars[j] == "X")
                    if isHex { j += 1 }
                    let digitsStart = j
                    var codePoint: UInt32 = 0
                    var overflow = false
                    while j < count {
                        let v = scalars[j].value
                        let digit: UInt32?
                        if v >= 0x30 && v <= 0x39 {
                            digit = v - 0x30
                        } else if isHex && v >= 0x41 && v <= 0x46 {
                            digit = v - 0x41 + 10
                        } else if isHex && v >= 0x61 && v <= 0x66 {
                            digit = v - 0x61 + 10
                        } else {
                            digit = nil
                        }
                        guard let d = digit else { break }
                        if !overflow {
                            let base: UInt32 = isHex ? 16 : 10
                            if codePoint > (0x10FFFF - d) / base {
                                overflow = true
                            } else {
                                codePoint = codePoint * base + d
                            }
                        }
                        j += 1
                    }
                    if j > digitsStart {
                        if j < count, scalars[j] == ";" { j += 1 }
                        if !overflow, let scalar = UnicodeScalar(codePoint) {
                            out.unicodeScalars.append(scalar)
                        } else {
                            out.unicodeScalars.append("\u{FFFD}")
                        }
                        i = j
                        continue
                    }
                } else if isASCIILetter(scalars[i + 1]) {
                    var j = i + 1
                    let limit = min(count, i + 16)
                    while j < limit, isASCIILetter(scalars[j]) { j += 1 }
                    if j < count, scalars[j] == ";" {
                        let named = String(String.UnicodeScalarView(scalars[(i + 1)..<j])).lowercased()
                        let replacement: UnicodeScalar? = switch named {
                        case "colon": ":"
                        case "tab": "\t"
                        case "newline": "\n"
                        case "amp": "&"
                        case "lt": "<"
                        case "gt": ">"
                        case "quot": "\""
                        case "apos": "'"
                        default: nil
                        }
                        if let replacement {
                            out.unicodeScalars.append(replacement)
                            i = j + 1
                            continue
                        }
                    }
                }
            }
            out.unicodeScalars.append(scalars[i])
            i += 1
        }
        return out
    }

    // MARK: - Entity Decoding, Encoding, and Whitespace Normalization

    private static func decodeString(_ data: Data, encodingName: String?) -> String? {
        if let encodingName {
            let lower = encodingName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch lower {
            case "utf-8", "utf8":
                if let s = String(data: data, encoding: .utf8) { return s }
            case "utf-16", "utf16":
                if let s = String(data: data, encoding: .utf16) { return s }
            case "iso-8859-1", "latin1", "latin-1":
                if let s = String(data: data, encoding: .isoLatin1) { return s }
            case "windows-1252", "cp1252":
                if let s = String(data: data, encoding: .windowsCP1252) { return s }
            default:
                break
            }
        }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(data: data, encoding: .isoLatin1)
    }

    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        out.reserveCapacity(text.count)
        let scalars = Array(text.unicodeScalars)
        let count = scalars.count
        var i = 0
        while i < count {
            if scalars[i] == "&" {
                var j = i + 1
                let limit = min(count, i + 12)
                while j < limit, scalars[j] != ";", scalars[j] != "&", !CharacterSet.whitespacesAndNewlines.contains(scalars[j]) {
                    j += 1
                }
                if j < limit, scalars[j] == ";" {
                    let entity = String(String.UnicodeScalarView(scalars[(i + 1)..<j]))
                    if let replacement = decodeSingleEntity(entity) {
                        out.append(replacement)
                        i = j + 1
                        continue
                    }
                }
            }
            out.unicodeScalars.append(scalars[i])
            i += 1
        }
        return out
    }

    private static func decodeSingleEntity(_ entity: String) -> String? {
        if entity.hasPrefix("#") {
            let rest = entity.dropFirst()
            let codePoint: UInt32?
            if rest.hasPrefix("x") || rest.hasPrefix("X") {
                codePoint = UInt32(rest.dropFirst(), radix: 16)
            } else {
                codePoint = UInt32(rest, radix: 10)
            }
            guard let codePoint, let scalar = UnicodeScalar(codePoint) else { return nil }
            return String(scalar)
        }
        switch entity.lowercased() {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return " "
        case "ndash": return "–"
        case "mdash": return "—"
        case "hellip": return "…"
        case "copy": return "©"
        case "reg": return "®"
        case "trade": return "™"
        case "lsquo": return "‘"
        case "rsquo": return "’"
        case "ldquo": return "“"
        case "rdquo": return "”"
        default: return nil
        }
    }

    private static func normalizeInlineWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func normalizeWhitespace(_ text: String) -> String {
        var lines: [String] = []
        var blankRun = 0
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let collapsed = rawLine.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if collapsed.isEmpty {
                if !lines.isEmpty, blankRun == 0 {
                    lines.append("")
                }
                blankRun += 1
            } else {
                lines.append(collapsed)
                blankRun = 0
            }
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    private static func capText(_ text: String) -> (String, Bool) {
        guard text.count > maximumExtractedTextChars else { return (text, false) }
        return (String(text.prefix(maximumExtractedTextChars)), true)
    }

    private static func extractMIMEBoundary(from text: String) -> String? {
        let headerSection = String(text.prefix(4096))
        for line in headerSection.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let range = trimmed.range(of: "boundary=", options: .caseInsensitive) else { continue }
            var value = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\"") {
                value.removeFirst()
                if let end = value.firstIndex(of: "\"") {
                    value = String(value[..<end])
                }
            } else if let semi = value.firstIndex(of: ";") {
                value = String(value[..<semi]).trimmingCharacters(in: .whitespaces)
            }
            if !value.isEmpty { return value }
        }
        return nil
    }

    private static func extractHeaderURL(named headerPrefix: String, from headerBlock: String) -> URL? {
        for line in headerBlock.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix(headerPrefix) {
                let raw = String(trimmed.dropFirst(headerPrefix.count)).trimmingCharacters(in: .whitespaces)
                return WebURL(string: raw)?.url
            }
        }
        return nil
    }

    private static func decodeQuotedPrintable(_ input: String) -> String {
        let normalized = input
            .replacingOccurrences(of: "=\r\n", with: "")
            .replacingOccurrences(of: "=\n", with: "")
        var bytes: [UInt8] = []
        bytes.reserveCapacity(normalized.utf8.count)
        let utf8 = Array(normalized.utf8)
        var i = 0
        while i < utf8.count {
            if utf8[i] == 0x3D, i + 2 < utf8.count,
               let hi = hexValue(utf8[i + 1]),
               let lo = hexValue(utf8[i + 2])
            {
                bytes.append((hi << 4) | lo)
                i += 3
            } else {
                bytes.append(utf8[i])
                i += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x41...0x46: byte - 0x41 + 10
        case 0x61...0x66: byte - 0x61 + 10
        default: nil
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
