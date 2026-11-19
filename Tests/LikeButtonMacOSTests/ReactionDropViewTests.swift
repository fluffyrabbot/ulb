import AppKit
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

@MainActor
@Suite struct ReactionDropViewTests {
    @Test func expandedSizeHoldsOneCellPerReaction() {
        let size = ReactionDropView.expandedSize(reactionCount: 5)
        #expect(size.width == ReactionDropView.cellSize * 5)
        #expect(size.height == ReactionDropView.cellSize)
    }
}
