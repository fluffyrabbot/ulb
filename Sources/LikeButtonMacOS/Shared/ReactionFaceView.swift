// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import SwiftUI

/// A reaction's face as the catalog draws it now.
struct ReactionFaceView: View {
    let catalog: ReactionCatalog
    let reaction: Reaction
    let side: CGFloat

    var body: some View {
        Image(nsImage: catalog.image(of: reaction, side: side))
            .frame(width: side, height: side)
            .accessibilityLabel(reaction.title)
    }
}
