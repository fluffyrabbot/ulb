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
                Text("Search order")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if history.hasActiveSearchWords || !(activeSmartSearch?.searchText.isEmpty ?? true) {
                Picker("Search Order", selection: Binding(
                    get: { history.isOrderedByRelevance ? QueryRanking.relevance : QueryRanking.newestFirst },
                    set: { history.chooseSearchRanking($0) }
                )) {
                    Text("Newest").tag(QueryRanking.newestFirst)
                    Text("Best Matches").tag(QueryRanking.relevance)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .accessibilityLabel("Search Order")
            }
            if let activeSmartSearch {
                Button("Edit…") {
                    history.beginEditSmartSearch(activeSmartSearch)
                }
                .controlSize(.small)
                .accessibilityIdentifier("edit-smart-search-button")
            } else if history.features.isSmartSearchesAvailable, history.hasActiveSearchWords {
                Button("Save Search…") {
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
        WidthOption(label: "Any", pixels: nil),
        WidthOption(label: "1280 px (HD)", pixels: 1280),
        WidthOption(label: "2048 px (2K)", pixels: 2048),
        WidthOption(label: "3840 px (4K)", pixels: 3840),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Visual Filters")
                    .font(.headline)
                Spacer()
                Button("Reset") {
                    history.visualFilter = VisualFilter()
                }
                .controlSize(.small)
                .disabled(history.visualFilter.isEmpty)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Color")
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
                            helpText: "\(preset.name) (\(preset.hex))",
                            accessibilityLabelText: "Filter by \(preset.name)"
                        ) {
                            history.visualFilter.targetColorHex = isSelected ? nil : preset.hex
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Aspect Ratio")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("Aspect Ratio", selection: $history.visualFilter.aspectRatio) {
                    Text("Any").tag(Optional<AspectRatioCategory>.none)
                    ForEach(AspectRatioCategory.allCases, id: \.self) { category in
                        Text(category.title).tag(Optional(category))
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Minimum Width")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("Minimum Width", selection: $history.visualFilter.minimumPixelWidth) {
                    ForEach(Self.widthOptions) { option in
                        Text(option.label).tag(option.pixels)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Scene")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if sceneLabels.isEmpty {
                    Text("Scene labels appear as images finish indexing.")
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
                                    Text("\(entry.label) (\(entry.count))")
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
                        filterChip(label: "Scene: \(scene)") {
                            history.visualFilter.sceneLabel = nil
                        }
                    }
                    if let aspect = history.visualFilter.aspectRatio {
                        filterChip(label: aspect.title) {
                            history.visualFilter.aspectRatio = nil
                        }
                    }
                    if let minWidth = history.visualFilter.minimumPixelWidth {
                        filterChip(label: "Width ≥ \(minWidth) px") {
                            history.visualFilter.minimumPixelWidth = nil
                        }
                    }
                    if let minHeight = history.visualFilter.minimumPixelHeight {
                        filterChip(label: "Height ≥ \(minHeight) px") {
                            history.visualFilter.minimumPixelHeight = nil
                        }
                    }
                }
            }
            if history.features.isSmartSearchesAvailable, !history.hasActiveSearchWords {
                Button("Save Search…") {
                    history.beginNewSmartSearch(fromCurrentState: true)
                }
                .controlSize(.small)
            }
            Button("Clear") {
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
            .accessibilityLabel("Remove \(label) filter")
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
                    Text(kind.title)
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
            if history.features.isSmartSearchesAvailable, !history.hasActiveSearchWords, !history.hasActiveVisualFilter {
                Button("Save Search…") {
                    history.beginNewSmartSearch(fromCurrentState: true)
                }
                .controlSize(.small)
            }
            Button("Clear") {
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
