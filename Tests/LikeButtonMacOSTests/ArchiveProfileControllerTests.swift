import AppKit
import Foundation
import Testing
@testable import LikeButtonCore
@testable import LikeButtonHost
@testable import LikeButtonMacOS

@MainActor
@Suite struct ArchiveProfileControllerTests {
    private func makeFixture() throws -> (
        temporary: TemporaryStore,
        preferences: Preferences,
        cleanupPreferences: () -> Void,
        catalog: ReactionCatalog,
        clickController: ClickController,
        buttonOrientation: OrientationController,
        recordingController: RecordingController,
        clipboardOrigin: ClipboardOriginController,
        history: History,
        controller: ArchiveProfileController,
        buttonVisibleBox: Box<Bool>
    ) {
        let temporary = try TemporaryStore()
        let (preferences, cleanupPreferences) = try temporaryPreferences()
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let captureController = CaptureController(store: temporary.store)
        let clickController = ClickController(preferences: preferences, captureController: captureController)
        let buttonOrientation = OrientationController.button(preferences)
        let captureBar = CaptureBarController(settings: temporary.settings)
        let recordingController = RecordingController(settings: temporary.settings, preferences: preferences)
        let clipboardOrigin = ClipboardOriginController(settings: temporary.settings)
        let history = History(store: temporary.store, catalog: catalog, preferences: preferences)
        let buttonVisibleBox = Box(preferences.isButtonVisible)
        let controller = ArchiveProfileController(
            catalog: catalog,
            clickController: clickController,
            buttonOrientation: buttonOrientation,
            captureBar: captureBar,
            recordingController: recordingController,
            clipboardOrigin: clipboardOrigin,
            history: history,
            preferences: preferences,
            setButtonVisible: { visible in
                buttonVisibleBox.value = visible
                preferences.isButtonVisible = visible
            }
        )
        return (
            temporary, preferences, cleanupPreferences, catalog, clickController, buttonOrientation,
            recordingController, clipboardOrigin, history, controller, buttonVisibleBox
        )
    }

    @Test func applyingProfilesUpdatesAllSubsystemsAndPreservesNonEmptyAndCustomFolders() throws {
        let fixture = try makeFixture()
        defer {
            fixture.clipboardOrigin.stop()
            fixture.cleanupPreferences()
        }

        // Seed an item under "Like" and create a custom reaction so non-destructive guarantees are exercised.
        let likeReaction = try #require(fixture.catalog.reactions.first { $0.id == "thumbs-up" })
        _ = try fixture.temporary.store.save(Capture(content: .text("Saved note")), reaction: likeReaction, method: .drop)
        let customReaction = try #require(fixture.catalog.addReaction())
        fixture.catalog.reload()

        let developer = try #require(ArchiveProfile.profile(identifiedBy: "developer-memory"))
        #expect(fixture.controller.apply(developer))
        #expect(fixture.controller.lastAppliedProfileID == developer.id)
        #expect(fixture.preferences.lastAppliedProfileID == developer.id)
        #expect(fixture.buttonVisibleBox.value == false)
        #expect(fixture.preferences.isButtonVisible == false)
        #expect(fixture.catalog.symbolStyle == .icons)
        #expect(fixture.clickController.clickAction == .showHistory)
        #expect(fixture.buttonOrientation.orientation == .horizontal)
        #expect(fixture.recordingController.isRecording == true)
        #expect(fixture.recordingController.includes(.starOnGitHub))
        #expect(!fixture.recordingController.includes(.saveOnPinterest))
        #expect(fixture.clipboardOrigin.isNoting == true)
        #expect(fixture.history.layout == .list)
        #expect(fixture.history.grouping == .day)
        #expect(fixture.history.itemSize == .standard)
        #expect(fixture.catalog.reactions.contains(where: { $0.id == likeReaction.id }))
        #expect(fixture.catalog.reactions.contains(where: { $0.id == customReaction.id }))

        let visual = try #require(ArchiveProfile.profile(identifiedBy: "visual-library"))
        try fixture.temporary.settings.mutate { $0.captureBar.setHostPolicy(.excluded, for: "custom.example") }
        #expect(fixture.controller.apply(visual))
        #expect(fixture.buttonVisibleBox.value == true)
        #expect(fixture.buttonOrientation.orientation == .vertical)
        #expect(fixture.temporary.settings.read().captureBar.orientation == .vertical)
        #expect(fixture.temporary.settings.read().captureBar.availability == .contentOnly)
        #expect(fixture.temporary.settings.read().captureBar.hostRules == ["custom.example": .excluded])
        #expect(fixture.history.layout == .grid)
        #expect(fixture.history.grouping == .site)
        #expect(fixture.history.itemSize == HistoryItemSize(100))
        #expect(fixture.clipboardOrigin.isNoting == false)

        let research = try #require(ArchiveProfile.profile(identifiedBy: "research-queue"))
        #expect(fixture.controller.apply(research))
        #expect(fixture.clickController.clickAction == .saveClipboard)
        #expect(fixture.clipboardOrigin.isNoting == true)
        #expect(fixture.history.layout == .list)

        let manual = try #require(ArchiveProfile.profile(identifiedBy: "manual-vault"))
        #expect(fixture.controller.apply(manual))
        #expect(fixture.recordingController.isRecording == false)
        #expect(fixture.clipboardOrigin.isNoting == false)
        #expect(fixture.history.grouping == .month)

        let shopping = try #require(ArchiveProfile.profile(identifiedBy: "shopping-wishlists"))
        #expect(fixture.controller.previewSummary(for: shopping).contains("records 1 site"))
        #expect(fixture.controller.apply(shopping))
        #expect(fixture.controller.lastAppliedProfileID == shopping.id)
        #expect(fixture.catalog.symbolStyle == .icons)
        #expect(fixture.recordingController.isRecording == true)
        #expect(fixture.recordingController.includes(.saveOnPinterest))
        #expect(!fixture.recordingController.includes(.likeOnX))
        #expect(fixture.temporary.settings.read().captureBar.siteScope == .allSites)
        #expect(fixture.temporary.settings.read().captureBar.availability == .contentOnly)
        #expect(fixture.clipboardOrigin.isNoting == true)
        #expect(fixture.history.layout == .grid)
        #expect(fixture.history.grouping == .site)
        let reactionIdentifiers = Set(fixture.catalog.reactions.map(\.id))
        #expect(Set(["to-buy", "gift-ideas", "inspiration", "home", "receipts"]).isSubset(of: reactionIdentifiers))
    }

