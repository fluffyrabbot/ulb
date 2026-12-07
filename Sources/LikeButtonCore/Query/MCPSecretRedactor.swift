// SPDX-License-Identifier: MIT

import Foundation

/// Best-effort deterministic secret, credential, and PII redactor for scoped MCP Context Packs
/// and grounded archive Q&A. Always treats content as untrusted data and never uploads anything.
public enum MCPSecretRedactor: Sendable {
    public struct Result: Sendable, Equatable {
        public var text: String
        public var redactionCount: Int

        public init(text: String, redactionCount: Int) {
            self.text = text
            self.redactionCount = redactionCount
        }
    }

    private struct PatternRule: Sendable {
        let label: String
        let regex: String
        let options: NSRegularExpression.Options
    }

    private static let rules: [PatternRule] = [
        // PEM private key blocks
        PatternRule(
            label: "[REDACTED:PRIVATE_KEY]",
            regex: #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----"#,
            options: []
        ),
        // ULB offline Ed25519 license keys
        PatternRule(
            label: "[REDACTED:LICENSE_KEY]",
            regex: #"\bULB1\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{20,}\b"#,
            options: []
        ),
        // Discord webhook URLs carrying embedded bearer tokens
        PatternRule(
            label: "[REDACTED:WEBHOOK_URL]",
            regex: #"https?://(?:[\w-]+\.)?discord(?:app)?\.com/api(?:/v\d+)?/webhooks/\d+/[A-Za-z0-9_-]{20,}"#,
            options: [.caseInsensitive]
        ),
        // Provider API keys (OpenAI, Anthropic, Stripe, GitHub, AWS, Slack, Google)
        PatternRule(
            label: "[REDACTED:API_KEY]",
            regex: #"\b(?:sk-ant-[A-Za-z0-9_-]{20,}|sk-(?:proj-|live-|test-)?[A-Za-z0-9_-]{20,}|pk_(?:live|test)_[A-Za-z0-9]{16,}|rk_(?:live|test)_[A-Za-z0-9]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{24,}|AKIA[0-9A-Z]{16}|xox[baprs]-[A-Za-z0-9-]{16,}|AIza[0-9A-Za-z_-]{35})\b"#,
            options: []
        ),
        // Explicit Authorization Bearer tokens / JWTs
        PatternRule(
            label: "Bearer [REDACTED:TOKEN]",
            regex: #"\bBearer\s+[A-Za-z0-9._~+/=-]{16,}\b"#,
            options: [.caseInsensitive]
        ),
        PatternRule(
            label: "[REDACTED:JWT]",
            regex: #"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"#,
            options: []
        ),
        // US Social Security Numbers
        PatternRule(
            label: "[REDACTED:SSN]",
            regex: #"\b(?!000|666|9\d\d)\d{3}-(?!00)\d{2}-(?!0000)\d{4}\b"#,
            options: []
        ),
        // Email addresses
        PatternRule(
            label: "[REDACTED:EMAIL]",
            regex: #"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"#,
            options: []
        ),
    ]

    private static let compiledRules: [(label: String, regex: NSRegularExpression)] = rules.compactMap { rule in
        guard let regex = try? NSRegularExpression(pattern: rule.regex, options: rule.options) else { return nil }
        return (rule.label, regex)
    }

    private static let cardCandidateRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\b(?:\d[ -]*?){13,19}\b"#,
        options: []
    )

    private static let receiptKeywords: [String] = [
        "order confirmation",
        "order summary",
        "payment receipt",
        "tax invoice",
        "billing receipt",
        "invoice #",
        "receipt #",
        "order #",
        "thank you for your order",
        "your amazon.com order",
        "confirmation number",
    ]

    private static let receiptURLFragments: [String] = [
        "/receipt",
        "/invoice",
        "/order-confirmation",
        "/orders/",
        "/your-orders",
        "/checkout/thank",
    ]

    /// Applies best-effort redaction to `text`, returning the scrubbed text and total replacement count.
    public static func redact(_ text: String) -> Result {
        guard !text.isEmpty else { return Result(text: text, redactionCount: 0) }
        var current = text
        var count = 0

        for (label, regex) in compiledRules {
            let ns = current as NSString
            let matches = regex.matches(in: current, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            count += matches.count
            current = regex.stringByReplacingMatches(
                in: current,
                range: NSRange(location: 0, length: ns.length),
                withTemplate: NSRegularExpression.escapedTemplate(for: label)
            )
        }

        // Luhn-validated payment card redaction (avoids clobbering ordinary timestamps or long IDs).
        if let cardRegex = cardCandidateRegex {
            let ns = current as NSString
            let matches = cardRegex.matches(in: current, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                let mutable = NSMutableString(string: current)
                for match in matches.reversed() {
                    let candidate = mutable.substring(with: match.range)
                    let digits = candidate.filter(\.isNumber)
                    if (13...19).contains(digits.count), passesLuhnCheck(digits) {
                        mutable.replaceCharacters(in: match.range, with: "[REDACTED:CARD]")
                        count += 1
                    }
                }
                current = mutable as String
            }
        }

        return Result(text: current, redactionCount: count)
    }

    /// Best-effort heuristic classifying saved receipts, invoices, and order confirmations so
    /// Context Packs with `excludeReceiptsAndOrders == true` hide sensitive purchase records.
    public static func looksLikeReceiptOrOrder(_ item: Item, additionalText: String? = nil) -> Bool {
        var urls: [String] = []
        if case .link(let url) = item.payload { urls.append(url.absoluteString.lowercased()) }
        if let page = item.provenance.pageURL { urls.append(page.absoluteString.lowercased()) }
        if let source = item.provenance.sourceURL { urls.append(source.absoluteString.lowercased()) }
        for url in urls {
            if receiptURLFragments.contains(where: { url.contains($0) }) {
                return true
            }
        }

        var parts: [String] = []
        if let title = item.provenance.title { parts.append(title) }
        if let pageTitle = item.provenance.pageTitle { parts.append(pageTitle) }
        switch item.payload {
        case .text(let preview): parts.append(preview)
        case .image(let fileName), .file(let fileName): parts.append(fileName)
        case .link: break
        }
        if let additionalText { parts.append(additionalText) }
        let combined = parts.joined(separator: " ").lowercased()
        return receiptKeywords.contains { combined.contains($0) }
    }

    private static func passesLuhnCheck(_ digits: String) -> Bool {
        var sum = 0
        var shouldDouble = false
        for ch in digits.reversed() {
            guard let digit = ch.wholeNumberValue else { return false }
            if shouldDouble {
                let doubled = digit * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += digit
            }
            shouldDouble.toggle()
        }
        return sum % 10 == 0
    }
}
