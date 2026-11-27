// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI

/// A site's mark: its first letter on a colour of its own, so one site is told from the
/// next at a glance, in the sidebar and on a link in the grid alike. A site's own icon
/// would have to be fetched, and the history asks nothing of the network.
struct SiteTile: View {
    let name: String
    /// The side of the tile, in points: the sidebar's is 16.
    var side: CGFloat = 16

    /// The colours a tile is drawn in. Each carries a white letter in either appearance.
    static let colors: [Color] = [.red, .orange, .green, .teal, .blue, .indigo, .purple, .pink, .brown]

    /// The letter a site is marked with: the first letter or digit of its name, as a
    /// capital; nil when the name has neither.
    static func letter(of name: String) -> String? {
        name.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() }
    }

    /// Which of the colours a site is drawn in: the same for a name every time the
    /// application runs, which the language's own hash of a string is not.
    static func colorIndex(of name: String) -> Int {
        // FNV-1a over the name's bytes.
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in name.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        return Int(hash % UInt64(colors.count))
    }

    var body: some View {
        if let letter = Self.letter(of: name) {
            RoundedRectangle(cornerRadius: side / 4)
                .fill(Self.colors[Self.colorIndex(of: name)].gradient)
                .frame(width: side, height: side)
                .overlay {
                    Text(letter)
                        .font(.system(size: side * 5 / 8, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
                .accessibilityHidden(true)
        } else {
            Image(systemName: "globe").font(.system(size: side * 3 / 4))
        }
    }
}
