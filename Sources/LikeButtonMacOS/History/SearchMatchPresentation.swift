// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore

/// Presentation metadata describing why a search query matched a visible item.
struct SearchMatchDetail: Sendable, Equatable {
    struct Badge: Sendable, Equatable {
        let field: MatchField
        let label: String
        let symbolName: String
    }

    let matchedFields: Set<MatchField>
    let snippets: [MatchField: String]
    let relevanceScore: Double?

    init(
        matchedFields: Set<MatchField>,
        snippets: [MatchField: String] = [:],
        relevanceScore: Double? = nil
    ) {
        self.matchedFields = matchedFields
        self.snippets = snippets
        self.relevanceScore = relevanceScore
    }

    init(from match: QueryMatch) {
        self.matchedFields = match.matchedFields
        self.snippets = match.snippets
        self.relevanceScore = match.relevanceScore
    }

    /// Combines details across multiple items collapsed into a single `SubjectStack`.
    func merged(with other: SearchMatchDetail) -> SearchMatchDetail {
        let combinedFields = matchedFields.union(other.matchedFields)
        var combinedSnippets = snippets
        for (field, snippet) in other.snippets where combinedSnippets[field] == nil {
            combinedSnippets[field] = snippet
        }
        let bestScore: Double?
        switch (relevanceScore, other.relevanceScore) {
        case (let lhs?, let rhs?): bestScore = max(lhs, rhs)
        case (let lhs?, nil): bestScore = lhs
        case (nil, let rhs?): bestScore = rhs
        case (nil, nil): bestScore = nil
        }
        return SearchMatchDetail(
            matchedFields: combinedFields,
            snippets: combinedSnippets,
            relevanceScore: bestScore
        )
    }

    /// True when the query already matched the visible title or file name directly.
    private var matchedDirectlyInTitle: Bool {
        matchedFields.contains(.title) || matchedFields.contains(.fileName)
    }

    /// The highest-signal non-obvious field explaining why this item matched.
    ///
    /// Enrichment and semantic hits (`ocr`, `linkText`, `semantic`) always surface even if
    /// another field also matched, because they represent hidden indexed content. Lexical
    /// body/product/metadata badges appear only when the title itself did not already match.
    var primaryBadge: Badge? {
        if matchedFields.contains(.ocr) {
            return Badge(field: .ocr, label: String(localized: "Image text", bundle: .module), symbolName: "text.viewfinder")
        }
        if matchedFields.contains(.transcript) {
            return Badge(field: .transcript, label: String(localized: "Transcript", bundle: .module), symbolName: "waveform")
        }
        if matchedFields.contains(.linkText) {
            return Badge(field: .linkText, label: String(localized: "Linked page", bundle: .module), symbolName: "doc.text")
        }
        if matchedFields.contains(.semantic) && !matchedDirectlyInTitle && !matchedFields.contains(.textBody) {
            return Badge(field: .semantic, label: String(localized: "Related", bundle: .module), symbolName: "sparkles")
        }
        if !matchedDirectlyInTitle {
            if matchedFields.contains(.product) {
                return Badge(field: .product, label: String(localized: "Product", bundle: .module), symbolName: "bag")
            }
            if matchedFields.contains(.textBody) {
                return Badge(field: .textBody, label: String(localized: "Text", bundle: .module), symbolName: "text.alignleft")
            }
            if matchedFields.contains(.pageTitle) {
                return Badge(field: .pageTitle, label: String(localized: "Page title", bundle: .module), symbolName: "globe")
            }
            if matchedFields.contains(.url) {
                return Badge(field: .url, label: String(localized: "Address", bundle: .module), symbolName: "link")
            }
            if matchedFields.contains(.application) {
                return Badge(field: .application, label: String(localized: "App", bundle: .module), symbolName: "app")
            }
        }
        if matchedFields.contains(.semantic) && matchedFields == [.semantic] {
            return Badge(field: .semantic, label: String(localized: "Related", bundle: .module), symbolName: "sparkles")
        }
        return nil
    }

    /// A single-line centered excerpt for the best non-obvious matched field, if available.
    var primarySnippet: String? {
        let preferredOrder: [MatchField]
        if matchedDirectlyInTitle {
            preferredOrder = [.ocr, .transcript, .linkText]
        } else {
            preferredOrder = [.ocr, .transcript, .linkText, .product, .textBody, .pageTitle, .url]
        }
        for field in preferredOrder {
            if let raw = snippets[field], let normalized = Self.normalizeSnippet(raw) {
                return normalized
            }
        }
        return nil
    }

