// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import SwiftUI

/// The button as it looks with the reactions as they are now.
struct ButtonPreview: View {
    let catalog: ReactionCatalog

    var body: some View {
        HStack(spacing: 0) {
            ForEach(catalog.buttonReactions) { reaction in
                ReactionFaceView(catalog: catalog, reaction: reaction, side: 28)
                    .frame(width: ReactionDropView.cellSize, height: ReactionDropView.cellSize)
            }
        }
        .floatingPill(cornerRadius: ReactionDropView.cellSize / 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "Button preview", bundle: .module))
    }
}
