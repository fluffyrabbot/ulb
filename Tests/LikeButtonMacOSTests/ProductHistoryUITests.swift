// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import LikeButtonCore
@testable import LikeButtonMacOS
import Testing

@MainActor
@Suite struct ProductHistoryUITests {
    private let reactions = Reaction.standard
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func itemFormatterFormatsProductBadgesMetadataStripAndDetailLines() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        calendar.locale = Locale(identifier: "en_US")
        let formatter = ItemFormatter()

        let fullProduct = ProductSnapshot(
            price: "$249.00",
            currency: "USD",
            brand: "North Loom",
            merchant: "North Loom Store",
            sku: "NL-COAT-42",
            availability: "In stock"
        )
        let productItem = Item(
            id: "like/coat.png",
            reactionIdentifier: "like",
            payload: .image(fileName: "coat.png"),
            provenance: Provenance(
                method: .browserExtension,
                sourceURL: URL(string: "https://cdn.shop.example/coat.png"),
                title: "Merino Wool Coat — $249.00",
                pageURL: URL(string: "https://shop.example/products/wool-coat?variant=42"),
                product: fullProduct
            ),
            captureDate: start
        )

        #expect(ItemFormatter.productPriceBadge(of: productItem) == "$249.00")
        #expect(ItemFormatter.productSubtitle(of: productItem) == "North Loom · In stock")
        #expect(ItemFormatter.productListBadge(of: productItem) == "$249.00")
        #expect(ItemFormatter.productMetadataItems(of: productItem) == [
            ItemFormatter.ProductMetadataField(id: "price", label: "Price", value: "$249.00"),
            ItemFormatter.ProductMetadataField(id: "currency", label: "Currency", value: "USD"),
            ItemFormatter.ProductMetadataField(id: "brand", label: "Brand", value: "North Loom"),
            ItemFormatter.ProductMetadataField(id: "merchant", label: "Store", value: "North Loom Store"),
            ItemFormatter.ProductMetadataField(id: "availability", label: "Availability", value: "In stock"),
            ItemFormatter.ProductMetadataField(id: "sku", label: "SKU", value: "NL-COAT-42"),
        ])

        // Avoids repeating the price in `productDetailText` when the title already includes it.
        #expect(ItemFormatter.productDetailText(of: productItem, excludingTitle: "Merino Wool Coat — $249.00") == "North Loom · In stock · NL-COAT-42")
        #expect(ItemFormatter.productDetailText(of: productItem, excludingTitle: "Merino Wool Coat") == "$249.00 · North Loom · In stock · NL-COAT-42")

        let details = formatter.details(
            of: productItem,
            resolvedTitle: nil,
            reactionTitle: reactions[0].title,
            now: start.addingTimeInterval(3600),
            calendar: calendar
        ).replacingOccurrences(of: "\u{202F}", with: " ")
        #expect(details == "Merino Wool Coat — $249.00 · North Loom · In stock · NL-COAT-42 · Like · shop.example · Today, 8:00 AM")

        // Deduplicates Store when brand and merchant match case-insensitively.
        let sameMerchantItem = Item(
            id: "like/mug.webloc",
            reactionIdentifier: "like",
            payload: .link(URL(string: "https://shop.example/products/mug")!),
            provenance: Provenance(
                method: .shareSheet,
                product: ProductSnapshot(brand: "Etsy", merchant: "etsy", availability: "Low stock")
            ),
            captureDate: start
        )
        #expect(ItemFormatter.productPriceBadge(of: sameMerchantItem) == nil)
        #expect(ItemFormatter.productListBadge(of: sameMerchantItem) == "Low stock")
        #expect(ItemFormatter.productMetadataItems(of: sameMerchantItem) == [
            ItemFormatter.ProductMetadataField(id: "brand", label: "Brand", value: "Etsy"),
            ItemFormatter.ProductMetadataField(id: "availability", label: "Availability", value: "Low stock"),
        ])

        // Plain item without ProductSnapshot keeps details unchanged.
        let plainItem = Item(
            id: "like/note.txt",
            reactionIdentifier: "like",
            payload: .text("plain note"),
            provenance: Provenance(method: .clipboard),
            captureDate: start
        )
        #expect(ItemFormatter.productPriceBadge(of: plainItem) == nil)
        #expect(ItemFormatter.productSubtitle(of: plainItem) == nil)
        #expect(ItemFormatter.productListBadge(of: plainItem) == nil)
        #expect(ItemFormatter.productMetadataItems(of: plainItem).isEmpty)
        let plainDetails = formatter.details(
            of: plainItem,
            resolvedTitle: nil,
            reactionTitle: reactions[0].title,
            now: start.addingTimeInterval(3600),
            calendar: calendar
        ).replacingOccurrences(of: "\u{202F}", with: " ")
        #expect(plainDetails == "note · Like · Clipboard · Today, 8:00 AM")
    }

    @Test func reviewShowsNormalizedCurrencyWithoutAPrice() {
        let item = Item(
            id: "like/note.txt",
            reactionIdentifier: "like",
            payload: .text("Saved product"),
            provenance: Provenance(method: .browserExtension, product: ProductSnapshot(currency: " eur ")),
            captureDate: start
        )

        #expect(ItemFormatter.productMetadataItems(of: item) == [
            ItemFormatter.ProductMetadataField(id: "currency", label: "Currency", value: "EUR"),
        ])
    }

    @Test func historySearchesAndRendersProductItemsAcrossGridListAndReview() async throws {
        let temporary = try TemporaryStore()
        let product = ProductSnapshot(
            price: "$249.00",
            currency: "USD",
            brand: "North Loom",
            merchant: "North Loom Store",
            sku: "NL-COAT-42",
            availability: "In stock"
        )
        let photoURL = temporary.directory.appending(path: "coat.png")
        try imageData(.png).write(to: photoURL)

        let imageItem = try temporary.store.save(
            Capture(
                content: .file(photoURL),
                sourceURL: URL(string: "https://cdn.shop.example/coat.png"),
                title: "Merino Wool Coat",
                pageURL: URL(string: "https://shop.example/products/wool-coat?variant=42"),
                product: product
            ),
            reaction: reactions[0],
            method: .browserExtension,
            date: start
        )
        let linkItem = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://www.etsy.com/listing/987654321"))),
                title: "Walnut Standing Desk",
                product: ProductSnapshot(price: "$189.00", currency: "USD", brand: "Grovemade", merchant: "Etsy", sku: "GM-DESK-9")
            ),
            reaction: reactions[1],
            method: .shareSheet,
            date: start.addingTimeInterval(60)
        )
        _ = try temporary.store.save(
            Capture(content: .text("Unrelated reading note"), title: "Note"),
            reaction: reactions[2],
            method: .clipboard,
            date: start.addingTimeInterval(120)
        )

        let history = History(store: temporary.store)
        await history.waitUntilShown()
        _ = await history.thumbnails.thumbnail(of: temporary.store.fileURL(of: imageItem), side: ThumbnailView.side, scale: 2)

        // Searches match SKU, brand, merchant, price, and availability in Grid and List.
        for term in ["NL-COAT-42", "North Loom", "$249", "In stock"] {
            history.layout = .grid
            history.searchText = term
            await history.waitUntilShown()
            #expect(history.visibleItems.map(\.id) == [imageItem.id], "grid query: \(term)")
            history.layout = .list
            await history.waitUntilShown()
            #expect(history.visibleItems.map(\.id) == [imageItem.id], "list query: \(term)")
        }
        history.searchText = "Grovemade"
        await history.waitUntilShown()
        #expect(history.visibleItems.map(\.id) == [linkItem.id])
        history.searchText = ""
        await history.waitUntilShown()

        // Grid rendering: standard + narrow + dark appearance.
        history.layout = .grid
        await history.waitUntilShown()
        let gridBitmap = try await render(history, size: NSSize(width: 770, height: 520), named: "product-grid-wide")
        #expect(gridBitmap.pixelsWide > 0)
        let gridNarrowDark = try await render(
            history,
            size: NSSize(width: 430, height: 380),
            appearance: NSAppearance(named: .darkAqua),
            named: "product-grid-narrow-dark"
        )
        #expect(gridNarrowDark.pixelsWide > 0)

        // List rendering: wide + narrow.
        history.layout = .list
        await history.waitUntilShown()
        let listWide = try await render(history, size: NSSize(width: 900, height: 340), named: "product-list-wide")
        #expect(listWide.pixelsWide > 0)
        let listNarrow = try await render(history, size: NSSize(width: 430, height: 340), named: "product-list-narrow")
        #expect(listNarrow.pixelsWide > 0)

        // Long product badge in narrow list remains bounded without dropping item titles.
        let overlongBrand = String(repeating: "UltraLongBoutiqueBrandName ", count: 10).trimmingCharacters(in: .whitespaces)
        let boundedProduct = ProductSnapshot(brand: overlongBrand, availability: overlongBrand).sanitized()
        let crowdedItem = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://shop.example/products/bounded"))),
                title: "Visible Primary Item Title In Narrow Column",
                product: boundedProduct
            ),
            reaction: reactions[0],
            method: .shareSheet,
            date: start.addingTimeInterval(180)
        )
        history.reload()
        await history.waitUntilShown()
        #expect((ItemFormatter.productListBadge(of: crowdedItem)?.count ?? 0) <= ProductSnapshot.maximumFieldLength)
        history.layout = .list
        await history.waitUntilShown()
        let crowdedNarrow = try await render(history, size: NSSize(width: 320, height: 340), named: "product-list-crowded-320")
        #expect(crowdedNarrow.pixelsWide > 0)

        // Differential 320px render verifies pixels specifically within the leading title column differ cleanly.
        func leadingTitlePixels(title: String, named: String) async throws -> Data {
            let temp = try TemporaryStore()
            _ = try temp.store.save(
                Capture(
                    content: .link(try #require(URL(string: "https://shop.example/products/differential"))),
                    title: title,
                    product: boundedProduct
                ),
                reaction: reactions[0],
                method: .shareSheet,
                date: start
            )
            let isolatedHistory = History(store: temp.store)
            isolatedHistory.layout = .list
            let bitmap = try await render(isolatedHistory, size: NSSize(width: 320, height: 340), named: named)
            let cgImage = try #require(bitmap.cgImage)
            let scale = max(1, Int((Double(cgImage.width) / 320.0).rounded()))
            let cropRect = CGRect(
                x: 20 * scale,
                y: 0,
                width: 120 * scale,
                height: min(cgImage.height, 180 * scale)
            )
            let cropped = try #require(cgImage.cropping(to: cropRect))
            let bytesPerRow = cropped.width * 4
            var pixels = [UInt8](repeating: 0, count: bytesPerRow * cropped.height)
            try pixels.withUnsafeMutableBytes { rawBuffer in
                let context = try #require(CGContext(
                    data: rawBuffer.baseAddress,
                    width: cropped.width,
                    height: cropped.height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                context.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))
            }
            return Data(pixels)
        }
        let titleRegionA = try await leadingTitlePixels(title: "Alpha Coat Title", named: "product-list-diff-a")
        let titleRegionA2 = try await leadingTitlePixels(title: "Alpha Coat Title", named: "product-list-diff-a2")
        let titleRegionB = try await leadingTitlePixels(title: "Omega Lamp Title", named: "product-list-diff-b")
        #expect(titleRegionA == titleRegionA2)
        #expect(titleRegionA != titleRegionB)

        // Review rendering with product metadata strip (770x520 and narrow 430x380 with 9 reactions).
        history.layout = .grid
        await history.waitUntilShown()
        history.beginReview(at: imageItem)
        await history.waitUntilShown()
        let reviewBitmap = try await render(history, size: NSSize(width: 770, height: 520), named: "product-review-wide")
        #expect(reviewBitmap.pixelsWide > 0)

        for index in 0..<4 {
            _ = try temporary.store.addReaction(emoji: nil, title: "Extra \(index)", icon: Reaction.standard[0].icon)
        }
        history.reload()
        await history.waitUntilShown()
        #expect(history.reactions.count == 9)
        let reviewNarrow = try await render(history, size: NSSize(width: 430, height: 380), named: "product-review-narrow")
        #expect(reviewNarrow.pixelsWide > 0)
    }

    @Test func productsSectionAndPriceSortingOrderProductsDeterministically() async throws {
        let temporary = try TemporaryStore()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let reactions = Reaction.standard

        let midOlder = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://shop.example/products/scarf"))),
                title: "Cashmere Scarf",
                product: ProductSnapshot(price: "$75.00", currency: "USD", brand: "North Loom")
            ),
            reaction: reactions[0],
            method: .browserExtension,
            date: start
        )
        let cheap = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://shop.example/products/mug"))),
                title: "Ceramic Mug",
                product: ProductSnapshot(price: "€19,50", currency: "EUR", brand: "Kiln")
            ),
            reaction: reactions[1],
            method: .browserExtension,
            date: start.addingTimeInterval(60)
        )
        let midNewer = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://shop.example/products/hat"))),
                title: "Wool Hat",
                product: ProductSnapshot(price: "$75", currency: "USD", brand: "North Loom")
            ),
            reaction: reactions[0],
            method: .browserExtension,
            date: start.addingTimeInterval(120)
        )
        let unpricedProduct = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://www.amazon.com/dp/B09XS7JWHH"))),
                title: "Sony Headphones",
                product: ProductSnapshot(brand: "Sony", merchant: "amazon.com")
            ),
            reaction: reactions[0],
            method: .browserExtension,
            date: start.addingTimeInterval(180)
        )
        let expensive = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://shop.example/products/coat"))),
                title: "Tailored Coat",
                product: ProductSnapshot(price: "$1,250.00", currency: "USD", brand: "North Loom")
            ),
            reaction: reactions[0],
            method: .browserExtension,
            date: start.addingTimeInterval(240)
        )
        let nonProduct = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://blog.example/wool-notes"))),
                title: "Wool Notes"
            ),
            reaction: reactions[0],
            method: .browserExtension,
            date: start.addingTimeInterval(300)
        )

        let history = History(store: temporary.store)
        await history.waitUntilShown()
        #expect(history.count(in: .all) == 6)
        #expect(history.count(in: .products) == 5)

        history.section = .products
        await history.waitUntilShown()
        #expect(history.visibleItems.map(\.id) == [expensive.id, unpricedProduct.id, midNewer.id, cheap.id, midOlder.id])
        #expect(!history.visibleItems.contains { $0.id == nonProduct.id })

        // Search inside Products stays scoped to products.
        history.searchText = "Wool"
        await history.waitUntilShown()
        #expect(history.visibleItems.map(\.id) == [midNewer.id])
        history.searchText = ""
        await history.waitUntilShown()

        // List sort by Price: ascending first (equal prices stay newest-first, unpriced last).
        history.layout = .list
        await history.waitUntilShown()
        history.sort(by: .price)
        await history.waitUntilShown()
        #expect(history.sort == HistorySort(column: .price, isAscending: true))
        #expect(history.visibleItems.map(\.id) == [cheap.id, midNewer.id, midOlder.id, expensive.id, unpricedProduct.id])
        #expect(history.text(in: .price, of: cheap) == "€19,50")
        #expect(history.text(in: .price, of: unpricedProduct) == nil)

        // Second click sorts descending; unpriced items still stay last.
        history.sort(by: .price)
        await history.waitUntilShown()
        #expect(history.sort == HistorySort(column: .price, isAscending: false))
        #expect(history.visibleItems.map(\.id) == [expensive.id, midNewer.id, midOlder.id, cheap.id, unpricedProduct.id])

        // Empty notice for Products section.
        let notice = EmptySectionNotice(of: .products, reaction: { _ in nil })
        #expect(notice.title == "No products yet")
        #expect(notice.symbolName == "bag")

        // Sidebar Review disables for the active section when search filters it to zero items.
        #expect(HistorySidebar.canReview(.products, in: history))
        history.searchText = "NoMatchingProductQuery"
        await history.waitUntilShown()
        #expect(history.visibleItems.isEmpty)
        #expect(!HistorySidebar.canReview(.products, in: history))
        #expect(HistorySidebar.canReview(.all, in: history))
        history.searchText = ""
        await history.waitUntilShown()

        // Equal prices stay newest-first even under relevance-ranked search.
        let olderTitleMatch = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://shop.example/products/rain-coat"))),
                title: "Rain Coat — $99.00",
                product: ProductSnapshot(price: "$99.00", currency: "USD", brand: "Alpha")
            ),
            reaction: reactions[0],
            method: .browserExtension,
            date: start.addingTimeInterval(360)
        )
        let newerBrandMatch = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://shop.example/products/parka"))),
                title: "Field Parka — $99.00",
                product: ProductSnapshot(price: "$99.00", currency: "USD", brand: "Coat Co")
            ),
            reaction: reactions[0],
            method: .browserExtension,
            date: start.addingTimeInterval(420)
        )
        history.reload()
        history.searchRanking = .relevance
        history.searchText = "coat"
        history.layout = .list
        history.sort = HistorySort(column: .price, isAscending: true)
        await history.waitUntilShown()
        let matching99Asc = history.visibleItems.filter { $0.id == olderTitleMatch.id || $0.id == newerBrandMatch.id }
        #expect(matching99Asc.map(\.id) == [newerBrandMatch.id, olderTitleMatch.id])
        history.sort = HistorySort(column: .price, isAscending: false)
        await history.waitUntilShown()
        let matching99Desc = history.visibleItems.filter { $0.id == olderTitleMatch.id || $0.id == newerBrandMatch.id }
        #expect(matching99Desc.map(\.id) == [newerBrandMatch.id, olderTitleMatch.id])

        // List title trims trailing " — <price>" only when the dedicated Price column is visible.
        #expect(ItemFormatter.listTitle(of: olderTitleMatch, resolvedTitle: "Rain Coat — $99.00", showingPriceColumn: true) == "Rain Coat")
        #expect(ItemFormatter.listTitle(of: olderTitleMatch, resolvedTitle: "Rain Coat — $99.00", showingPriceColumn: false) == "Rain Coat — $99.00")
        #expect(ItemFormatter.listTitle(of: cheap, resolvedTitle: "Ceramic Mug", showingPriceColumn: true) == "Ceramic Mug")
    }
}
