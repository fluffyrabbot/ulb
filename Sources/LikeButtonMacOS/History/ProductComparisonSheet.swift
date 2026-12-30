// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import SwiftUI

/// Sheet payload opening the Product Comparison Workbench scoped to one store session.
struct ProductComparisonRequest: Identifiable, Sendable {
    let id = UUID()
    let sessionID: UUID
    let initialReactionID: ReactionID?
}

/// Side-by-side product comparison workbench with per-folder wishlist totals (isolated per currency)
/// and an explicit, user-triggered "Refresh Prices Now" action backed by durable `price-history.json`.
struct ProductComparisonSheet: View {
    enum SortOrder: String, CaseIterable, Identifiable {
        case lowestPrice
        case highestPrice
        case newest
        case biggestDrop

        var id: String { rawValue }

        var title: String {
            switch self {
            case .lowestPrice: String(localized: "Lowest Price", bundle: .module)
            case .highestPrice: String(localized: "Highest Price", bundle: .module)
            case .newest: String(localized: "Newest", bundle: .module)
            case .biggestDrop: String(localized: "Biggest Drop", bundle: .module)
            }
        }
    }

    let request: ProductComparisonRequest
    @Bindable var history: History
    @Environment(\.dismiss) private var dismiss

    @State private var selectedReactionID: ReactionID?
    @State private var sortOrder: SortOrder = .lowestPrice
    @State private var historiesByItemID: [ItemID: ProductPriceHistory] = [:]
    @State private var isRefreshing = false
    @State private var refreshProgress: (completed: Int, total: Int)?
    @State private var refreshSummary: PriceRefreshSummary?
    @State private var refreshError: String?
    @State private var refreshTask: Task<Void, Never>?

    private var allProducts: [Item] {
        history.allProductItems
    }