    var hasPresentation: Bool {
        primaryBadge != nil || primarySnippet != nil
    }

    /// Compact single-line summary combining badge and snippet for grid captions or tooltips.
    var compactSummary: String? {
        switch (primaryBadge?.label, primarySnippet) {
        case (let label?, let snippet?): "\(label) · \(snippet)"
        case (let label?, nil): label
        case (nil, let snippet?): snippet
        case (nil, nil): nil
        }
    }

    /// Strips Unicode bidi controls and non-whitespace control characters from untrusted text.
    static func sanitizeDisplayText(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            let v = scalar.value
            // Reject C0/C1 controls except tab/newline/CR, plus Unicode bidi overrides/isolates/marks.
            if (v < 0x20 && v != 0x09 && v != 0x0A && v != 0x0D)
                || v == 0x7F
                || (0x80...0x9F).contains(v)
                || v == 0x061C
                || (0x200E...0x200F).contains(v)
                || (0x202A...0x202E).contains(v)
                || (0x2066...0x2069).contains(v)
                || v == 0xFEFF
            {
                continue
            }
            scalars.append(scalar)
        }
        return String(scalars)
    }

    static func normalizeSnippet(_ text: String, maximumCharacters: Int = 140) -> String? {
        let sanitized = sanitizeDisplayText(text)
        let collapsed = sanitized
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        let bounded = collapsed.prefix(maximumCharacters + 1)
        guard bounded.count > maximumCharacters else { return String(bounded) }
        return String(collapsed.prefix(max(1, maximumCharacters - 1))) + "…"
    }
}

/// Safe, pure-Swift block representation of extracted Markdown (`link_markdown`) for offline reading.
enum ReadableMarkdownBlock: Equatable, Sendable, Identifiable {
    case heading(level: Int, text: String, index: Int)
    case paragraph(text: String, index: Int)
    case code(language: String?, text: String, index: Int)
    case quote(text: String, index: Int)
    case bullet(level: Int, text: String, index: Int)
    case divider(index: Int)

    var id: Int {
        switch self {
        case .heading(_, _, let index),
             .paragraph(_, let index),
             .code(_, _, let index),
             .quote(_, let index),
             .bullet(_, _, let index),
             .divider(let index):
            index
        }
    }
}

/// Parsed offline Markdown document with truncation flag for explicit reader feedback.
struct ParsedMarkdownDocument: Equatable, Sendable {
    let blocks: [ReadableMarkdownBlock]
    let isTruncated: Bool
}

/// Parses bounded Markdown text into display blocks without invoking WebKit or remote resources.
enum ReadableMarkdownParser {
    static let maximumBlocks = 250
    static let maximumCharacters = 48_000

