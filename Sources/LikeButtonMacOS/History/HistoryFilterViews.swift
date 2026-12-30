// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import SwiftUI

struct SearchRankingBar: View {
    @Bindable var history: History
    let activeSmartSearch: SavedSmartSearch?

    var body: some View {
        HStack(spacing: 8) {
            if let activeSmartSearch {
                Label(activeSmartSearch.name, systemImage: activeSmartSearch.symbolName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(String(localized: "Search order", bundle: .module))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if history.hasActiveSearchWords || !(activeSmartSearch?.searchText.isEmpty ?? true) {
                Picker(String(localized: "Search Order", bundle: .module), selection: Binding(
                    get: { history.isOrderedByRelevance ? QueryRanking.relevance : QueryRanking.newestFirst },
                    set: { history.chooseSearchRanking($0) }
                )) {
                    Text(String(localized: "Newest", bundle: .module)).tag(QueryRanking.newestFirst)
                    Text(String(localized: "Best Matches", bundle: .module)).tag(QueryRanking.relevance)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .accessibilityLabel(String(localized: "Search Order", bundle: .module))
            }
            if let activeSmartSearch {
                Button(String(localized: "Edit…", bundle: .module)) {
                    history.beginEditSmartSearch(activeSmartSearch)
                }
                .controlSize(.small)
                .accessibilityIdentifier("edit-smart-search-button")
            } else if history.hasActiveSearchWords {
                Button(String(localized: "Save Search…", bundle: .module)) {
                    history.beginNewSmartSearch(fromCurrentState: true)
                }
                .controlSize(.small)
                .accessibilityIdentifier("save-smart-search-button")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.bar)
        .accessibilityIdentifier("history-search-ranking-bar")
    }
}

struct VisualFilterPopover: View {
    private struct WidthOption: Identifiable {
        let label: String
        let pixels: Int?
        var id: Int { pixels ?? 0 }
    }

    private struct SceneOption: Identifiable {
        let label: String
        let count: Int
        var id: String { label }
    }

    @Bindable var history: History
    @State private var sceneLabels: [SceneOption] = []

    private static let widthOptions: [WidthOption] = [
        WidthOption(label: String(localized: "Any", bundle: .module, comment: "No limit chosen"), pixels: nil),
        WidthOption(label: "1280 px (HD)", pixels: 1280),
        WidthOption(label: "2048 px (2K)", pixels: 2048),
        WidthOption(label: "3840 px (4K)", pixels: 3840),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(String(localized: "Visual Filters", bundle: .module))
                    .font(.headline)
                Spacer()
                Button(String(localized: "Reset", bundle: .module)) {
                    history.visualFilter = VisualFilter()
                }
                .controlSize(.small)
                .disabled(history.visualFilter.isEmpty)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "Color", bundle: .module))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 8), count: 5), spacing: 8) {
                    ForEach(ColorSwatch.filterPresets) { preset in
                        let swatch = ColorSwatch.fromHex(preset.hex)
                        let rgb = swatch?.srgbComponents ?? (red: 0.5, green: 0.5, blue: 0.5)
                        let isSelected = history.visualFilter.targetColorHex == preset.hex
                        ColorSwatchButton(
                            red: rgb.red,
                            green: rgb.green,
                            blue: rgb.blue,
                            isSelected: isSelected,
                            diameter: 24,
                            helpText: "\(preset.localizedName) (\(preset.hex))",
                            accessibilityLabelText: String(localized: "Filter by \(preset.localizedName)", bundle: .module)
                        ) {
                            history.visualFilter.targetColorHex = isSelected ? nil : preset.hex
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "Aspect Ratio", bundle: .module))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker(String(localized: "Aspect Ratio", bundle: .module), selection: $history.visualFilter.aspectRatio) {
                    Text(String(localized: "Any", bundle: .module)).tag(Optional<AspectRatioCategory>.none)
                    ForEach(AspectRatioCategory.allCases, id: \.self) { category in
                        Text(category.localizedTitle).tag(Optional(category))
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "Minimum Width", bundle: .module))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker(String(localized: "Minimum Width", bundle: .module), selection: $history.visualFilter.minimumPixelWidth) {
                    ForEach(Self.widthOptions) { option in
                        Text(option.label).tag(option.pixels)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "Scene", bundle: .module, comment: "What a picture shows, as recognised on this Mac"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if sceneLabels.isEmpty {
                    Text(String(localized: "Scene labels appear as images finish indexing.", bundle: .module))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(sceneLabels) { entry in
                                let isSelected = history.visualFilter.sceneLabel?.caseInsensitiveCompare(entry.label) == .orderedSame
                                Button {
                                    history.visualFilter.sceneLabel = isSelected ? nil : entry.label
                                } label: {
                                    Text(verbatim: "\(entry.label) (\(entry.count))")
                                        .font(.caption2)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(
                                            isSelected ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.12),
                                            in: Capsule()
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 280)
        .task(id: "\(history.sessionID)|\(history.enrichmentGeneration)") {
            sceneLabels = await history.loadAvailableSceneLabels(limit: 24).map {
                SceneOption(label: $0.label, count: $0.count)
            }
        }
        .accessibilityIdentifier("history-visual-filter-popover")
    }
}

struct VisualFilterActiveBar: View {
    @Bindable var history: History

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "paintpalette")
                .imageScale(.small)
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if let hex = history.visualFilter.targetColorHex {
                        let rgb = ColorSwatch.fromHex(hex)?.srgbComponents ?? (red: 0.5, green: 0.5, blue: 0.5)
                        filterChip(label: hex, color: Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue, opacity: 1)) {
                            history.visualFilter.targetColorHex = nil
                        }
                    }
                    if let scene = history.visualFilter.sceneLabel {
                        filterChip(label: String(localized: "Scene: \(scene)", bundle: .module)) {
                            history.visualFilter.sceneLabel = nil
                        }
                    }
                    if let aspect = history.visualFilter.aspectRatio {
                        filterChip(label: aspect.localizedTitle) {
                            history.visualFilter.aspectRatio = nil
                        }
                    }
                    if let minWidth = history.visualFilter.minimumPixelWidth {
                        filterChip(label: String(localized: "Width ≥ \(String(minWidth)) px", bundle: .module)) {
                            history.visualFilter.minimumPixelWidth = nil
                        }
                    }
                    if let minHeight = history.visualFilter.minimumPixelHeight {
                        filterChip(label: String(localized: "Height ≥ \(String(minHeight)) px", bundle: .module)) {
                            history.visualFilter.minimumPixelHeight = nil
                        }
                    }
                }
            }
            if !history.hasActiveSearchWords {
                Button(String(localized: "Save Search…", bundle: .module)) {
                    history.beginNewSmartSearch(fromCurrentState: true)
                }
                .controlSize(.small)
            }
            Button(String(localized: "Clear", bundle: .module, comment: "Verb: remove the filters")) {
                history.visualFilter = VisualFilter()
            }
            .controlSize(.small)
            .accessibilityIdentifier("clear-visual-filters-button")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.bar)
        .accessibilityIdentifier("history-visual-filter-bar")
    }

    private func filterChip(label: String, color: Color? = nil, onRemove: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            if let color {
                Circle()
                    .fill(color)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.75))
            }
            Text(label)
                .font(.caption)
                .lineLimit(1)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .imageScale(.small)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Remove \(label) filter", bundle: .module))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.secondary.opacity(0.14), in: Capsule())
    }
}

