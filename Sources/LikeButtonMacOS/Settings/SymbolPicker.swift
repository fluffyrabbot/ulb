// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import SwiftUI

/// The popover choosing what a reaction is drawn as: its emoji, its icon and tint, or a picture.
struct SymbolPicker: View {
    private enum Page: CaseIterable {
        case emoji, icon, picture

        var title: String {
            switch self {
            case .emoji: String(localized: "Emoji", bundle: .module)
            case .icon: String(localized: "Icon", bundle: .module)
            case .picture: String(localized: "Picture", bundle: .module)
            }
        }
    }

    let catalog: ReactionCatalog
    let reactionIdentifier: ReactionID
    @State private var page: Page
    @State private var emojiText = ""
    @State private var search = ""
    @State private var discordEmojiURLText = ""
    @State private var isLoadingDiscordEmoji = false
    @State private var discordEmojiError: String?
    @Environment(\.desktop) private var desktop

    init(catalog: ReactionCatalog, reactionIdentifier: ReactionID) {
        self.catalog = catalog
        self.reactionIdentifier = reactionIdentifier
        let reaction = catalog.reaction(reactionIdentifier)
        _page = State(initialValue: reaction?.hasImage == true ? .picture : catalog.symbolStyle == .icons ? .icon : .emoji)
    }

    private var reaction: Reaction? { catalog.reaction(reactionIdentifier) }

    /// Emoji offered at a click.
    private static let suggestedEmoji = ["👍", "❤️", "⭐️", "🔖", "😂", "🔥", "💡", "📌", "🎉", "👀", "✅", "🎵", "📷", "🍕", "🐱", "🚀", "🧠", "📚", "💰", "🛒"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(String(localized: "Kind", bundle: .module), selection: $page) {
                ForEach(Page.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if let reaction {
                switch page {
                case .emoji: emojiPage(reaction)
                case .icon: iconPage(reaction)
                case .picture: picturePage(reaction)
                }
            }
        }
        .padding(14)
        .frame(width: 360)
    }

    private func emojiPage(_ reaction: Reaction) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField(String(localized: "Type or pick an emoji", bundle: .module), text: $emojiText)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: emojiText) { _, text in
                        guard let emoji = text.last(where: Reaction.isEmoji) else { return }
                        setEmoji(String(emoji), of: reaction)
                        emojiText = ""
                    }
                Button(String(localized: "Character Viewer", bundle: .module)) { NSApplication.shared.orderFrontCharacterPalette(nil) }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 28), spacing: 2), count: 10), spacing: 4) {
                ForEach(Self.suggestedEmoji, id: \.self) { emoji in
                    Button { setEmoji(emoji, of: reaction) } label: {
                        Text(emoji).font(.system(size: 20)).frame(maxWidth: .infinity, minHeight: 30)
                            .background(reaction.emoji == emoji ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(emoji)
                }
            }
            HStack {
                Text(reaction.emoji.map { String(localized: "The folder is named “\($0) \(reaction.title)”.", bundle: .module) } ?? String(localized: "The folder is named “\(reaction.title)”.", bundle: .module))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if reaction.emoji != nil {
                    Button(String(localized: "No Emoji", bundle: .module)) { setEmoji(nil, of: reaction) }
                }
            }
        }
    }

    private func setEmoji(_ emoji: String?, of reaction: Reaction) {
        var edited = reaction
        edited.emoji = emoji
        catalog.update(edited)
    }

    private func iconPage(_ reaction: Reaction) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ForEach(ReactionTint.allCases, id: \.self) { tint in
                    Button {
                        var edited = reaction
                        edited.icon.tint = tint
                        catalog.update(edited)
                    } label: {
                        Circle().fill(Color(nsColor: tint.color))
                            .frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(Color.primary, lineWidth: reaction.icon.tint == tint ? 2 : 0).padding(-3))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tint.localizedTitle)
                    .accessibilityAddTraits(reaction.icon.tint == tint ? .isSelected : [])
                }
            }
            TextField(String(localized: "Search icons", bundle: .module), text: $search)
                .textFieldStyle(.roundedBorder)
            let icons = ReactionIconSet.search(search)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(36), spacing: 4), count: 8), spacing: 4, pinnedViews: [.sectionHeaders]) {
                    if search.trimmingCharacters(in: .whitespaces).isEmpty {
                        Section {
                            ForEach(ReactionIconSet.suggested(first: reaction.icon.name)) { iconButton($0, of: reaction) }
                        } header: {
                            gridHeading(String(localized: "Suggested", bundle: .module))
                        }
                        Section {
                            ForEach(icons) { iconButton($0, of: reaction) }
                        } header: {
                            gridHeading(String(localized: "All Icons", bundle: .module))
                        }
                    } else {
                        ForEach(icons) { iconButton($0, of: reaction) }
                    }
                }
            }
            .frame(height: 240)
            Text(icons.count == 1 ? String(localized: "1 icon", bundle: .module) : String(localized: "\(icons.count) icons from Tabler and Fluent UI Emoji", bundle: .module))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func gridHeading(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
            .background(.background)
    }

    private func iconButton(_ icon: ReactionIconSet.Icon, of reaction: Reaction) -> some View {
        Button {
            var edited = reaction
            edited.icon.name = icon.name
            catalog.update(edited)
        } label: {
            Group {
                if let image = ReactionArtwork.image(ofIconNamed: icon.name, color: reaction.icon.tint.color, side: 22) {
                    Image(nsImage: image)
                }
            }
            .frame(width: 34, height: 34)
            .background(reaction.icon.name == icon.name ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(icon.name)
        .accessibilityLabel(icon.name)
    }

    private func picturePage(_ reaction: Reaction) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "A picture is drawn in place of the emoji and the icon, in either style.", bundle: .module))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(String(localized: "Choose Image…", bundle: .module)) {
                    guard let file = desktop.choosePicture(reaction.title) else { return }
                    discordEmojiError = nil
                    catalog.setPicture(of: reaction, from: file)
                }
                if reaction.hasImage {
                    Button(String(localized: "Remove Picture", bundle: .module)) { catalog.removePicture(of: reaction) }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "Discord custom emoji", bundle: .module))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    TextField("https://cdn.discordapp.com/emojis/…" as String, text: $discordEmojiURLText)
                        .textFieldStyle(.roundedBorder)
                        .disabled(isLoadingDiscordEmoji)
                        .onSubmit { importDiscordEmoji(for: reaction) }
                    Button(String(localized: "Use", bundle: .module, comment: "Verb: use the address given")) {
                        importDiscordEmoji(for: reaction)
                    }
                    .disabled(discordEmojiURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLoadingDiscordEmoji)
                }
                if let discordEmojiError {
                    Text(discordEmojiError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(String(localized: "You can also drop an image or Discord custom emoji URL onto the symbol in the list.", bundle: .module))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func importDiscordEmoji(for reaction: Reaction) {
        let raw = discordEmojiURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !isLoadingDiscordEmoji else { return }
        discordEmojiError = nil
        isLoadingDiscordEmoji = true
        Task { @MainActor in
            defer { isLoadingDiscordEmoji = false }
            do {
                let png = try await DiscordEmojiArtwork.fetchPNGData(from: raw)
                catalog.setPicture(of: reaction, imageData: png)
                discordEmojiURLText = ""
            } catch {
                discordEmojiError = error.localizedDescription
            }
        }
    }
}
