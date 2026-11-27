// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct ProductSnapshotTests {
    private let like = Reaction.standard[0]
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    private static let minimalPNG = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
        0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82,
    ])

    private static func stripAllExtendedAttributes(at url: URL) throws {
        let path = url.path(percentEncoded: false)
        let size = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return }
        var buffer = [CChar](repeating: 0, count: size)
        let read = listxattr(path, &buffer, size, XATTR_NOFOLLOW)
        guard read > 0 else { return }
        var offset = 0
        while offset < read {
            let end = buffer[offset..<read].firstIndex(of: 0) ?? read
            let name = String(decoding: buffer[offset..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self)
            _ = removexattr(path, name, XATTR_NOFOLLOW)
            offset = end + 1
        }
    }

    @Test func sanitizesControlCharactersLengthsCurrencyAndEmptyValues() {
        let raw = ProductSnapshot(
            price: "  $249.00\u{0000}\u{202E}  ",
            currency: " usd\u{200B} ",
            brand: String(repeating: "A", count: ProductSnapshot.maximumFieldLength + 40),
            merchant: "North\n\tLoom",
            sku: " NL-COAT-42 ",
            availability: "In   stock"
        )
        let cleaned = raw.sanitized()
        #expect(cleaned == ProductSnapshot(
            price: "$249.00",
            currency: "USD",
            brand: String(repeating: "A", count: ProductSnapshot.maximumFieldLength),
            merchant: "North Loom",
            sku: "NL-COAT-42",
            availability: "In stock"
        ))
        #expect(cleaned?.isEmpty == false)
        #expect(cleaned?.summaryText == "$249.00 · " + String(repeating: "A", count: ProductSnapshot.maximumFieldLength) + " · In stock · NL-COAT-42")
        #expect(cleaned?.searchableText.contains("NL-COAT-42") == true)

        let oversizedCurrency = ProductSnapshot(currency: "usdollarsarewaytoolong")
        #expect(oversizedCurrency.sanitized()?.currency == String("USDOLLARSAREWAYTOOLONG".prefix(ProductSnapshot.maximumCurrencyLength)))

        let empty = ProductSnapshot(price: "  \u{200B}\n\t ", currency: "\u{0007}", brand: nil)
        #expect(empty.sanitized() == nil)
        #expect(empty.isEmpty)
    }

    @Test func canonicalizesStorefrontURLsAndDetectsShortlinksAndCheckouts() throws {
        // Amazon /dp/ and /gp/product/ normalize to canonical uppercase ASIN URLs without tracking.
        let amazonDirty = try #require(URL(string: "https://smile.amazon.co.uk/Audio-Headphones/gp/product/b09xs7jwhh/ref=sr_1_3?qid=123&tag=abc#reviews"))
        #expect(ProductURLCanonicalizer.canonicalize(amazonDirty).absoluteString == "https://www.amazon.co.uk/dp/B09XS7JWHH")

        // Etsy strips localized prefix, slug, and tracking query parameters.
        let etsyDirty = try #require(URL(string: "https://m.etsy.com/uk/listing/1234567890/ceramic-mug?click_key=abc&utm_medium=share"))
        #expect(ProductURLCanonicalizer.canonicalize(etsyDirty).absoluteString == "https://www.etsy.com/listing/1234567890")

        // eBay strips slug and affiliate parameters.
        let ebayDirty = try #require(URL(string: "https://www.ebay.com/itm/vintage-knit/334455667788?mkcid=1&mkrid=711"))
        #expect(ProductURLCanonicalizer.canonicalize(ebayDirty).absoluteString == "https://www.ebay.com/itm/334455667788")

        // Shopify /collections/<c>/products/<p> preserves meaningful `?variant=` while removing tracking params.
        let shopifyDirty = try #require(URL(string: "https://shop.example/collections/outerwear/products/wool-coat?variant=42&utm_source=ig&fbclid=xyz#details"))
        #expect(ProductURLCanonicalizer.canonicalize(shopifyDirty).absoluteString == "https://shop.example/products/wool-coat?variant=42")

        // Shortlink detection.
        #expect(ProductURLCanonicalizer.isRetailShortlink(try #require(URL(string: "https://a.co/d/2abcXYZ"))))
        #expect(ProductURLCanonicalizer.isRetailShortlink(try #require(URL(string: "https://www.etsy.me/3abc123"))))
        #expect(!ProductURLCanonicalizer.isRetailShortlink(try #require(URL(string: "https://shop.example/products/wool-coat"))))
        #expect(!ProductURLCanonicalizer.isRetailShortlink(try #require(URL(string: "https://user:pass@a.co/d/2abcXYZ"))))

        // Checkout / payment detection.
        #expect(ProductURLCanonicalizer.isCheckoutOrPaymentURL(try #require(URL(string: "https://checkout.stripe.com/c/pay/cs_123"))))
        #expect(ProductURLCanonicalizer.isCheckoutOrPaymentURL(try #require(URL(string: "https://shop.example/12345/checkouts/token"))))
        #expect(ProductURLCanonicalizer.isCheckoutOrPaymentURL(try #require(URL(string: "https://www.amazon.com/gp/cart/view.html"))))
        #expect(ProductURLCanonicalizer.isCheckoutOrPaymentURL(try #require(URL(string: "https://www.paypal.com/checkoutnow?token=abc"))))
        #expect(!ProductURLCanonicalizer.isCheckoutOrPaymentURL(try #require(URL(string: "https://shop.example/products/wool-coat"))))
    }

    @Test func persistsProductAcrossWeblocPNGMetadataAndCatalogCacheV2AndIndexesSearch() throws {
        let temporary = try TemporaryStore()
        let product = ProductSnapshot(
            price: "$249.00",
            currency: "USD",
            brand: "North Loom",
            merchant: "North Loom",
            sku: "NL-COAT-42",
            availability: "In stock"
        )

        // 1. `.webloc` writes dedicated ULBProduct* plist keys and survives xattr removal.
        let linkItem = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://shop.example/products/wool-coat?variant=42"))),
                title: "Merino Wool Coat",
                product: product
            ),
            reaction: like,
            method: .browserExtension,
            date: date
        )
        let weblocURL = temporary.store.fileURL(of: linkItem)
        let plistData = try Data(contentsOf: weblocURL)
        let plist = try #require(try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any])
        #expect(plist[LinkFile.ProvenanceKey.productPrice] as? String == "$249.00")
        #expect(plist[LinkFile.ProvenanceKey.productCurrency] as? String == "USD")
        #expect(plist[LinkFile.ProvenanceKey.productBrand] as? String == "North Loom")
        #expect(plist[LinkFile.ProvenanceKey.productMerchant] as? String == "North Loom")
        #expect(plist[LinkFile.ProvenanceKey.productSKU] as? String == "NL-COAT-42")
        #expect(plist[LinkFile.ProvenanceKey.productAvailability] as? String == "In stock")

        // 2. PNG embeds Record inside iTXt and recovers ProductSnapshot after xattrs are stripped.
        let imageItem = try temporary.store.save(
            Capture(
                content: .image(Self.minimalPNG, typeIdentifier: "public.png"),
                sourceURL: URL(string: "https://cdn.shop.example/coat.png"),
                title: "Coat Photo",
                pageURL: URL(string: "https://shop.example/products/wool-coat?variant=42"),
                product: product
            ),
            reaction: like,
            method: .browserExtension,
            date: date.addingTimeInterval(30)
        )
        let pngURL = temporary.store.fileURL(of: imageItem)
        try Self.stripAllExtendedAttributes(at: weblocURL)
        try Self.stripAllExtendedAttributes(at: pngURL)

        let recoveredStore = ItemStore(rootDirectory: temporary.store.rootDirectory)
        let recoveredItems = try recoveredStore.items()
        let recoveredLink = try #require(recoveredItems.first(where: { $0.id == linkItem.id }))
        let recoveredImage = try #require(recoveredItems.first(where: { $0.id == imageItem.id }))
        #expect(recoveredLink.provenance.product == product)
        #expect(recoveredImage.provenance.product == product)

        // 3. StoreCatalogCache schema v2 round-trips provenance.product on cold reload.
        let cacheFile = temporary.directory.appending(path: "catalog-v2.cache")
        let cachedWriter = ItemStore(rootDirectory: temporary.store.rootDirectory, catalogCacheFile: cacheFile)
        let expectedSnapshot = cachedWriter.snapshot(preparing: false)
        cachedWriter.snapshotCache.flushPersistence()
        let cachedReader = ItemStore(rootDirectory: temporary.store.rootDirectory, catalogCacheFile: cacheFile)
        let reloadedSnapshot = cachedReader.snapshot(preparing: false)
        #expect(reloadedSnapshot == expectedSnapshot)
        #expect(reloadedSnapshot.items.first(where: { $0.id == linkItem.id })?.provenance.product == product)
        #expect(reloadedSnapshot.items.first(where: { $0.id == imageItem.id })?.provenance.product == product)

        // 4. ItemDescription exposes product and QueryService matches MatchField.product + snippet.
        let described = ItemDescription(item: recoveredLink, reaction: like, store: recoveredStore, fileSize: nil)
        #expect(described.product == product)

        let results = QueryService(store: recoveredStore).execute(
            ItemQuery(words: ["NL-COAT-42"]),
            in: reloadedSnapshot,
            ranking: .relevance
        )
        #expect(results.totalCount == 2)
        let firstMatch = try #require(results.matches.first)
        #expect(firstMatch.matchedFields.contains(.product))
        #expect(firstMatch.snippets[.product]?.contains("NL-COAT-42") == true)

        // 5. `.shareSheet` method persists across `.webloc` + cache v2 and labels origin as "Share Sheet".
        let shareURL = try #require(URL(string: "https://www.etsy.com/listing/987654321"))
        let shareSaved = try temporary.store.save(
            Capture(content: .link(shareURL), title: "Desk Shelf", product: product),
            reaction: like,
            method: .shareSheet,
            date: date.addingTimeInterval(60)
        )
        #expect(shareSaved.provenance.method == .shareSheet)
        #expect(shareSaved.sourceApplicationLabel == "Share Sheet")
        try Self.stripAllExtendedAttributes(at: temporary.store.fileURL(of: shareSaved))
        let reloadedShare = try #require(try ItemStore(rootDirectory: temporary.store.rootDirectory).items().first(where: { $0.id == shareSaved.id }))
        #expect(reloadedShare.provenance.method == .shareSheet)
        #expect(reloadedShare.sourceApplicationLabel == "Share Sheet")
        #expect(reloadedShare.provenance.product == product)
    }
}
