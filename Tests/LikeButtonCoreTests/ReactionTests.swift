import Testing
@testable import LikeButtonCore

@Suite struct ReactionTests {
    @Test func standardReactionsHaveUniqueIdentifiers() {
        let identifiers = Reaction.standard.map(\.id)
        #expect(Set(identifiers).count == identifiers.count)
        #expect(!identifiers.isEmpty)
    }
}
