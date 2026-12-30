// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import SwiftUI

/// The Reactions pane of the settings: making, renaming, reordering and removing
/// reactions, with the button as they leave it, and the way to the choosing of the
/// button's reactions from the registry.
struct ReactionsView: View {
    let catalog: ReactionCatalog
    var webhooks: DiscordWebhookController? = nil
    /// Opens the choosing of the button's reactions.
    var chooseReactions: () -> Void = {}
    /// When true, pins the preview and footer while the reaction rows scroll inside the detail pane.
    var fillsHeight = false

    static let chooseReactionsTitle = String(localized: "Choose Reactions…", bundle: .module)

    /// The height each row is drawn at, by its reaction.
    @State private var rowHeights: [Reaction.ID: CGFloat] = [:]
    /// The row being dragged to another place, while it is.
    @State private var move: RowMove?
    @State private var isShowingWebhooks = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.desktop) private var desktop

    private static let listCornerRadius: CGFloat = 8
    /// The height a row is taken to have until it has been measured.
    private static let estimatedRowHeight: CGFloat = 50

    var body: some View {
        Group {
            if fillsHeight {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    ScrollView {
                        rows
                            .padding(.vertical, 2)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    footer
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    rows
                    footer
                }
                .padding(20)
                .frame(width: SettingsPane.width)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .sheet(isPresented: $isShowingWebhooks) {
            if let webhooks {
                DiscordWebhooksSheet(controller: webhooks)
            }
        }
    }

    @ViewBuilder private var header: some View {
        ButtonPreview(catalog: catalog)
        Text(String(localized: "Drag a reaction by its handle to reorder. The first is where the clipboard shortcut saves.", bundle: .module))
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var footer: some View {
        if let problem = catalog.lastProblem {
            Label(problem, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
                .font(.callout)
        }
        if let webhooks {
            HStack(spacing: 8) {
                Label(
                    webhooks.destinations.isEmpty
                        ? String(localized: "Discord Webhooks", bundle: .module)
                        : (webhooks.destinations.count == 1
                            ? String(localized: "1 Discord webhook configured", bundle: .module)
                            : String(localized: "\(webhooks.destinations.count) Discord webhooks configured", bundle: .module)),
                    systemImage: "paperplane"
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                Spacer()
                Button(String(localized: "Discord Webhooks…", bundle: .module)) {
                    isShowingWebhooks = true
                }
                .help(String(localized: "Configure Discord channel or thread webhooks for manual sends and optional drop-to-send reactions.", bundle: .module))
            }
        }
        HStack {
            Button {
                catalog.addReaction()
            } label: {
                Label(String(localized: "Add Reaction", bundle: .module), systemImage: "plus")
            }
            .disabled(catalog.buttonReactions.count >= Reaction.maximumCount)
            Button(Self.chooseReactionsTitle) { chooseReactions() }
                .help(String(localized: "Choose the button's reactions from those the application offers, or take a set made beforehand.", bundle: .module))
            Button {
                catalog.addReaction(archiveOnly: true)
            } label: {
                Label(String(localized: "Add Bucket", bundle: .module), systemImage: "archivebox")
            }
            .help(String(localized: "Add an archive-only folder bucket without using a floating button slot.", bundle: .module))
            Spacer()
            Text(
                catalog.archiveOnlyReactions.isEmpty
                    ? String(localized: "\(catalog.buttonReactions.count) of \(Reaction.maximumCount)", bundle: .module)
                    : String(localized: "\(catalog.buttonReactions.count) of \(Reaction.maximumCount) · \(catalog.archiveOnlyReactions.count) archive-only", bundle: .module)
            )
            .foregroundStyle(.secondary)
            Button(String(localized: "Show in Finder", bundle: .module)) {
                desktop.revealInFinder([catalog.store.rootDirectory])
            }
        }
    }

    /// The reactions, one to a row. The rows are not a list's: a list is a table, and a
    /// table holds a click in a text field back for as long as a double click may
    /// take, to see whether it is one, so a name would take half a second to answer.
    private var rows: some View {
        let reactions = catalog.reactions
        let firstButtonID = catalog.buttonReactions.first?.id
        return VStack(spacing: 0) {
            ForEach(Array(reactions.enumerated()), id: \.element.id) { index, reaction in
                ReactionRow(
                    catalog: catalog,
                    reaction: reaction,
                    isFirst: reaction.id == firstButtonID,
                    webhooks: webhooks
                ) {
                    handle(of: reaction, at: index, among: reactions)
                }
                .padding(.horizontal, 10)
                .background {
                    // The row dragged covers those it passes over, and is lifted above
                    // them: lighter than they are, which in the dark appearance the
                    // window's own colour is not.
                    if move?.source == index {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color(nsColor: .windowBackgroundColor))
                            .overlay(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(colorScheme == .dark ? 0.12 : 0)))
                            .shadow(color: .black.opacity(colorScheme == .dark ? 0.5 : 0.2), radius: 4, y: 1)
                    }
                }
                .overlay(alignment: .bottom) {
                    if index < reactions.count - 1, move?.source != index { Divider().padding(.horizontal, 10) }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowHeights[reaction.id] = $0 }
                .offset(y: move?.offset(ofRowAt: index) ?? 0)
                .zIndex(move?.source == index ? 1 : 0)
                .animation(move?.source == index ? nil : .snappy(duration: 0.18), value: move?.destination)
            }
        }
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: Self.listCornerRadius))
    }

    /// The handle a row is dragged by, which also moves it a place at a time for
    /// those who do not drag.
    private func handle(of reaction: Reaction, at index: Int, among reactions: [Reaction]) -> some View {
        Image(systemName: "line.3.horizontal")
            .foregroundStyle(.tertiary)
            .frame(width: 20, height: 34)
            .overlay {
                RowDragArea { translation in
                    if move == nil {
                        let heights = reactions.map { rowHeights[$0.id] ?? Self.estimatedRowHeight }
                        move = RowMove(source: index, rowHeights: heights)
                    }
                    move?.translation = translation
                } onEnded: {
                    if let move, move.destination != move.source {
                        catalog.move(fromOffsets: [move.source], toOffset: move.insertionOffset)
                    }
                    move = nil
                }
            }
            .help(String(localized: "Drag to reorder", bundle: .module))
            .accessibilityLabel(String(localized: "Place of \(reaction.title)", bundle: .module))
            .accessibilityValue(String(localized: "\(index + 1) of \(reactions.count)", bundle: .module))
            .accessibilityAction(named: String(localized: "Move Up", bundle: .module)) {
                if index > 0 { catalog.move(fromOffsets: [index], toOffset: index - 1) }
            }
            .accessibilityAction(named: String(localized: "Move Down", bundle: .module)) {
                if index < reactions.count - 1 { catalog.move(fromOffsets: [index], toOffset: index + 2) }
            }
    }
}
