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
        sanitized() == nil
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
