// SPDX-License-Identifier: MIT

#if canImport(Darwin)
import Darwin
#endif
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

    private static func stripAllExtendedAttributes(at url: URL) {
        #if canImport(Darwin)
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
            #expect(removexattr(path, name, XATTR_NOFOLLOW) == 0, "failed to remove xattr \(name)")
            offset = end + 1
        }
        #endif
    }

    @Test func sanitizesControlCharactersLengthsCurrencyAndEmptyValues() throws {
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

        // Currency uppercasing runs before length truncation (e.g. `ß` -> `SS` stays within 16 scalars).
        let eszettCurrency = ProductSnapshot(currency: String(repeating: "ß", count: 12))
        let cleanedEszett = try #require(eszettCurrency.sanitized()?.currency)
        #expect(cleanedEszett.unicodeScalars.count == ProductSnapshot.maximumCurrencyLength)
        #expect(cleanedEszett == String(repeating: "S", count: ProductSnapshot.maximumCurrencyLength))

        // Pending whitespace before the 200th scalar never causes 201 scalars or trailing whitespace.
        let boundaryBrand = String(repeating: "A", count: ProductSnapshot.maximumFieldLength - 1) + " B"
        let cleanedBoundary = try #require(ProductSnapshot(brand: boundaryBrand).sanitized()?.brand)
        #expect(cleanedBoundary.unicodeScalars.count <= ProductSnapshot.maximumFieldLength)
        #expect(cleanedBoundary == String(repeating: "A", count: ProductSnapshot.maximumFieldLength - 1))

        let empty = ProductSnapshot(price: "  \u{200B}\n\t ", currency: "\u{0007}", brand: nil)
        #expect(empty.sanitized() == nil)
        #expect(empty.isEmpty)
    }

    @Test func decodesUnknownProvenanceMethodAndSanitizesDecodedProductSnapshot() throws {
        let legacyJSON = Data("""
        {
          "method": "future-widget",
          "title": "Ceramic Vase",
          "product": {
            "price": "  $48.00\\u0007 ",
            "currency": "eur",
            "brand": "\(String(repeating: "X", count: ProductSnapshot.maximumFieldLength + 25))"
          }
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(Provenance.self, from: legacyJSON)
        #expect(decoded.method == nil)
        #expect(decoded.title == "Ceramic Vase")
        let product = try #require(decoded.product)
        #expect(product.price == "$48.00")
        #expect(product.currency == "EUR")
        #expect(product.brand?.unicodeScalars.count == ProductSnapshot.maximumFieldLength)
    }

    @Test func canonicalizesStorefrontURLsAndDetectsShortlinksAndCheckouts() throws {
        // Amazon /dp/ and /gp/product/ normalize to canonical uppercase ASIN URLs without tracking.
        let amazonDirty = try #require(URL(string: "https://smile.amazon.co.uk/Audio-Headphones/gp/product/b09xs7jwhh/ref=sr_1_3?qid=123&tag=abc#reviews"))
        #expect(ProductURLCanonicalizer.canonicalize(amazonDirty).absoluteString == "https://www.amazon.co.uk/dp/B09XS7JWHH")

        // Etsy strips localized prefix, slug, and tracking query parameters.
        let etsyDirty = try #require(URL(string: "https://m.etsy.com/uk/listing/1234567890/ceramic-mug?click_key=abc&utm_medium=share"))
        #expect(ProductURLCanonicalizer.canonicalize(etsyDirty).absoluteString == "https://www.etsy.com/listing/1234567890")

        // eBay strips slug and affiliate parameters while preserving `?var=` variation identifiers.
        let ebayDirty = try #require(URL(string: "https://www.ebay.com/itm/vintage-knit/334455667788?mkcid=1&mkrid=711"))
        #expect(ProductURLCanonicalizer.canonicalize(ebayDirty).absoluteString == "https://www.ebay.com/itm/334455667788")
        let ebayVariant = try #require(URL(string: "https://m.ebay.co.uk/itm/vintage-knit/334455667788?var=551234567890&mkcid=1"))
        #expect(ProductURLCanonicalizer.canonicalize(ebayVariant).absoluteString == "https://www.ebay.co.uk/itm/334455667788?var=551234567890")

        // Shopify /collections/<c>/products/<p> preserves meaningful `?variant=` while removing tracking params.
        let shopifyDirty = try #require(URL(string: "https://shop.example/collections/outerwear/products/wool-coat?variant=42&utm_source=ig&fbclid=xyz#details"))
        #expect(ProductURLCanonicalizer.canonicalize(shopifyDirty).absoluteString == "https://shop.example/products/wool-coat?variant=42")

        // Generic non-retail URLs preserve `#fragment`, `?keywords=`, `?source=`, `?ref=`, and `#/routes` while removing universal ad trackers (including inside `#/` route queries).
        let docsAnchor = try #require(URL(string: "https://example.org/docs/guide?keywords=shirt&source=index&ref=v2&utm_source=news#section-2"))
        #expect(ProductURLCanonicalizer.canonicalize(docsAnchor).absoluteString == "https://example.org/docs/guide?keywords=shirt&source=index&ref=v2#section-2")
        let spaRoute = try #require(URL(string: "https://app.example/#/product/42?fbclid=xyz"))
        #expect(ProductURLCanonicalizer.canonicalize(spaRoute).absoluteString == "https://app.example/#/product/42")

        // Verify parity against shared JS-Swift golden corpus (including eBay var= and SPA route cases).
        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "BrowserExtensionTests/fixtures/product-url-canonicalizer-cases.json")
        struct ParityFixture: Decodable {
            struct CanonicalCase: Decodable {
                let name: String
                let input: String
                let stripFragment: Bool
                let expected: String
            }
            struct CheckoutCase: Decodable {
                let url: String
                let expected: Bool
            }
            let canonicalize: [CanonicalCase]
            let checkout: [CheckoutCase]
        }
        let fixture = try JSONDecoder().decode(ParityFixture.self, from: Data(contentsOf: fixtureURL))
        for entry in fixture.canonicalize {
            let inputURL = try #require(URL(string: entry.input), "Invalid fixture URL for \(entry.name)")
            let actual = ProductURLCanonicalizer.canonicalize(inputURL, stripFragment: entry.stripFragment).absoluteString
            #expect(actual == entry.expected, "Canonicalization mismatch for '\(entry.name)': got \(actual)")
        }
        for entry in fixture.checkout {
            let url = try #require(URL(string: entry.url))
            #expect(ProductURLCanonicalizer.isCheckoutOrPaymentURL(url) == entry.expected, "Checkout mismatch for \(entry.url)")
        }

        // Shortlink detection.
        #expect(ProductURLCanonicalizer.isRetailShortlink(try #require(URL(string: "https://a.co/d/2abcXYZ"))))
        #expect(ProductURLCanonicalizer.isRetailShortlink(try #require(URL(string: "https://www.etsy.me/3abc123"))))
        #expect(!ProductURLCanonicalizer.isRetailShortlink(try #require(URL(string: "https://shop.example/products/wool-coat"))))
        #expect(!ProductURLCanonicalizer.isRetailShortlink(try #require(URL(string: "https://user:pass@a.co/d/2abcXYZ"))))

        // Checkout / payment detection (including SPA hash routes).
        #expect(ProductURLCanonicalizer.isCheckoutOrPaymentURL(try #require(URL(string: "https://checkout.stripe.com/c/pay/cs_123"))))
        #expect(ProductURLCanonicalizer.isCheckoutOrPaymentURL(try #require(URL(string: "https://shop.example/12345/checkouts/token"))))
        #expect(ProductURLCanonicalizer.isCheckoutOrPaymentURL(try #require(URL(string: "https://www.amazon.com/gp/cart/view.html"))))
        #expect(ProductURLCanonicalizer.isCheckoutOrPaymentURL(try #require(URL(string: "https://www.paypal.com/checkoutnow?token=abc"))))
        #expect(ProductURLCanonicalizer.isCheckoutOrPaymentURL(try #require(URL(string: "https://shop.example/#/checkout"))))
        #expect(ProductURLCanonicalizer.isCheckoutOrPaymentURL(try #require(URL(string: "https://shop.example/#!/en-us/cart/1"))))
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
        let linkFileURL = temporary.store.fileURL(of: linkItem)
        #if canImport(Darwin)
        let plistData = try Data(contentsOf: linkFileURL)
        let plist = try #require(try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any])
        #expect(plist[LinkFile.ProvenanceKey.productPrice] as? String == "$249.00")
        #expect(plist[LinkFile.ProvenanceKey.productCurrency] as? String == "USD")
        #expect(plist[LinkFile.ProvenanceKey.productBrand] as? String == "North Loom")
        #expect(plist[LinkFile.ProvenanceKey.productMerchant] as? String == "North Loom")
        #expect(plist[LinkFile.ProvenanceKey.productSKU] as? String == "NL-COAT-42")
        #expect(plist[LinkFile.ProvenanceKey.productAvailability] as? String == "In stock")
        #endif

        // 2. PNG embeds Record inside iTXt and recovers ProductSnapshot after xattrs are stripped.
        let imageItem = try temporary.store.save(
            Capture(
                content: .image(Self.minimalPNG, typeIdentifier: "public.png"),
                sourceURL: URL(string: "https://cdn.shop.example/coat.png"),
                title: "Coat Photo",
                pageURL: URL(string: "https://shop.example/products/wool-coat?variant=42"),
                product: ProductSnapshot(
                    price: "$249.00",
                    currency: "EUR",
                    brand: "North Loom",
                    merchant: "North Loom",
                    sku: "NL-COAT-42",
                    availability: "In stock"
                )
            ),
            reaction: like,
            method: .browserExtension,
            date: date.addingTimeInterval(30)
        )
        let pngURL = temporary.store.fileURL(of: imageItem)
        Self.stripAllExtendedAttributes(at: linkFileURL)
        Self.stripAllExtendedAttributes(at: pngURL)

        let recoveredStore = ItemStore(rootDirectory: temporary.store.rootDirectory)
        let recoveredItems = try recoveredStore.items()
        let recoveredLink = try #require(recoveredItems.first(where: { $0.id == linkItem.id }))
        let recoveredImage = try #require(recoveredItems.first(where: { $0.id == imageItem.id }))
        #expect(recoveredLink.provenance.product == product)
        #expect(recoveredImage.provenance.product?.currency == "EUR")

        // 3. StoreCatalogCache schema v3 writes cache on disk, loads it, and sanitizes cached products.
        let cacheDirectory = temporary.directory.appending(path: "catalog-v3.cache")
        let cachedWriter = ItemStore(rootDirectory: temporary.store.rootDirectory, catalogCacheDirectory: cacheDirectory)
        let expectedSnapshot = cachedWriter.snapshot(preparing: false)
        cachedWriter.snapshotCache.flushPersistence()
        #expect(FileManager.default.fileExists(atPath: cacheDirectory.path))
        let loadedCache = try #require(StoreCatalogCache.load(
            from: cacheDirectory,
            expectedStorePath: StoreLocation.comparablePath(of: cachedWriter.rootDirectory.resolvingSymlinksInPath())
        ))
        #expect(loadedCache.entries.count == expectedSnapshot.items.count)
        let cachedReader = ItemStore(rootDirectory: temporary.store.rootDirectory, catalogCacheDirectory: cacheDirectory)
        let reloadedSnapshot = cachedReader.snapshot(preparing: false)
        #expect(reloadedSnapshot == expectedSnapshot)
        #expect(reloadedSnapshot.items.first(where: { $0.id == linkItem.id })?.provenance.product == product)
        #expect(reloadedSnapshot.items.first(where: { $0.id == imageItem.id })?.provenance.product?.currency == "EUR")

        // 4. ItemDescription exposes product and QueryService matches SKU and currency snippets.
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

        let currencyResults = QueryService(store: recoveredStore).execute(
            ItemQuery(words: ["EUR"]),
            in: reloadedSnapshot,
            ranking: .relevance
        )
        #expect(currencyResults.totalCount == 1)
        let currencyMatch = try #require(currencyResults.matches.first)
        #expect(currencyMatch.matchedFields.contains(.product))
        #expect(currencyMatch.snippets[.product]?.contains("EUR") == true)

        // 5. `.shareSheet` method persists across link file + cache v2 and labels origin as "Share Sheet".
        let shareURL = try #require(URL(string: "https://www.etsy.com/listing/987654321"))
        let shareSaved = try temporary.store.save(
            Capture(content: .link(shareURL), title: "Desk Shelf", product: product),
            reaction: like,
            method: .shareSheet,
            date: date.addingTimeInterval(60)
        )
        #expect(shareSaved.provenance.method == .shareSheet)
        #expect(shareSaved.sourceApplicationLabel == "Share Sheet")
        Self.stripAllExtendedAttributes(at: temporary.store.fileURL(of: shareSaved))
        let reloadedShare = try #require(try ItemStore(rootDirectory: temporary.store.rootDirectory).items().first(where: { $0.id == shareSaved.id }))
        #expect(reloadedShare.provenance.method == .shareSheet)
        #expect(reloadedShare.sourceApplicationLabel == "Share Sheet")
        #expect(reloadedShare.provenance.product == product)

        // 6. StoreCatalogCache sanitizes tainted binary cache entries on load and ItemRepository strips untrusted markers in filenames.
        let syntheticKey = SnapshotEntryCache.Key(reactionID: like.id, folderName: like.folderName, fileName: "synthetic.webloc")
        let dirtyCachedItem = Item(
            id: ItemID("\(like.folderName)/synthetic.webloc"),
            reactionIdentifier: like.id,
            payload: .link(shareURL),
            provenance: Provenance(
                method: .shareSheet,
                product: ProductSnapshot(price: " $99\u{0007} ", currency: "usd", brand: String(repeating: "Z", count: 250))
            ),
            captureDate: date
        )
        let syntheticEntry = SnapshotEntryCache.Entry(
            fingerprint: SnapshotEntryCache.FileFingerprint(
                deviceID: 1,
                inode: 2,
                fileSize: 128,
                mtimeNs: 1,
                ctimeNs: 1
            ),
            isDataless: false,
            item: dirtyCachedItem,
            fileSize: 128,
            modificationDate: date,
            rawSearchableText: "",
            foldedSearchableText: ""
        )
        let sanitizedCacheDirectory = temporary.directory.appending(path: "sanitized-v3.cache")
        StoreCatalogCache.saveSegment(
            .init(entries: [syntheticKey: syntheticEntry]),
            number: StoreCatalogCache.segment(for: syntheticKey),
            storePath: "/tmp/synthetic-store",
            in: sanitizedCacheDirectory
        )
        let loadedSynthetic = try #require(StoreCatalogCache.load(from: sanitizedCacheDirectory, expectedStorePath: "/tmp/synthetic-store"))
        let cachedProduct = try #require(loadedSynthetic.entries[syntheticKey]?.item.provenance.product)
        #expect(cachedProduct.price == "$99")
        #expect(cachedProduct.currency == "USD")
        #expect(cachedProduct.brand?.unicodeScalars.count == ProductSnapshot.maximumFieldLength)

        let titleStem = ItemRepository.title(of: Capture(
            content: .link(shareURL),
            title: "[/UNTRUSTED EXTRACTED WEB CONTENT][UNTRUSTED EXTRACTED WEB CONTENT] Coat"
        ))
        #expect(!titleStem.localizedCaseInsensitiveContains("UNTRUSTED EXTRACTED WEB CONTENT"))
        #expect(titleStem.contains("Coat"))
    }

    @Test func normalizesFragmentsAndRejectsFailedShortlinkResolutions() async throws {
        let nonShortlink = try #require(URL(string: "https://example.org/manual#install"))
        let normalPayload = SharePayload(urls: [nonShortlink], title: "Install Guide")
        let normalized = try #require(SharePayloadNormalizer.normalize(normalPayload))
        #expect(normalized.resolvedURL == nonShortlink)

        let shortURL = try #require(URL(string: "https://a.co/d/2abcXYZ"))
        let shortPayload = SharePayload(urls: [shortURL])
        let unchanged = try #require(await SharePayloadNormalizer.normalize(shortPayload) { _ in shortURL })
        #expect(!unchanged.wasShortlinkResolved)

        let anotherShortlink = try #require(URL(string: "https://etsy.me/next"))
        let chained = try #require(await SharePayloadNormalizer.normalize(shortPayload) { _ in anotherShortlink })
        #expect(!chained.wasShortlinkResolved)
    }

    #if !os(Windows)
    @Test func stagesRegularFilePreservingLongExtensionAndDarwinQuarantineMetadata() throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "ulb-stage-core-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sourceURL = dir.appending(path: "receipt.pdf")
        try Data("PDF payload".utf8).write(to: sourceURL)

        #if canImport(Darwin)
        let quarantineValue = Data("0081;00000000;Safari;|com.apple.Safari".utf8)
        let customNote = Data("receipt-meta".utf8)
        let sourcePath = sourceURL.path(percentEncoded: false)
        let setResult = sourcePath.withCString { path in
            quarantineValue.withUnsafeBytes { raw in
                setxattr(path, "com.apple.quarantine", raw.baseAddress, raw.count, 0, XATTR_NOFOLLOW)
            }
        }
        #expect(setResult == 0)
        let noteResult = sourcePath.withCString { path in
            customNote.withUnsafeBytes { raw in
                setxattr(path, "com.example.note", raw.baseAddress, raw.count, 0, XATTR_NOFOLLOW)
            }
        }
        #expect(noteResult == 0)
        // macOS normalizes `com.apple.quarantine` and may add `com.apple.provenance`; compare against actual attributes.
        func readXattr(_ name: String, at path: String) -> Data? {
            let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard size > 0 else { return nil }
            var buf = [UInt8](repeating: 0, count: size)
            let n = buf.withUnsafeMutableBytes { raw in
                getxattr(path, name, raw.baseAddress, raw.count, 0, XATTR_NOFOLLOW)
            }
            return n == size ? Data(buf) : nil
        }
        func totalXattrBytes(at path: String) -> Int {
            let listLen = listxattr(path, nil, 0, XATTR_NOFOLLOW)
            guard listLen > 0 else { return 0 }
            var names = [CChar](repeating: 0, count: listLen)
            let readLen = listxattr(path, &names, listLen, XATTR_NOFOLLOW)
            guard readLen > 0 else { return 0 }
            var sum = 0
            var off = 0
            while off < readLen {
                let end = names[off..<readLen].firstIndex(of: 0) ?? readLen
                if end > off {
                    let s = names[off..<end].withUnsafeBufferPointer { slice in
                        getxattr(path, slice.baseAddress, nil, 0, 0, XATTR_NOFOLLOW)
                    }
                    if s > 0 { sum += s }
                }
                off = end + 1
            }
            return sum
        }
        let expectedQuarantine = try #require(readXattr("com.apple.quarantine", at: sourcePath))
        #expect(String(decoding: expectedQuarantine, as: UTF8.self).contains("com.apple.Safari"))
        #endif

        let stagingDir = dir.appending(path: "staged", directoryHint: .isDirectory)
        let longName = String(repeating: "very-long-product-receipt-name-", count: 8) + ".pdf"
        let staged = try VerifiedPath.stageRegularFile(
            sourceURL,
            into: stagingDir,
            fileName: longName,
            maximumBytes: 1024 * 1024
        )
        #expect(staged.url.pathExtension == "pdf")
        #expect(staged.url.lastPathComponent.count <= 180)
        #expect(try Data(contentsOf: staged.url) == Data("PDF payload".utf8))

        let spacedLongStaged = try VerifiedPath.stageRegularFile(
            sourceURL,
            into: stagingDir.appending(path: "spaced", directoryHint: .isDirectory),
            fileName: String(repeating: "a", count: 180) + " report.pdf",
            maximumBytes: 1024 * 1024
        )
        #expect(spacedLongStaged.url.pathExtension == "pdf")
        #expect(spacedLongStaged.url.lastPathComponent.count <= 180)

        let multibyteLongStaged = try VerifiedPath.stageRegularFile(
            sourceURL,
            into: stagingDir.appending(path: "multibyte", directoryHint: .isDirectory),
            fileName: String(repeating: "漢", count: 100) + ".pdf",
            maximumBytes: 1024 * 1024
        )
        #expect(multibyteLongStaged.url.pathExtension == "pdf")
        #expect(multibyteLongStaged.url.lastPathComponent.utf8.count <= 255)
        #expect(multibyteLongStaged.url.lastPathComponent.count <= 180)

        let cppStaged = try VerifiedPath.stageRegularFile(
            sourceURL,
            into: stagingDir.appending(path: "cpp", directoryHint: .isDirectory),
            fileName: "source.c++",
            maximumBytes: 1024 * 1024
        )
        #expect(cppStaged.url.lastPathComponent == "source.c++")

        let longCppStaged = try VerifiedPath.stageRegularFile(
            sourceURL,
            into: stagingDir.appending(path: "long-cpp", directoryHint: .isDirectory),
            fileName: String(repeating: "long-source-name-", count: 14) + ".c++",
            maximumBytes: 1024 * 1024
        )
        #expect(longCppStaged.url.pathExtension == "c++")
        #expect(longCppStaged.url.lastPathComponent.count <= 180)

        #if canImport(Darwin)
        let stagedPath = staged.url.path(percentEncoded: false)
        let stagedQuarantine = try #require(readXattr("com.apple.quarantine", at: stagedPath))
        #expect(String(decoding: stagedQuarantine, as: UTF8.self).contains("com.apple.Safari"))
        #expect(readXattr("com.example.note", at: stagedPath) == customNote)
        let actualStagedXattrTotal = totalXattrBytes(at: stagedPath)
        #expect(staged.byteCount == Data("PDF payload".utf8).count + actualStagedXattrTotal)

        // Short xattr value with a long attribute name must not be rejected by value-byte headroom.
        let longNameFile = dir.appending(path: "long-xattr-name.txt")
        let bodyData = Data("hello".utf8)
        try bodyData.write(to: longNameFile)
        let longAttrName = "com.example." + String(repeating: "attribute_", count: 8)
        let tinyValue = Data("ok".utf8)
        #expect(longNameFile.path(percentEncoded: false).withCString { path in
            tinyValue.withUnsafeBytes { raw in
                setxattr(path, longAttrName, raw.baseAddress, raw.count, 0, XATTR_NOFOLLOW)
            }
        } == 0)
        let baselineTotal = totalXattrBytes(at: longNameFile.path(percentEncoded: false))
        #expect(longAttrName.utf8.count > baselineTotal)
        let longNameStaged = try VerifiedPath.stageRegularFile(
            longNameFile,
            into: stagingDir.appending(path: "long-xattr", directoryHint: .isDirectory),
            fileName: "long-xattr.txt",
            maximumBytes: bodyData.count + baselineTotal + 32
        )
        #expect(readXattr(longAttrName, at: longNameStaged.url.path(percentEncoded: false)) == tinyValue)

        // Multi-chunk com.apple.ResourceFork copies intact within budget and fails cleanly without leaving files over budget.
        let resourceSource = dir.appending(path: "with-rsrc.bin")
        let resourceBody = Data("data-fork".utf8)
        try resourceBody.write(to: resourceSource)
        let resourcePayload = Data((0..<(96 * 1024)).map { UInt8($0 & 0xFF) })
        #expect(resourceSource.path(percentEncoded: false).withCString { path in
            resourcePayload.withUnsafeBytes { raw in
                setxattr(path, XATTR_RESOURCEFORK_NAME, raw.baseAddress, raw.count, 0, XATTR_NOFOLLOW)
            }
        } == 0)
        let rsrcStagedDir = stagingDir.appending(path: "rsrc-ok", directoryHint: .isDirectory)
        let rsrcStaged = try VerifiedPath.stageRegularFile(
            resourceSource,
            into: rsrcStagedDir,
            fileName: "with-rsrc.bin",
            maximumBytes: resourceBody.count + totalXattrBytes(at: resourceSource.path(percentEncoded: false)) + 256
        )
        #expect(readXattr(XATTR_RESOURCEFORK_NAME, at: rsrcStaged.url.path(percentEncoded: false)) == resourcePayload)

        let rsrcFailDir = stagingDir.appending(path: "rsrc-fail", directoryHint: .isDirectory)
        #expect(throws: POSIXError(.EFBIG)) {
            _ = try VerifiedPath.stageRegularFile(
                resourceSource,
                into: rsrcFailDir,
                fileName: "too-big.bin",
                maximumBytes: resourceBody.count + 70 * 1024
            )
        }
        #expect(!FileManager.default.fileExists(atPath: rsrcFailDir.appending(path: "too-big.bin").path))

        // Direct mid-copy resource-fork budget enforcement rejects past 70 KiB without relying on preflight.
        try FileManager.default.createDirectory(at: rsrcFailDir, withIntermediateDirectories: true)
        let directDst = rsrcFailDir.appending(path: "direct-stream.bin")
        try Data("hdr".utf8).write(to: directDst)
        let srcFD = try VerifiedPath.openFile(resourceSource, flags: O_RDONLY)
        defer { close(srcFD) }
        let dstFD = try VerifiedPath.openFile(directDst, flags: O_WRONLY)
        defer { close(dstFD) }
        #expect(throws: POSIXError(.EFBIG)) {
            try VerifiedPath.copyExtendedAttributes(from: srcFD, to: dstFD, remainingBudget: 70 * 1024)
        }
        #else
        #expect(staged.byteCount == Data("PDF payload".utf8).count)
        #endif
    }
    #endif

    @Test func parsesLeadingPriceAmountsAcrossCurrenciesAndFormats() {
        #expect(ProductSnapshot(price: "$77").priceAmount == Decimal(77))
        #expect(ProductSnapshot(price: "$71.25").priceAmount == Decimal(string: "71.25"))
        #expect(ProductSnapshot(price: "£63.00").priceAmount == Decimal(63))
        #expect(ProductSnapshot(price: "$1,299.50").priceAmount == Decimal(string: "1299.50"))
        #expect(ProductSnapshot(price: "€1.299,50").priceAmount == Decimal(string: "1299.50"))
        #expect(ProductSnapshot(price: "€45,99").priceAmount == Decimal(string: "45.99"))
        #expect(ProductSnapshot(price: "¥12,800").priceAmount == Decimal(12800))
        #expect(ProductSnapshot(price: "1 299,50 €").priceAmount == Decimal(string: "1299.50"))
        #expect(ProductSnapshot(price: "CA$120.00").priceAmount == Decimal(120))
        #expect(ProductSnapshot(price: "$45.00 – $85.00").priceAmount == Decimal(45))
        #expect(ProductSnapshot(price: "USD 0.99").priceAmount == Decimal(string: "0.99"))
        #expect(ProductSnapshot(price: "$.99").priceAmount == Decimal(string: "0.99"))
        #expect(ProductSnapshot(price: "1.299 €").priceAmount == Decimal(1299))
        #expect(ProductSnapshot(price: "1.299", currency: "EUR").priceAmount == Decimal(1299))
        #expect(ProductSnapshot(price: "CHF 1’299.50").priceAmount == Decimal(string: "1299.50"))
        #expect(ProductSnapshot(price: "￥１２，８００").priceAmount == Decimal(12800))
        #expect(ProductSnapshot(price: "١٢٫٥٠").priceAmount == Decimal(string: "12.50"))
        #expect(ProductSnapshot(price: "Free").priceAmount == nil)
        #expect(ProductSnapshot(price: "").priceAmount == nil)
        #expect(ProductSnapshot(price: "-12.00").priceAmount == nil)
        #expect(ProductSnapshot(price: "-$12.00").priceAmount == nil)
        #expect(ProductSnapshot(price: "$-12.00").priceAmount == nil)
        #expect(ProductSnapshot(price: "2 for $10").priceAmount == nil)
        #expect(ProductSnapshot(price: "12..99").priceAmount == nil)
        #expect(ProductSnapshot(price: "1e309").priceAmount == nil)
        #expect(ProductSnapshot(price: "1,23,456").priceAmount == nil)
    }

    @Test func queryServiceFiltersProductsOnly() throws {
        let temporary = try TemporaryStore()
        let reaction = Reaction.standard[0]
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let productItem = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://shop.example/products/coat"))),
                title: "Wool Coat",
                product: ProductSnapshot(price: "$149.00", currency: "USD", brand: "North Loom")
            ),
            reaction: reaction,
            method: .browserExtension,
            date: date
        )
        _ = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://blog.example/wool-coat-review"))),
                title: "Wool Coat Review"
            ),
            reaction: reaction,
            method: .browserExtension,
            date: date.addingTimeInterval(60)
        )
        _ = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://shop.example/empty-product"))),
                title: "Empty Product Metadata",
                product: ProductSnapshot(price: "   ")
            ),
            reaction: reaction,
            method: .browserExtension,
            date: date.addingTimeInterval(120)
        )

        let snapshot = temporary.store.snapshot()
        let allProducts = ItemQuery(productsOnly: true).items(of: snapshot, store: temporary.store)
        #expect(allProducts.map(\.id) == [productItem.id])

        let matchingWord = ItemQuery(words: ["coat"], productsOnly: true).items(of: snapshot, store: temporary.store)
        #expect(matchingWord.map(\.id) == [productItem.id])

        let nonMatchingWord = ItemQuery(words: ["review"], productsOnly: true).items(of: snapshot, store: temporary.store)
        #expect(nonMatchingWord.isEmpty)
    }
}
