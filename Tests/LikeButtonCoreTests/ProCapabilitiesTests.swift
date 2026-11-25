import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct ProCapabilitiesTests {
    @Test func openSourceDefaultsAreAllDisabledAndSafe() throws {
        let capabilities = ProCapabilities.openSource
        #expect(capabilities.license.isConfigured == false)
        #expect(capabilities.license.status == .openSource)
        #expect(capabilities.ocr.isAvailable == false)
        #expect(capabilities.archiveImport.isAvailable == false)
        #expect(capabilities.semanticSearch.isAvailable == false)
        #expect(capabilities.transcripts.isAvailable == false)
        #expect(capabilities.exportBridge.isAvailable == false)
        for capability in ProCapability.allCases {
            #expect(capabilities.isUnlocked(capability) == false)
        }
        #expect(capabilities.enrichment.ocrText(for: ItemID("👍 Like/a.png")) == nil)
        #expect(capabilities.enrichment.matchingItemIDs(forWords: ["hello"]).isEmpty)
        #expect(capabilities.enrichment.proOnlyOCRMatchCount(forWords: ["hello"], excluding: []) == 0)
        #expect(try capabilities.license.activate(key: "ULB1.a.b") == .openSource)
        try capabilities.license.clear()
    }
}
