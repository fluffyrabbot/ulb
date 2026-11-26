import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct CaptureBarConfigurationTests {
    private struct Contract: Decodable {
        let siteScopes: [String]
        let availabilities: [String]
        let targetFamilies: [String]
        let modifierBehaviors: [String]
        let hostPolicies: [String]
        let availabilityPresets: [String: [String]]
        let defaultExcludedHosts: [String]
        let maximumHostRuleCount: Int
        let maximumCandidates: Int
        let defaults: CaptureBarConfiguration
    }

    private static func loadContract() throws -> Contract {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(contentsOf: repository.appending(path: "TestSupport/captureBarContract.json"))
        return try JSONDecoder().decode(Contract.self, from: data)
    }

    @Test func swiftEnumsPresetsAndDefaultsMatchSharedContractFixture() throws {
        let contract = try Self.loadContract()
        #expect(CaptureBarConfiguration.SiteScope.allCases.map(\.rawValue) == contract.siteScopes)
        #expect(CaptureBarConfiguration.Availability.allCases.map(\.rawValue) == contract.availabilities)
        #expect(CaptureBarConfiguration.TargetFamily.allCases.map(\.rawValue) == contract.targetFamilies)
        #expect(CaptureBarConfiguration.ModifierBehavior.allCases.map(\.rawValue) == contract.modifierBehaviors)
        #expect(CaptureBarConfiguration.HostPolicy.allCases.map(\.rawValue) == contract.hostPolicies)
        #expect(CaptureBarConfiguration.defaultExcludedHosts == contract.defaultExcludedHosts)
        #expect(CaptureBarConfiguration.maximumHostRuleCount == contract.maximumHostRuleCount)
        #expect(CaptureBarConfiguration.maximumCandidates == contract.maximumCandidates)
        #expect(CaptureBarConfiguration.default == contract.defaults)

        for (rawAvailability, expectedTargets) in contract.availabilityPresets {
            let availability = try #require(CaptureBarConfiguration.Availability(rawValue: rawAvailability))
            #expect(CaptureBarConfiguration.targets(for: availability).map(\.rawValue) == expectedTargets)
        }
    }

    @Test func availabilityPresetsTargetTogglingAndHostRulesBehaveDeterministically() {
        var config = CaptureBarConfiguration.default
        #expect(config.availability == .everywhere)
        #expect(config.enabledTargets == CaptureBarConfiguration.TargetFamily.allCases)

        config.setTarget(.page, enabled: false)
        #expect(config.availability == .contentOnly)
        #expect(!config.isTargetEnabled(.page))

        config.setTarget(.blocks, enabled: false)
        #expect(config.availability == .custom)

        config.setTarget(.postsAndCards, enabled: false)
        #expect(config.availability == .mediaAndSelections)

        config.setAvailability(.everywhere)
        #expect(config.enabledTargets == CaptureBarConfiguration.TargetFamily.allCases)

        // Built-in editor exclusions are suppressed unless overridden explicitly.
        #expect(!config.isHostAllowed("figma.com"))
        #expect(!config.isHostAllowed("DOCS.GOOGLE.COM."))
        #expect(config.isHostAllowed("example.com"))

        let includeFigma = config.setHostPolicy(.included, for: "Figma.com")
        #expect(includeFigma)
        #expect(config.isHostAllowed("figma.com"))
        let excludeExample = config.setHostPolicy(.excluded, for: "example.com")
        #expect(excludeExample)
        #expect(!config.isHostAllowed("example.com"))
        let clearExample = config.setHostPolicy(nil, for: "example.com")
        #expect(clearExample)
        #expect(config.isHostAllowed("example.com"))
        let invalidURLHost = config.setHostPolicy(.excluded, for: "https://example.com/path")
        #expect(!invalidURLHost)

        config.siteScope = .disabled
        #expect(!config.isHostAllowed("example.com"))
    }

    @Test func patchApplicationAndResilientDecodingPreserveValidFields() throws {
        var config = CaptureBarConfiguration.default
        config.apply(.init(
            siteScope: .integratedSitesOnly,
            availability: .contentOnly,
            orientation: .vertical,
            modifierBehavior: .requireOption,
            hostRule: .init(host: "news.ycombinator.com", policy: .excluded)
        ))
        #expect(config.siteScope == .integratedSitesOnly)
        #expect(config.availability == .contentOnly)
        #expect(config.enabledTargets == CaptureBarConfiguration.targets(for: .contentOnly))
        #expect(config.orientation == .vertical)
        #expect(config.modifierBehavior == .requireOption)
        #expect(config.hostRules == ["news.ycombinator.com": .excluded])

        let malformed = Data(#"""
        {
          "siteScope": "unknown-scope",
          "availability": "future-preset",
          "enabledTargets": ["media", "unknown-family", "links"],
          "orientation": "diagonal",
          "modifierBehavior": "future-key",
          "hostRules": {
            "Example.COM": "excluded",
            "bad/host": "excluded",
            "other.com": "unknown-policy"
          }
        }
        """#.utf8)
        let decoded = try JSONDecoder().decode(CaptureBarConfiguration.self, from: malformed)
        #expect(decoded.siteScope == .allSites)
        #expect(decoded.enabledTargets == [.media, .links])
        #expect(decoded.availability == .custom)
        #expect(decoded.orientation == .horizontal)
        #expect(decoded.modifierBehavior == .suppressWithOption)
        #expect(decoded.hostRules == ["example.com": .excluded])
    }
}
