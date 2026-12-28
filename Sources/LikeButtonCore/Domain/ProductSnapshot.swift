// SPDX-License-Identifier: MIT

import Foundation

/// Point-in-time structured product metadata captured with a saved web item or mobile share.
///
/// Stored strictly as optional provenance inside file metadata (`StoreCodec.Record` / `.webloc`
/// / PNG `iTXt` / JPEG `COM`) and cached in the disposable `StoreCatalogCache`. No background
/// price polling or authoritative store database is ever created.
public struct ProductSnapshot: Codable, Sendable, Equatable {
    public static let maximumFieldLength = 200
    public static let maximumCurrencyLength = 16

    public var price: String?
    public var currency: String?
    public var brand: String?
    public var merchant: String?
    public var sku: String?
    public var availability: String?

    public init(
        price: String? = nil,
        currency: String? = nil,
        brand: String? = nil,
        merchant: String? = nil,
        sku: String? = nil,
        availability: String? = nil
    ) {
        self.price = price
        self.currency = currency
        self.brand = brand
        self.merchant = merchant
        self.sku = sku
        self.availability = availability
    }

    private enum CodingKeys: String, CodingKey {
        case price, currency, brand, merchant, sku, availability
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = ProductSnapshot(
            price: try container.decodeIfPresent(String.self, forKey: .price),
            currency: try container.decodeIfPresent(String.self, forKey: .currency),
            brand: try container.decodeIfPresent(String.self, forKey: .brand),
            merchant: try container.decodeIfPresent(String.self, forKey: .merchant),
            sku: try container.decodeIfPresent(String.self, forKey: .sku),
            availability: try container.decodeIfPresent(String.self, forKey: .availability)
        ).sanitized()
        self = decoded ?? ProductSnapshot()
    }

    /// Whether every field is `nil` or contains only whitespace/control characters.
    public var isEmpty: Bool {
        !Self.hasContent(price)
            && !Self.hasContent(currency)
            && !Self.hasContent(brand)
            && !Self.hasContent(merchant)
            && !Self.hasContent(sku)
            && !Self.hasContent(availability)
    }

