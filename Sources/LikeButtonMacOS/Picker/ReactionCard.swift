// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import SwiftUI

/// The picture a person shows others of their button: what kind of button it is, the
/// registry's reactions on it, and what it holds.
///
/// It draws what a set tells and no more, so a reaction a person made or renamed is
/// counted on it and never drawn or named, and a reaction's own picture is not used.
/// It is always drawn light: it is seen wherever it is pasted, not in this window.
struct ReactionCardView: View {
    /// The size of the card in points; the picture has `ReactionCard.scale` pixels to each.
    static let size = CGSize(width: 600, height: 315)
    private static let margin: CGFloat = 32
    private static let ink = Color(red: 0.11, green: 0.11, blue: 0.12)
    private static let faint = Color(red: 0.43, green: 0.43, blue: 0.45)

    let set: ReactionSet
    let symbolStyle: SymbolStyle
    /// The page the card names, or nil while none is published.
    let pageAddress: URL?

    private var style: ReactionStyle { ReactionStyle(of: set) }
    /// The entries drawn: as many as a button holds.
    private var entries: [ReactionRegistry.Entry] { Array(set.entries.prefix(Reaction.maximumCount)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "MY LIKE BUTTON")
                .font(.system(size: 12, weight: .semibold))
                .tracking(1.4)
                .foregroundStyle(Self.faint)
            Text(style.title)
                .font(.system(size: 40, weight: .bold, design: .rounded))
                .foregroundStyle(Self.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Spacer(minLength: 0)
            cells
            Spacer(minLength: 0)
            Text(style.lines.joined(separator: " "))
                .font(.system(size: 15))
                .foregroundStyle(Self.faint)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack {
                Text(verbatim: "Universal Like Button")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Self.ink)
                Spacer()
                if let host = pageAddress?.host() {
                    Text(host)
                        .font(.system(size: 13))
                        .foregroundStyle(Self.faint)
                }
            }
        }
        .padding(Self.margin)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .background(Color.white)
        .environment(\.colorScheme, .light)
    }

    /// The reactions in the button's order, each over its name, then how many more
    /// the person made by hand.
    private var cells: some View {
        let count = entries.count + (set.customCount > 0 ? 1 : 0)
        let width = min(60, (Self.size.width - 2 * Self.margin) / CGFloat(max(count, 1)))
        return HStack(spacing: 0) {
            ForEach(entries) { entry in
                cell(name: entry.reaction.title, width: width) {
                    Image(nsImage: ReactionArtwork.image(of: face(of: entry.reaction), side: 34))
                }
            }
            if set.customCount > 0 {
                cell(name: "by hand", width: width) {
                    Text(verbatim: "+\(set.customCount)")
                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                        .foregroundStyle(Self.faint)
                        .frame(width: 34, height: 34)
                        .background(Circle().strokeBorder(Self.faint.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                }
            }
        }
    }

    private func cell(name: String, width: CGFloat, @ViewBuilder symbol: () -> some View) -> some View {
        VStack(spacing: 5) {
            symbol()
            Text(name)
                .font(.system(size: 10))
                .foregroundStyle(Self.faint)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 2)
        }
        .frame(width: width)
    }

    /// The registry's own face of a reaction: its emoji or its icon, never a picture.
    private func face(of reaction: Reaction) -> ReactionFace {
        if symbolStyle == .emoji, let emoji = reaction.emoji { return .emoji(emoji) }
        return .icon(reaction.icon)
    }
}

/// The card as a picture.
@MainActor
enum ReactionCard {
    /// The pixels to a point: the picture is 1200 by 630, the size sites show a link's picture at.
    static let scale: CGFloat = 2

    /// The card of a set as PNG data, or nil if it could not be drawn.
    static func pngData(of set: ReactionSet, symbolStyle: SymbolStyle, pageAddress: URL?) -> Data? {
        let renderer = ImageRenderer(content: ReactionCardView(set: set, symbolStyle: symbolStyle, pageAddress: pageAddress))
        renderer.scale = scale
        guard let image = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}
