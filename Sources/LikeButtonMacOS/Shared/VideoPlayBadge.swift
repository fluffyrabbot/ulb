// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI

/// Play badge overlaid on video thumbnails in the history grid and review mode.
struct VideoPlayBadge: View {
    let size: CGFloat
    var shadowRadius: CGFloat = 2

    var body: some View {
        Image(systemName: "play.circle.fill")
            .font(.system(size: size))
            .foregroundStyle(.white, .black.opacity(0.45))
            .shadow(radius: shadowRadius)
            .accessibilityLabel(String(localized: "Video", bundle: .module))
    }
}