struct EntityFilterActiveBar: View {
    @Bindable var history: History

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: history.entityFilter.kind?.symbolName ?? "tag")
                .imageScale(.small)
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                if let kind = history.entityFilter.kind {
                    Text(kind.localizedTitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                if let value = history.entityFilter.value {
                    Text(value)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.secondary.opacity(0.14), in: Capsule())
            Spacer(minLength: 4)
            if !history.hasActiveSearchWords, !history.hasActiveVisualFilter {
                Button(String(localized: "Save Search…", bundle: .module)) {
                    history.beginNewSmartSearch(fromCurrentState: true)
                }
                .controlSize(.small)
            }
            Button(String(localized: "Clear", bundle: .module)) {
                history.entityFilter = EntityFilter()
            }
            .controlSize(.small)
            .accessibilityIdentifier("clear-entity-filter-button")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.bar)
        .accessibilityIdentifier("history-entity-filter-bar")
    }
}

struct IndexingStatusLabel: View {
    let text: String
    var font: Font = .caption

    var body: some View {
        HStack(spacing: 5) {
            ProgressView()
                .controlSize(.mini)
            Text(text)
                .font(font)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
        .accessibilityIdentifier("history-indexing-status")
    }
}

struct IndexingStatusPill: View {
    let text: String

    var body: some View {
        IndexingStatusLabel(text: text)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .floatingPill(cornerRadius: 8)
    }
}