    @Test func aProfileWhoseReactionsCannotBeMadeChangesNothingAndSaysWhy() throws {
        let fixture = try makeFixture()
        defer {
            fixture.clipboardOrigin.stop()
            fixture.cleanupPreferences()
        }
        let root = fixture.temporary.store.rootDirectory.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root) }
        let layout = fixture.history.layout
        let clickAction = fixture.clickController.clickAction

        let developer = try #require(ArchiveProfile.profile(identifiedBy: "developer-memory"))
        #expect(!fixture.controller.apply(developer))
        #expect(fixture.controller.lastOutcome?.hasPrefix("\(developer.title) was not applied: ") == true)
        #expect(fixture.controller.lastAppliedProfileID == nil)
        #expect(fixture.history.layout == layout)
        #expect(fixture.clickController.clickAction == clickAction)
    }

    @Test func offeringProfileInGettingStartedDoesNotMutateUntilApplied() throws {
        let fixture = try makeFixture()
        defer {
            fixture.clipboardOrigin.stop()
            fixture.cleanupPreferences()
        }

        let offered = try #require(ArchiveProfile.profile(identifiedBy: "manual-vault"))
        let connection = BrowserConnection(settings: fixture.temporary.settings, registration: .registered(["Google Chrome"])) {
            BrowserIntegration.Installation()
        }
        let window = GettingStartedWindow(
            catalog: fixture.catalog,
            chooseReactions: {},
            connection: connection,
            recording: fixture.recordingController,
            storeLocation: StoreLocationController(
                directory: fixture.temporary.store.rootDirectory,
                setting: StoreLocationSetting(settings: fixture.temporary.settings)
            ),
            profileController: fixture.controller,
            offeredProfile: offered
        )
        defer { window.close() }
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()

        #expect(content.fittingSize.width == GettingStartedView.width)
        #expect(fixture.controller.lastAppliedProfileID == nil)
        #expect(fixture.recordingController.isRecording == true)
        #expect(fixture.catalog.symbolStyle == .emoji)

        let preview = fixture.controller.previewSummary(for: offered)
        #expect(preview.contains("turns site recording off"))
    }
}

private final class Box<T> {
    var value: T
    init(_ value: T) { self.value = value }
}
