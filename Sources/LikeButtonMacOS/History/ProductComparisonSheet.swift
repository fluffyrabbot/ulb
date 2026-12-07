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
            case .lowestPrice: "Lowest Price"
            case .highestPrice: "Highest Price"
            case .newest: "Newest"
            case .biggestDrop: "Biggest Drop"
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

    private var folderTotals: [WishlistFolderTotal] {
        WishlistFolderTotal.totals(
            for: allProducts,
            reactionsByID: reactionsByID,
            latestObservationsByID: latestObservationsByID
        )
    }

    private var availableProductReactions: [Reaction] {
        let usedIDs = Set(allProducts.map(\.reactionIdentifier))
        return history.reactions.filter { usedIDs.contains($0.id) }
    }

    private var filteredAndSortedProducts: [Item] {
        let filtered: [Item] = if let selectedReactionID {
            allProducts.filter { $0.reactionIdentifier == selectedReactionID }
        } else {
            allProducts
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

    private var refreshableProducts: [Item] {
        filteredAndSortedProducts.filter { ProductPriceHistory.productURL(for: $0) != nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            if allProducts.isEmpty {
                ContentUnavailableView {
                    Label("No Saved Products", systemImage: "bag")
                } description: {
                    Text("Products saved with price metadata appear here for comparison and wishlist totals.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    if !folderTotals.isEmpty {
                        wishlistTotalsStrip
                        Divider()
                    }
                    controlsBar
                    if let refreshSummary {
                        refreshSummaryBanner(refreshSummary)
                    } else if let refreshError {
                        refreshErrorBanner(refreshError)
                    }
                    Divider()
                    productTable
                }
            }
        }
        .frame(minWidth: 740, idealWidth: 860, minHeight: 500, idealHeight: 600)
        .onAppear {
            if selectedReactionID == nil, let initial = request.initialReactionID,
               allProducts.contains(where: { $0.reactionIdentifier == initial })
            {
                selectedReactionID = initial
            }
        }
        .task(id: "\(history.sessionID)|\(history.enrichmentGeneration)|\(allProducts.count)") {
            historiesByItemID = await history.loadPriceHistories(for: allProducts)
        }
        .onDisappear {
            refreshTask?.cancel()
            refreshTask = nil
        }
        .accessibilityIdentifier("product-comparison-sheet")
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Product Comparison")
                    .font(.headline)
                Text("Compare saved products, per-folder totals, and manually checked prices.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isRefreshing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    if let progress = refreshProgress {
                        Text("Checking \(progress.completed)/\(progress.total)…")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Checking prices…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button("Stop") {
                        refreshTask?.cancel()
                        refreshTask = nil
                        isRefreshing = false
                    }
                    .controlSize(.small)
                }
            } else {
                Button {
                    startManualRefresh()
                } label: {
                    Label("Refresh Prices Now", systemImage: "arrow.clockwise")
                }
                .disabled(refreshableProducts.isEmpty)
                .help("Fetch current prices from saved product pages over HTTPS")
                .accessibilityIdentifier("product-comparison-refresh-button")
            }
            Button("Done") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var wishlistTotalsStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Folder Totals")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(folderTotals) { total in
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
                                Text("\(total.itemCount) \(total.itemCount == 1 ? "item" : "items") · \(total.currency)")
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

    private var controlsBar: some View {
        HStack(spacing: 12) {
            Picker("Folder", selection: $selectedReactionID) {
                Text("All Folders (\(allProducts.count))").tag(Optional<ReactionID>.none)
                ForEach(availableProductReactions) { reaction in
                    Text(reaction.title).tag(Optional(reaction.id))
                }
            }
            .frame(maxWidth: 220)
            .controlSize(.small)

            Spacer()

            Picker("Sort", selection: $sortOrder) {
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
                "Checked \(summary.checkedCount): \(summary.updatedCount) updated · \(summary.unchangedCount) unchanged · \(summary.failedCount) unavailable"
            )
            .font(.caption)
            Spacer()
            Button("Dismiss") {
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
            Button("Dismiss") {
                refreshError = nil
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.1))
    }

    private var productTable: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(filteredAndSortedProducts) { item in
                    productRow(for: item)
                    Divider()
                }
            }
        }
    }

    private func productRow(for item: Item) -> some View {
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
                        Text("·")
                        Text(brandOrMerchant)
                    }
                    if let availability, !availability.isEmpty {
                        Text("·")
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
                Text("Saved")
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
                    Text("Not checked")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(width: 112, alignment: .trailing)

            HStack(spacing: 6) {
                if let url = ProductPriceHistory.productURL(for: item) {
                    Button("Open") {
                        history.desktop.openURL(url)
                    }
                    .controlSize(.small)
                }
                Button("Reveal") {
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

    private func startManualRefresh() {
        guard !isRefreshing else { return }
        let targets = refreshableProducts
        guard !targets.isEmpty else { return }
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

    static func formattedDelta(_ delta: Decimal, currency: String) -> String {
        if delta == 0 { return "Unchanged" }
        let sign = delta < 0 ? "−" : "+"
        let absolute = delta < 0 ? -delta : delta
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = (currency == "JPY") ? 0 : 2
        formatter.maximumFractionDigits = (currency == "JPY") ? 0 : 2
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