    /// Strips a leading YAML frontmatter block (`--- ... ---`) from a saved Markdown snapshot
    /// while leaving ordinary horizontal rules inside body text untouched.
    static func strippingYAMLFrontmatter(_ markdown: String) -> String {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else {
            return markdown
        }
        let searchLimit = min(lines.count, 60)
        for index in 1..<searchLimit {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." {
                let bodyLines = lines.dropFirst(index + 1)
                return bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return markdown
    }

    static func parseDocument(_ markdown: String) -> ParsedMarkdownDocument {
        let prefixSlice = markdown.prefix(maximumCharacters + 1)
        let wasCharacterTruncated = prefixSlice.count > maximumCharacters
        let boundedRaw = wasCharacterTruncated ? String(markdown.prefix(maximumCharacters)) : String(prefixSlice)
        let sanitized = SearchMatchDetail.sanitizeDisplayText(boundedRaw)
        let lines = sanitized.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)

        var blocks: [ReadableMarkdownBlock] = []
        var wasBlockTruncated = false
        var paragraphLines: [String] = []
        var quoteLines: [String] = []
        var codeLines: [String] = []
        var codeLanguage: String?
        var activeFence: String?

        func appendBlock(_ makeBlock: (Int) -> ReadableMarkdownBlock) {
            if blocks.count < maximumBlocks {
                blocks.append(makeBlock(blocks.count))
            } else {
                wasBlockTruncated = true
            }
        }

        func flushParagraph() {
            guard !paragraphLines.isEmpty else { return }
            let joined = paragraphLines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            paragraphLines.removeAll(keepingCapacity: true)
            if !joined.isEmpty {
                appendBlock { .paragraph(text: joined, index: $0) }
            }
        }

        func flushQuote() {
            guard !quoteLines.isEmpty else { return }
            let joined = quoteLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            quoteLines.removeAll(keepingCapacity: true)
            if !joined.isEmpty {
                appendBlock { .quote(text: joined, index: $0) }
            }
        }

        func flushCode() {
            let joined = codeLines.joined(separator: "\n")
            let language = codeLanguage
            codeLines.removeAll(keepingCapacity: true)
            codeLanguage = nil
            activeFence = nil
            if !joined.isEmpty {
                appendBlock { .code(language: language, text: joined, index: $0) }
            }
        }

        for rawLine in lines {
            if blocks.count >= maximumBlocks {
                wasBlockTruncated = true
                break
            }
            let line = String(rawLine)
            let leadingSpaces = line.prefix(while: { $0 == " " || $0 == "\t" })
                .reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let fence = activeFence {
                if trimmed.hasPrefix(fence), trimmed.allSatisfy({ $0 == fence.first }) {
                    flushCode()
                } else {
                    codeLines.append(line)
                }
                continue
            }

            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flushParagraph()
                flushQuote()
                let fenceCharacter = trimmed.first!
                let fenceLength = trimmed.prefix(while: { $0 == fenceCharacter }).count
                activeFence = String(repeating: fenceCharacter, count: fenceLength)
                let remainder = trimmed.dropFirst(fenceLength).trimmingCharacters(in: .whitespaces)
                codeLanguage = remainder.isEmpty ? nil : remainder
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                flushQuote()
                continue
            }

            if isHorizontalRule(trimmed) {
                flushParagraph()
                flushQuote()
                appendBlock { .divider(index: $0) }
                continue
            }

            if let (level, headingText) = parseHeading(trimmed) {
                flushParagraph()
                flushQuote()
                appendBlock { .heading(level: level, text: headingText, index: $0) }
                continue
            }

            if trimmed.hasPrefix(">") {
                flushParagraph()
                var stripped = String(trimmed.dropFirst())
                if stripped.hasPrefix(" ") { stripped.removeFirst() }
                quoteLines.append(stripped)
                continue
            } else if !quoteLines.isEmpty {
                flushQuote()
            }

            if let bulletText = parseBullet(trimmed) {
                flushParagraph()
                let indentLevel = min(3, leadingSpaces / 2)
                appendBlock { .bullet(level: indentLevel, text: bulletText, index: $0) }
                continue
            }

            paragraphLines.append(trimmed)
        }

        if activeFence != nil {
            flushCode()
        }
        flushQuote()
        flushParagraph()
        return ParsedMarkdownDocument(blocks: blocks, isTruncated: wasCharacterTruncated || wasBlockTruncated)
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let stripped = trimmed.filter { $0 != " " }
        guard stripped.count >= 3, let marker = stripped.first, marker == "-" || marker == "*" || marker == "_" else {
            return false
        }
        return stripped.allSatisfy { $0 == marker }
    }

    private static func parseHeading(_ trimmed: String) -> (Int, String)? {
        let hashes = trimmed.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return nil }
        let after = trimmed.dropFirst(hashes)
        guard after.first == " " else { return nil }
        let title = after.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        return (hashes, title)
    }

    private static func parseBullet(_ trimmed: String) -> String? {
        for prefix in ["- ", "* ", "• "] {
            if trimmed.hasPrefix(prefix) {
                let text = trimmed.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                return text.isEmpty ? nil : text
            }
        }
        // Ordered list item such as "1. First item"
        let digits = trimmed.prefix(while: \.isASCIIWholeNumber)
        if !digits.isEmpty, digits.count <= 4 {
            let remainder = trimmed.dropFirst(digits.count)
            if remainder.hasPrefix(". ") {
                let text = remainder.dropFirst(2).trimmingCharacters(in: .whitespaces)
                return text.isEmpty ? nil : text
            }
        }
        return nil
    }
}

private extension Character {
    var isASCIIWholeNumber: Bool {
        asciiValue.map { (0x30...0x39).contains($0) } ?? false
    }
}