    private static func hasContent(_ raw: String?) -> Bool {
        guard let raw, !raw.isEmpty else { return false }
        for scalar in raw.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar)
                || scalar == "\u{200B}"
                || (scalar.value >= 0x202A && scalar.value <= 0x202E)
                || (scalar.value >= 0x2066 && scalar.value <= 0x2069)
                || CharacterSet.whitespacesAndNewlines.contains(scalar)
            {
                continue
            }
            return true
        }
        return false
    }

    /// Leading numeric price amount parsed from `price` for sorting, or `nil` when absent or non-numeric.
    /// For ranges such as `$45.00 – $85.00`, returns the lower bound (`45.00`).
    public var priceAmount: Decimal? {
        guard let clean = sanitized(), let cleanPrice = clean.price else { return nil }
        return Self.parsePriceAmount(cleanPrice, currency: clean.currency)
    }

    private static let dotThousandsCurrencies: Set<String> = [
        "EUR", "CHF", "DKK", "NOK", "SEK", "PLN", "CZK", "HUF", "RON",
        "BRL", "ARS", "CLP", "COP", "IDR", "VND", "TRY",
    ]

    /// Parses a leading non-negative price token from display text (supporting `$`, `£`, `€`, `¥`,
    /// full-width and Arabic-Indic digits, Swiss apostrophe separators, US/UK and European
    /// separators, ISO currency prefixes/suffixes, and price ranges).
    public static func parsePriceAmount(_ raw: String, currency: String? = nil) -> Decimal? {
        // Normalize full-width characters, Arabic-Indic / Eastern Arabic-Indic digits and
        // separators, and trim surrounding whitespace.
        let normalizedRaw = Self.normalizeLocalizedDigitsAndPunctuation(raw)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedRaw.isEmpty else { return nil }

        // For price ranges such as "$45.00 – $85.00" or "$45.00 - $85.00", parse the leading bound.
        let leadingSegment = Self.leadingRangeSegment(normalizedRaw)
        guard !leadingSegment.isEmpty else { return nil }

        // Reject any negative sign before or inside the currency prefix (e.g. "-12.00", "-$12.00", "$-12.00").
        if leadingSegment.contains("-") || leadingSegment.contains("−") {
            return nil
        }

        // Strip a single optional leading currency prefix and/or trailing currency suffix.
        let usesDotThousandsCurrency = Self.indicatesDotThousandsCurrency(leadingSegment, currency: currency)
        let core = Self.stripLeadingAndTrailingCurrency(leadingSegment)
        guard !core.isEmpty else { return nil }

        // Every character in `core` must belong to the numeric token; reject partial matches
        // such as "2 for $10", "12..99", or scientific notation "1e309".
        let chars = Array(core)
        var token = ""
        var index = 0
        while index < chars.count {
            let ch = chars[index]
            if ch.isASCII && ch.isNumber {
                token.append(ch)
                index += 1
            } else if ch == "." || ch == "," {
                // Allow leading decimal (".99", ",99") or interior separator between digits.
                let nextIsDigit = (index + 1 < chars.count) && chars[index + 1].isASCII && chars[index + 1].isNumber
                guard nextIsDigit else { return nil }
                if index > 0 {
                    let prev = chars[index - 1]
                    guard prev.isASCII && prev.isNumber else { return nil }
                }
                token.append(ch)
                index += 1
            } else if ch == "'" || ch == "’" || ch == " " || ch == "\u{00A0}" || ch == "\u{202F}" {
                // Thousands grouping separator: must be preceded by a digit and followed by exactly 3 digits.
                guard index > 0,
                      chars[index - 1].isASCII && chars[index - 1].isNumber,
                      index + 3 < chars.count,
                      chars[index + 1].isASCII && chars[index + 1].isNumber,
                      chars[index + 2].isASCII && chars[index + 2].isNumber,
                      chars[index + 3].isASCII && chars[index + 3].isNumber,
                      (index + 4 >= chars.count || !(chars[index + 4].isASCII && chars[index + 4].isNumber))
                else { return nil }
                index += 1
            } else {
                return nil
            }
        }

        guard !token.isEmpty else { return nil }
        if token.hasPrefix(".") || token.hasPrefix(",") {
            token = "0" + token
        }

        let dotCount = token.filter { $0 == "." }.count
        let commaCount = token.filter { $0 == "," }.count

        let normalized: String
        if dotCount > 0 && commaCount > 0 {
            guard let lastDot = token.lastIndex(of: "."), let lastComma = token.lastIndex(of: ",") else {
                return nil
            }
            if lastDot > lastComma {
                // US/UK style: 1,234.56
                guard dotCount == 1 else { return nil }
                let parts = token.split(separator: ".", maxSplits: 1)
                guard Self.isValidGroupedInteger(parts[0], separator: ",") else { return nil }
                normalized = parts[0].replacingOccurrences(of: ",", with: "") + "." + parts[1]
            } else {
                // European style: 1.234,56
                guard commaCount == 1 else { return nil }
                let parts = token.split(separator: ",", maxSplits: 1)
                guard Self.isValidGroupedInteger(parts[0], separator: ".") else { return nil }
                normalized = parts[0].replacingOccurrences(of: ".", with: "") + "." + parts[1]
            }
        } else if commaCount > 0 {
            if commaCount == 1 {
                let parts = token.split(separator: ",", maxSplits: 1)
                if parts[1].count == 1 || parts[1].count == 2 {
                    normalized = "\(parts[0]).\(parts[1])"
                } else if Self.isValidGroupedInteger(Substring(token), separator: ",") {
                    normalized = token.replacingOccurrences(of: ",", with: "")
                } else {
                    return nil
                }
            } else {
                guard Self.isValidGroupedInteger(Substring(token), separator: ",") else { return nil }
                normalized = token.replacingOccurrences(of: ",", with: "")
            }
        } else if dotCount > 1 {
            guard Self.isValidGroupedInteger(Substring(token), separator: ".") else { return nil }
            normalized = token.replacingOccurrences(of: ".", with: "")
        } else if dotCount == 1 {
            let parts = token.split(separator: ".", maxSplits: 1)
            if usesDotThousandsCurrency,
               parts[0] != "0",
               Self.isValidGroupedInteger(Substring(token), separator: ".") {
                normalized = token.replacingOccurrences(of: ".", with: "")
            } else {
                normalized = token
            }
        } else {
            normalized = token
        }

        guard let amount = Decimal(string: normalized, locale: Self.posixLocale),
              !amount.isNaN,
              amount >= 0
        else { return nil }
        return amount
    }

    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let leadingCurrencyRegexes: [NSRegularExpression] = [
        #"^(?:CA|US|AU|NZ|HK|SG|NT|MX|AR|CL|CO|A|S|R)\$\s*"#,
        #"^[A-Za-z]{3}\s+"#,
        #"^(?:kr|zł|Rp)\s*"#,
        #"^\p{Sc}\s*"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }
    private static let trailingCurrencyRegexes: [NSRegularExpression] = [
        #"\s*\p{Sc}$"#,
        #"\s+(?:kr|zł|Rp|[A-Za-z]{3})$"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    private static func normalizeLocalizedDigitsAndPunctuation(_ raw: String) -> String {
        var out = String.UnicodeScalarView()
        out.reserveCapacity(raw.unicodeScalars.count)
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 0xFF10...0xFF19: // Full-width 0-9
                out.append(UnicodeScalar(0x30 + (scalar.value - 0xFF10))!)
            case 0x0660...0x0669: // Arabic-Indic 0-9
                out.append(UnicodeScalar(0x30 + (scalar.value - 0x0660))!)
            case 0x06F0...0x06F9: // Eastern Arabic-Indic 0-9
                out.append(UnicodeScalar(0x30 + (scalar.value - 0x06F0))!)
            case 0xFF0E, 0x066B: // Full-width '.', Arabic decimal separator
                out.append(".")
            case 0xFF0C, 0x066C: // Full-width ',', Arabic thousands separator
                out.append(",")
            case 0xFF04: out.append("$")
            case 0xFFE5: out.append("¥")
            case 0xFFE1: out.append("£")
            case 0xFFE6: out.append("₩")
            case 0xFF0D: out.append("-")
            case 0xFF07: out.append("'")
            default:
                out.append(scalar)
            }
        }
        return String(out)
    }

    private static func leadingRangeSegment(_ text: String) -> String {
        for separator in ["–", "—", " - ", " − ", " to "] {
            if let range = text.range(of: separator) {
                return String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return text
    }

    private static func indicatesDotThousandsCurrency(_ text: String, currency: String?) -> Bool {
        if let code = currency?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
           dotThousandsCurrencies.contains(code) {
            return true
        }
        if text.contains("€") || text.contains("zł") || text.contains("R$") || text.contains("₫") || text.contains("₺") {
            return true
        }
        let upper = text.uppercased()
        return dotThousandsCurrencies.contains { code in
            upper.hasPrefix(code + " ") || upper.hasSuffix(" " + code) || upper.hasPrefix(code + "\u{00A0}") || upper.hasSuffix("\u{00A0}" + code)
        }
    }

    private static func stripLeadingAndTrailingCurrency(_ text: String) -> String {
        var slice = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for regex in leadingCurrencyRegexes {
            let full = NSRange(slice.startIndex..<slice.endIndex, in: slice)
            if let match = regex.firstMatch(in: slice, range: full),
               let range = Range(match.range, in: slice)
            {
                slice = slice[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        for regex in trailingCurrencyRegexes {
            let full = NSRange(slice.startIndex..<slice.endIndex, in: slice)
            if let match = regex.firstMatch(in: slice, range: full),
               let range = Range(match.range, in: slice)
            {
                slice = slice[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        return slice
    }

    private static func isValidGroupedInteger(_ slice: Substring, separator: Character) -> Bool {
        let groups = slice.split(separator: separator, omittingEmptySubsequences: false)
        guard groups.count >= 2,
              let first = groups.first,
              (1...3).contains(first.count),
              first.allSatisfy({ $0.isASCII && $0.isNumber })
        else { return false }
        return groups.dropFirst().allSatisfy { $0.count == 3 && $0.allSatisfy({ $0.isASCII && $0.isNumber }) }
    }

    /// Returns a normalized copy with control characters stripped, fields trimmed and bounded,
    /// and `currency` uppercased, or `nil` when no non-empty field remains.
    public func sanitized() -> ProductSnapshot? {
        let cleanPrice = Self.cleanField(price, limit: Self.maximumFieldLength)
        let cleanCurrency = Self.cleanField(currency, limit: Self.maximumCurrencyLength * 4)
            .flatMap { Self.cleanField($0.uppercased(), limit: Self.maximumCurrencyLength) }
        let cleanBrand = Self.cleanField(brand, limit: Self.maximumFieldLength)
        let cleanMerchant = Self.cleanField(merchant, limit: Self.maximumFieldLength)
        let cleanSKU = Self.cleanField(sku, limit: Self.maximumFieldLength)
        let cleanAvailability = Self.cleanField(availability, limit: Self.maximumFieldLength)

        guard cleanPrice != nil
            || cleanCurrency != nil
            || cleanBrand != nil
            || cleanMerchant != nil
            || cleanSKU != nil
            || cleanAvailability != nil
        else { return nil }

        return ProductSnapshot(
            price: cleanPrice,
            currency: cleanCurrency,
            brand: cleanBrand,
            merchant: cleanMerchant,
            sku: cleanSKU,
            availability: cleanAvailability
        )
    }

    /// Space-separated search terms indexed in `Item.searchableText` and `SearchIndex`.
    public var searchableText: String {
        [brand, merchant, price, currency, sku, availability]
            .compactMap { Self.cleanField($0, limit: Self.maximumFieldLength) }
            .joined(separator: " ")
    }

    /// Concise human-readable summary used for search snippets.
    public var summaryText: String {
        let vendor = Self.cleanField(brand, limit: Self.maximumFieldLength)
            ?? Self.cleanField(merchant, limit: Self.maximumFieldLength)
        let parts = [
            Self.cleanField(price, limit: Self.maximumFieldLength),
            vendor,
            Self.cleanField(availability, limit: Self.maximumFieldLength),
            Self.cleanField(sku, limit: Self.maximumFieldLength),
        ].compactMap { $0 }
        return parts.joined(separator: " · ")
    }

    /// Returns `summaryText` when it matches a folded query word, or appends matching secondary
    /// fields (such as `currency` or `merchant`) so search snippets include the hit.
    public func matchingSnippet(for foldedWords: [String]) -> String? {
        guard !foldedWords.isEmpty else { return nil }
        let summary = summaryText
        if !summary.isEmpty {
            let foldedSummary = SearchTextFolding.fold(summary)
            if foldedWords.contains(where: { foldedSummary.contains($0) }) {
                return summary
            }
        }
        let search = searchableText
        guard !search.isEmpty else { return nil }
        let foldedSearch = SearchTextFolding.fold(search)
        guard foldedWords.contains(where: { foldedSearch.contains($0) }) else {
            return nil
        }
        let cleanFields = [price, currency, brand, merchant, availability, sku]
            .compactMap { Self.cleanField($0, limit: Self.maximumFieldLength) }
        var seen: Set<String> = []
        let extras = cleanFields.filter { field in
            guard seen.insert(field).inserted else { return false }
            let foldedField = SearchTextFolding.fold(field)
            let matches = foldedWords.contains { foldedField.contains($0) }
            if !matches { return false }
            if !summary.isEmpty && SearchTextFolding.fold(summary).contains(foldedField) {
                return false
            }
            return true
        }
        if !summary.isEmpty && !extras.isEmpty {
            return "\(summary) · \(extras.joined(separator: " · "))"
        }
        return summary.isEmpty ? search : summary
    }

    private static func cleanField(_ raw: String?, limit: Int) -> String? {
        guard let raw, limit > 0 else { return nil }
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(min(raw.unicodeScalars.count, limit))
        var pendingSpace = false
        for scalar in raw.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) || scalar == "\u{200B}" || (scalar.value >= 0x202A && scalar.value <= 0x202E) || (scalar.value >= 0x2066 && scalar.value <= 0x2069) {
                pendingSpace = !scalars.isEmpty
                continue
            }
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                pendingSpace = !scalars.isEmpty
                continue
            }
            if pendingSpace {
                guard scalars.count + 2 <= limit else { break }
                scalars.append(" ")
                pendingSpace = false
            } else if scalars.count >= limit {
                break
            }
            scalars.append(scalar)
        }
        let cleaned = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
}
