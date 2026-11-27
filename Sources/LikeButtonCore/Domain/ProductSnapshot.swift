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

    /// Whether every field is `nil` or contains only whitespace/control characters.
    public var isEmpty: Bool {
        sanitized() == nil
    }

    /// Returns a normalized copy with control characters stripped, fields trimmed and bounded,
    /// and `currency` uppercased, or `nil` when no non-empty field remains.
    public func sanitized() -> ProductSnapshot? {
        let cleanPrice = Self.cleanField(price, limit: Self.maximumFieldLength)
        let cleanCurrency = Self.cleanField(currency, limit: Self.maximumCurrencyLength)?.uppercased()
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

    private static func cleanField(_ raw: String?, limit: Int) -> String? {
        guard let raw else { return nil }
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
                scalars.append(" ")
                pendingSpace = false
            }
            scalars.append(scalar)
            if scalars.count >= limit { break }
        }
        let cleaned = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
}
