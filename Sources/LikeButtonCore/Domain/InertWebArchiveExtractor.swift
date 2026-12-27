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

    private static let inertCSPMetaTag =
        #"<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline';">"#

    private static let droppedContainerTags: Set<String> = [
        "script", "style", "noscript", "template", "svg", "iframe", "object", "embed", "math",
    ]

    private static let sanitizeDroppedContainerTags: Set<String> = [
        "script", "iframe", "object", "embed", "noscript",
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

    /// Parses a Safari `.webarchive` binary/XML property list strictly via `PropertyListSerialization`.
    public static func extractWebArchive(data: Data) -> InertWebExtraction? {
        guard !data.isEmpty, data.count <= maximumInputBytes else { return nil }
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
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

    // MARK: - Linear HTML Text Extractor

    static func extractHTMLString(
        _ html: String,
        sourceURL: URL?,
        baseOmittedResourceCount: Int
    ) -> InertWebExtraction {
        var output = ""
        output.reserveCapacity(min(html.count, maximumExtractedTextChars + 256))
        var titleBuffer = ""
        var capturedTitle: String?
        var inTitle = false
        var skippedTag: String?
        var omittedResources = baseOmittedResourceCount
        var truncated = false

        let scalars = Array(html.unicodeScalars)
        let count = scalars.count
        var i = 0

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

        while i < count {
            let scalar = scalars[i]
            if scalar == "<" {
                // HTML comment <!-- ... -->
                if i + 3 < count,
                   scalars[i + 1] == "!",
                   scalars[i + 2] == "-",
                   scalars[i + 3] == "-"
                {
                    i += 4
                    while i + 2 < count {
                        if scalars[i] == "-", scalars[i + 1] == "-", scalars[i + 2] == ">" {
                            i += 3
                            break
                        }
                        i += 1
                    }
                    if i + 2 >= count { i = count }
                    continue
                }

                // Locate closing '>' respecting single/double quotes when not inside a raw skipped container.
                let tagStart = i + 1
                var j = tagStart
                var quote: UnicodeScalar?
                while j < count {
                    let c = scalars[j]
                    if let q = quote {
                        if c == q { quote = nil }
                    } else if skippedTag == nil, (c == "\"" || c == "'") {
                        quote = c
                    } else if c == ">" {
                        break
                    }
                    j += 1
                }
                if j >= count {
                    // Unclosed '<' at end of input; stop scanning tag.
                    break
                }

                let rawTagContent = String(String.UnicodeScalarView(scalars[tagStart..<j]))
                i = j + 1

                let parsed = parseTagHeader(rawTagContent)
                guard !parsed.name.isEmpty else { continue }

                if let activeSkip = skippedTag {
                    if parsed.isClosing, parsed.name == activeSkip {
                        skippedTag = nil
                    }
                    continue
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
                    continue
                }

                if countedActiveTags.contains(parsed.name) {
                    omittedResources += 1
                } else if externalResourceTags.contains(parsed.name),
                          hasExternalResourceReference(in: parsed.attributesRaw)
                {
                    omittedResources += 1
                }

                if droppedContainerTags.contains(parsed.name) {
                    if !parsed.isSelfClosing {
                        skippedTag = parsed.name
                    }
                    continue
                }

                if parsed.name == "title", !parsed.isSelfClosing {
                    inTitle = true
                    titleBuffer = ""
                } else if blockBreakTags.contains(parsed.name) {
                    appendText("\n")
                }
            } else {
                // Consume plain text until next '<'
                let textStart = i
                while i < count, scalars[i] != "<" {
                    i += 1
                }
                if skippedTag == nil {
                    let rawChunk = String(String.UnicodeScalarView(scalars[textStart..<i]))
                    let decoded = decodeEntities(rawChunk)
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

    private static func stripActiveHTML(_ html: String) -> (html: String, strippedCount: Int) {
        var result = ""
        result.reserveCapacity(html.count + inertCSPMetaTag.count + 32)
        var strippedCount = 0
        var injectedCSP = false
        var skippedTag: String?

        let scalars = Array(html.unicodeScalars)
        let count = scalars.count
        var i = 0

        while i < count {
            if scalars[i] == "<" {
                // Strip comments cleanly
                if i + 3 < count,
                   scalars[i + 1] == "!",
                   scalars[i + 2] == "-",
                   scalars[i + 3] == "-"
                {
                    i += 4
                    while i + 2 < count {
                        if scalars[i] == "-", scalars[i + 1] == "-", scalars[i + 2] == ">" {
                            i += 3
                            break
                        }
                        i += 1
                    }
                    if i + 2 >= count { i = count }
                    continue
                }

                let tagStart = i + 1
                var j = tagStart
                var quote: UnicodeScalar?
                while j < count {
                    let c = scalars[j]
                    if let q = quote {
                        if c == q { quote = nil }
                    } else if skippedTag == nil, (c == "\"" || c == "'") {
                        quote = c
                    } else if c == ">" {
                        break
                    }
                    j += 1
                }
                if j >= count { break }

                let rawTag = String(String.UnicodeScalarView(scalars[tagStart..<j]))
                i = j + 1

                let parsed = parseTagHeader(rawTag)
                if let activeSkip = skippedTag {
                    if parsed.isClosing, parsed.name == activeSkip {
                        skippedTag = nil
                    }
                    continue
                }

                if !parsed.isClosing, sanitizeDroppedContainerTags.contains(parsed.name) {
                    strippedCount += 1
                    if !parsed.isSelfClosing {
                        skippedTag = parsed.name
                    }
                    continue
                }

                if parsed.name == "base" {
                    strippedCount += 1
                    continue
                }

                if parsed.name == "meta" {
                    let lowerAttrs = parsed.attributesRaw.lowercased()
                    if lowerAttrs.contains("http-equiv") && (lowerAttrs.contains("refresh") || lowerAttrs.contains("content-security-policy")) {
                        strippedCount += 1
                        continue
                    }
                }

                if parsed.isClosing {
                    result.append("</\(parsed.name)>")
                    continue
                }

                if parsed.rawPrefixIsDeclaration {
                    result.append("<\(rawTag)>")
                    continue
                }

                let (cleanAttrs, attrStripped) = sanitizeAttributes(parsed.attributesRaw)
                strippedCount += attrStripped
                result.append("<\(parsed.name)")
                if !cleanAttrs.isEmpty {
                    result.append(" ")
                    result.append(cleanAttrs)
                }
                result.append(parsed.isSelfClosing ? "/>" : ">")

                if parsed.name == "head", !injectedCSP {
                    result.append("\n")
                    result.append(inertCSPMetaTag)
                    injectedCSP = true
                }
            } else {
                let start = i
                while i < count, scalars[i] != "<" { i += 1 }
                if skippedTag == nil {
                    result.append(String(String.UnicodeScalarView(scalars[start..<i])))
                }
            }
        }

        if !injectedCSP {
            result = "\(inertCSPMetaTag)\n\(result)"
        }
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
        guard lower.contains("src") || lower.contains("href") || lower.contains("srcset") else { return false }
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

    private static func sanitizeAttributes(_ attributesRaw: String) -> (String, Int) {
        guard !attributesRaw.isEmpty else { return ("", 0) }
        var kept: [String] = []
        var stripped = 0
        for (name, value) in parseAttributes(attributesRaw) {
            let lowerName = name.lowercased()
            // Drop all inline event handlers (onclick, onerror, onload, etc.)
            if lowerName.hasPrefix("on") {
                stripped += 1
                continue
            }
            // Drop dangerous URI schemes in URL-bearing attributes
            if ["href", "src", "xlink:href", "action", "formaction", "poster", "srcdoc", "data"].contains(lowerName) {
                if lowerName == "srcdoc" {
                    stripped += 1
                    continue
                }
                let collapsed = value.unicodeScalars
                    .filter { !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0) }
                    .map(String.init)
                    .joined()
                    .lowercased()
                if collapsed.hasPrefix("javascript:") || collapsed.hasPrefix("vbscript:") || collapsed.hasPrefix("data:text/html") {
                    stripped += 1
                    continue
                }
            }
            let escaped = value.replacingOccurrences(of: "\"", with: "&quot;")
            kept.append("\(name)=\"\(escaped)\"")
        }
        return (kept.joined(separator: " "), stripped)
    }

    private static func parseAttributes(_ raw: String) -> [(name: String, value: String)] {
        var result: [(String, String)] = []
        let chars = Array(raw)
        let count = chars.count
        var i = 0
        while i < count {
            while i < count, chars[i].isWhitespace { i += 1 }
            guard i < count else { break }
            let nameStart = i
            while i < count, !chars[i].isWhitespace, chars[i] != "=" { i += 1 }
            let name = String(chars[nameStart..<i])
            guard !name.isEmpty else { break }
            while i < count, chars[i].isWhitespace { i += 1 }
            if i < count, chars[i] == "=" {
                i += 1
                while i < count, chars[i].isWhitespace { i += 1 }
                guard i < count else {
                    result.append((name, ""))
                    break
                }
                let value: String
                if chars[i] == "\"" || chars[i] == "'" {
                    let q = chars[i]
                    i += 1
                    let valStart = i
                    while i < count, chars[i] != q { i += 1 }
                    value = String(chars[valStart..<i])
                    if i < count { i += 1 }
                } else {
                    let valStart = i
                    while i < count, !chars[i].isWhitespace { i += 1 }
                    value = String(chars[valStart..<i])
                }
                result.append((name, value))
            } else {
                result.append((name, ""))
            }
        }
        return result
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
