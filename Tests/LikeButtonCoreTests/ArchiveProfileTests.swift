import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct ArchiveProfileTests {
    @Test func curatedProfilesAreUniqueAndValid() {
        #expect(ArchiveProfile.all.count == 7)
        let identifiers = Set(ArchiveProfile.all.map(\.id))
        #expect(identifiers.count == ArchiveProfile.all.count)

        for profile in ArchiveProfile.all {
            #expect(!profile.title.isEmpty)
            #expect(!profile.summary.isEmpty)
            #expect(!profile.behaviorSummary.isEmpty)
            #expect(!profile.reactionSet.entries.isEmpty)
            #expect(profile.reactionSet.entries.count <= Reaction.maximumCount)
        }
    }

    @Test func recordingScopesMatchEachAttitude() throws {
        let passive = try #require(ArchiveProfile.profile(identifiedBy: "passive-archive"))
        #expect(passive.recordingChoice == .everything)
        #expect(!passive.showsFloatingButton)
        #expect(passive.recordedSites == ExternalReaction.Site.allCases)

        let visual = try #require(ArchiveProfile.profile(identifiedBy: "visual-library"))
        #expect(visual.buttonOrientation == .vertical)
        #expect(visual.historyDensity == .compact)
        #expect(visual.recordingChoice.records(.saveOnPinterest))
        #expect(visual.recordingChoice.records(.bookmarkOnX))
        #expect(visual.recordingChoice.records(.saveOnBluesky))
        #expect(!visual.recordingChoice.records(.likeOnX))
        #expect(!visual.recordingChoice.records(.starOnGitHub))

        let developer = try #require(ArchiveProfile.profile(identifiedBy: "developer-memory"))
        #expect(!developer.showsFloatingButton)
        #expect(developer.notesClipboardOrigin)
        #expect(developer.historyLayout == .list)
        #expect(developer.recordingChoice.records(.starOnGitHub))
        #expect(developer.recordingChoice.records(.bookmarkOnX))
        #expect(!developer.recordingChoice.records(.saveOnPinterest))

        let manual = try #require(ArchiveProfile.profile(identifiedBy: "manual-vault"))
        #expect(!manual.recordingChoice.isRecording)
        #expect(manual.recordedSites.isEmpty)
        #expect(!manual.notesClipboardOrigin)

        let shopping = try #require(ArchiveProfile.profile(identifiedBy: "shopping-wishlists"))
        #expect(shopping.showsFloatingButton)
        #expect(shopping.notesClipboardOrigin)
        #expect(shopping.historyLayout == .grid)
        #expect(shopping.historyGrouping == .site)
        #expect(shopping.captureBar.siteScope == .allSites)
        #expect(shopping.captureBar.availability == .contentOnly)
        #expect(shopping.recordingChoice.records(.saveOnPinterest))
        #expect(!shopping.recordingChoice.records(.likeOnX))
        #expect(shopping.onboardingEmphasis == .shoppingWishlists)
    }

    @Test func urlAndFragmentCodecsRoundTripAndRejectInvalidLinks() throws {
        let basePage = try #require(URL(string: "https://example.com/ulb"))
        for profile in ArchiveProfile.all {
            let applicationURL = try #require(URL(string: profile.applicationAddress))
            #expect(ArchiveProfile.profile(fromApplicationAddress: applicationURL) == profile)
            #expect(ArchiveProfile.profileOffered(by: [applicationURL]) == profile)

            let pageURL = profile.address(onPageAt: basePage)
            #expect(pageURL.fragment == "profile=\(profile.id)")
            #expect(ArchiveProfile.profile(fromAddress: pageURL) == profile)
            #expect(ArchiveProfile.profile(fromText: profile.id) == profile)
            #expect(ArchiveProfile.profile(fromText: "  \(pageURL.absoluteString)\n") == profile)
            #expect(ArchiveProfile.profile(fromText: profile.applicationAddress) == profile)
        }

        let invalidURLs = [
            "universal-like-button://profile/unknown",
            "universal-like-button://profile/manual-vault/extra",
            "universal-like-button://set/1.0.1",
            "https://example.com/#profile=unknown",
            "https://example.com/#set=1.0.1",
        ]
        for raw in invalidURLs {
            let url = try #require(URL(string: raw))
            #expect(ArchiveProfile.profile(fromApplicationAddress: url) == nil)
            #expect(ArchiveProfile.profile(fromAddress: url) == nil)
            #expect(ArchiveProfile.profileOffered(by: [url]) == nil)
        }
        #expect(ArchiveProfile.profile(fromText: "   ") == nil)
    }
}