    private var reactionsByID: [ReactionID: Reaction] {
        Dictionary(
            (history.reactions + history.catalog.externalReactions).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private var latestObservationsByID: [ItemID: PriceObservation] {
        historiesByItemID.compactMapValues(\.latestObservation)
    }

    private func folderTotals(for products: [Item], reactionsByID: [ReactionID: Reaction]) -> [WishlistFolderTotal] {
        WishlistFolderTotal.totals(
            for: products,
            reactionsByID: reactionsByID,
            latestObservationsByID: latestObservationsByID
        )
    }

    private func availableProductReactions(for products: [Item]) -> [Reaction] {
        let usedIDs = Set(products.map(\.reactionIdentifier))
        return history.reactions.filter { usedIDs.contains($0.id) }
    }

    private func filteredAndSortedProducts(from products: [Item]) -> [Item] {
        let filtered: [Item] = if let selectedReactionID {
            products.filter { $0.reactionIdentifier == selectedReactionID }
        } else {
            products
        }
        return filtered.sorted { left, right in
            let leftPrice = effectivePriceAmount(for: left)
            let rightPrice = effectivePriceAmount(for: right)
            switch sortOrder {
            case .lowestPrice:
                switch (leftPrice, rightPrice) {
                case (let a?, let b?) where a != b: return a < b
                case (.some, nil): return true
                case (nil, .some): return false
                default: return left.captureDate > right.captureDate
                }
            case .highestPrice:
                switch (leftPrice, rightPrice) {
                case (let a?, let b?) where a != b: return a > b
                case (.some, nil): return true
                case (nil, .some): return false
                default: return left.captureDate > right.captureDate
                }
            case .newest:
                return left.captureDate > right.captureDate
            case .biggestDrop:
                let leftDelta = priceDelta(for: left)
                let rightDelta = priceDelta(for: right)
                switch (leftDelta, rightDelta) {
                case (let a?, let b?) where a != b: return a < b
                case (.some, nil): return true
                case (nil, .some): return false
                default: return left.captureDate > right.captureDate
                }
            }
        }
    }

    var body: some View {
        let products = allProducts
        let reactionsMap = reactionsByID
        let totals = folderTotals(for: products, reactionsByID: reactionsMap)
        let sortedProducts = filteredAndSortedProducts(from: products)
        let refreshable = sortedProducts.filter { ProductPriceHistory.productURL(for: $0) != nil }
        VStack(spacing: 0) {
            headerBar(refreshable: refreshable, allProducts: products)
            Divider()
            if products.isEmpty {
                ContentUnavailableView {
                    Label(String(localized: "No Saved Products", bundle: .module), systemImage: "bag")
                } description: {
                    Text(String(localized: "Products saved with price metadata appear here for comparison and wishlist totals.", bundle: .module))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    if !totals.isEmpty {
                        wishlistTotalsStrip(totals: totals, reactionsByID: reactionsMap)
                        Divider()
                    }
                    controlsBar(allCount: products.count, availableReactions: availableProductReactions(for: products))
                    if let refreshSummary {
                        refreshSummaryBanner(refreshSummary)
                    } else if let refreshError {
                        refreshErrorBanner(refreshError)
                    }
                    Divider()
                    productTable(items: sortedProducts, reactionsByID: reactionsMap)
                }
            }
        }
        .frame(minWidth: 740, idealWidth: 860, minHeight: 500, idealHeight: 600)
        .onAppear {
            if selectedReactionID == nil, let initial = request.initialReactionID,
               products.contains(where: { $0.reactionIdentifier == initial })
            {
                selectedReactionID = initial
            }
        }
        .task(id: "\(history.sessionID)|\(history.enrichmentGeneration)|\(products.count)") {
            historiesByItemID = await history.loadPriceHistories(for: products)
        }
        .onDisappear {
            refreshTask?.cancel()
            refreshTask = nil
        }
        .accessibilityIdentifier("product-comparison-sheet")
    }

    private func headerBar(refreshable: [Item], allProducts: [Item]) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Product Comparison", bundle: .module))
                    .font(.headline)
                Text(String(localized: "Compare saved products, per-folder totals, and manually checked prices.", bundle: .module))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isRefreshing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    if let progress = refreshProgress {
                        Text(String(localized: "Checking \(progress.completed)/\(progress.total)…", bundle: .module))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text(String(localized: "Checking prices…", bundle: .module))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button(String(localized: "Stop", bundle: .module)) {
                        refreshTask?.cancel()
                        refreshTask = nil
                        isRefreshing = false
                    }
                    .controlSize(.small)
                }
            } else {
                Button {
                    startManualRefresh(targets: refreshable, allProducts: allProducts)
                } label: {
                    Label(String(localized: "Refresh Prices Now", bundle: .module), systemImage: "arrow.clockwise")
                }
                .disabled(refreshable.isEmpty)
                .help(String(localized: "Fetch current prices from saved product pages over HTTPS", bundle: .module))
                .accessibilityIdentifier("product-comparison-refresh-button")
            }
            Button(String(localized: "Done", bundle: .module)) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func wishlistTotalsStrip(totals: [WishlistFolderTotal], reactionsByID: [ReactionID: Reaction]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Folder Totals", bundle: .module))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(totals) { total in
                        let isSelected = selectedReactionID == total.reactionID
                        Button {
                            selectedReactionID = isSelected ? nil : total.reactionID
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 5) {
                                    if let reaction = reactionsByID[total.reactionID] {
                                        ReactionFaceView(catalog: history.catalog, reaction: reaction, side: 14)
                                    }
                                    Text(total.reactionTitle)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                }
                                Text(total.formattedTotal)
                                    .font(.title3.weight(.semibold).monospacedDigit())
                                Text(verbatim: "\(LocalizedCount.items(total.itemCount)) · \(total.currency)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                isSelected ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.08),
                                in: RoundedRectangle(cornerRadius: 8)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(
                                        isSelected ? Color.accentColor : Color.clear,
                                        lineWidth: 1.5
                                    )
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.vertical, 10)
        .accessibilityIdentifier("product-comparison-folder-totals")
    }

    private func controlsBar(allCount: Int, availableReactions: [Reaction]) -> some View {
        HStack(spacing: 12) {
            Picker(String(localized: "Folder", bundle: .module), selection: $selectedReactionID) {
                Text(String(localized: "All Folders (\(allCount))", bundle: .module)).tag(Optional<ReactionID>.none)
                ForEach(availableReactions) { reaction in
                    Text(reaction.title).tag(Optional(reaction.id))
                }
            }
            .frame(maxWidth: 220)
            .controlSize(.small)

            Spacer()

            Picker(String(localized: "Sort", bundle: .module), selection: $sortOrder) {
                ForEach(SortOrder.allCases) { order in
                    Text(order.title).tag(order)
                }
            }
            .frame(maxWidth: 180)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func refreshSummaryBanner(_ summary: PriceRefreshSummary) -> some View {
        HStack(spacing: 8) {
            Image(systemName: summary.failedCount == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(summary.failedCount == 0 ? Color.green : Color.orange)
            Text(
                String(localized: "Checked \(summary.checkedCount): \(summary.updatedCount) updated · \(summary.unchangedCount) unchanged · \(summary.failedCount) unavailable", bundle: .module)
            )
            .font(.caption)
            Spacer()
            Button(String(localized: "Dismiss", bundle: .module)) {
                refreshSummary = nil
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.08))
        .accessibilityIdentifier("product-comparison-refresh-summary")
    }

    private func refreshErrorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
            Spacer()
            Button(String(localized: "Dismiss", bundle: .module)) {
                refreshError = nil
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.1))
    }

    private func productTable(items: [Item], reactionsByID: [ReactionID: Reaction]) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(items) { item in
                    productRow(for: item, reactionsByID: reactionsByID)
                    Divider()
                }
            }
        }
    }

    private func productRow(for item: Item, reactionsByID: [ReactionID: Reaction]) -> some View {
        let savedProduct = item.provenance.product
        let priceHistory = historiesByItemID[item.id]
        let latest = priceHistory?.latestObservation
        let delta = priceDelta(for: item)
        let currency = WishlistFolderTotal.resolvedCurrency(
            explicit: latest?.currency ?? savedProduct?.currency,
            displayPrice: latest?.price ?? savedProduct?.price
        )
        let availability = latest?.availability ?? savedProduct?.availability
        let brandOrMerchant = [savedProduct?.brand, savedProduct?.merchant]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")

        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(History.title(of: item))
                    .font(.callout.weight(.medium))
                    .lineLimit(2)
                HStack(spacing: 6) {
                    if let reaction = reactionsByID[item.reactionIdentifier] {
                        ReactionFaceView(catalog: history.catalog, reaction: reaction, side: 12)
                        Text(reaction.title)
                    }
                    if !brandOrMerchant.isEmpty {
                        Text(verbatim: "·")
                        Text(brandOrMerchant)
                    }
                    if let availability, !availability.isEmpty {
                        Text(verbatim: "·")
                        Text(availability)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 2) {
                Text(savedProduct?.price ?? "—")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text(String(localized: "Saved", bundle: .module))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .frame(width: 96, alignment: .trailing)

            VStack(alignment: .trailing, spacing: 2) {
                if let latest {
                    Text(latest.price)
                        .font(.callout.weight(.semibold).monospacedDigit())
                    if let delta {
                        Text(Self.formattedDelta(delta, currency: currency))
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(delta < 0 ? Color.green : (delta > 0 ? Color.orange : Color.secondary))
                    } else {
                        Text(History.savedText(of: latest.observedAt))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                } else {
                    Text(String(localized: "Not checked", bundle: .module))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(width: 112, alignment: .trailing)

            HStack(spacing: 6) {
                if let url = ProductPriceHistory.productURL(for: item) {
                    Button(String(localized: "Open", bundle: .module)) {
                        history.desktop.openURL(url)
                    }
                    .controlSize(.small)
                }
                Button(String(localized: "Reveal", bundle: .module)) {
                    dismiss()
                    history.revealItem(item.id)
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func effectivePriceAmount(for item: Item) -> Decimal? {
        historiesByItemID[item.id]?.latestObservation?.priceAmount ?? item.provenance.product?.priceAmount
    }

    private func priceDelta(for item: Item) -> Decimal? {
        historiesByItemID[item.id]?.priceDelta(from: item.provenance.product?.priceAmount)
    }

    private func startManualRefresh(targets: [Item], allProducts: [Item]) {
        guard !isRefreshing, !targets.isEmpty else { return }
        isRefreshing = true
        refreshError = nil
        refreshSummary = nil
        refreshProgress = (0, targets.count)

        refreshTask = Task { @MainActor in
            defer {
                isRefreshing = false
                refreshProgress = nil
                refreshTask = nil
            }
            do {
                let summary = try await history.refreshProductPrices(for: targets) { completed, total in
                    Task { @MainActor in
                        refreshProgress = (completed, total)
                    }
                }
                guard history.sessionID == request.sessionID else { return }
                refreshSummary = summary
                historiesByItemID = await history.loadPriceHistories(for: allProducts)
            } catch is CancellationError {
                return
            } catch {
                refreshError = error.localizedDescription
            }
        }
    }

    private static let twoDecimalFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return formatter
    }()

    private static let zeroDecimalFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 0
        return formatter
    }()

    static func formattedDelta(_ delta: Decimal, currency: String) -> String {
        if delta == 0 { return String(localized: "Unchanged", bundle: .module) }
        let sign = delta < 0 ? "−" : "+"
        let absolute = delta < 0 ? -delta : delta
        let formatter = (currency == "JPY") ? zeroDecimalFormatter : twoDecimalFormatter
        let number = formatter.string(from: NSDecimalNumber(decimal: absolute))
            ?? NSDecimalNumber(decimal: absolute).stringValue
        switch currency {
        case "USD": return "\(sign)$\(number)"
        case "EUR": return "\(sign)€\(number)"
        case "GBP": return "\(sign)£\(number)"
        case "JPY": return "\(sign)¥\(number)"
        case "—": return "\(sign)\(number)"
        default: return "\(sign)\(currency) \(number)"
        }
    }
}
