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

    @Test func rapidSetupChoicesHighlightImmediatelyAndApplyOnlyTheLatestWaitingChoice() async throws {
        let fixture = try makeFixture()
        defer {
            fixture.clipboardOrigin.stop()
            fixture.cleanupPreferences()
        }
        let first = try #require(ArchiveProfile.profile(identifiedBy: "visual-library"))
        let skipped = try #require(ArchiveProfile.profile(identifiedBy: "expressive-scrapbook"))
        let last = try #require(ArchiveProfile.profile(identifiedBy: "manual-vault"))
        let state = GettingStartedState(offeredProfile: first)
        let controller = fixture.controller
        await fixture.history.waitUntilShown()
        // Queue two more clicks as the first folder edit completes, before its settings
        // have been published. The middle setup would switch the artwork to emoji.
        var queued = false
        var sawEmoji = false
        fixture.catalog.observe { [weak controller] in
            guard let controller else { return }
            if !queued {
                queued = true
                state.select(skipped, using: controller)
                state.select(last, using: controller)
                #expect(state.selectedProfileID(using: controller) == last.id)
            } else if controller.catalog.symbolStyle == .emoji {
                sawEmoji = true
            }
        }
        state.select(first, using: controller)
        #expect(state.selectedProfileID(using: controller) == first.id)
        #expect(controller.lastAppliedProfileID == nil)
        await state.application?.value
        #expect(queued)
        #expect(!sawEmoji)
        #expect(state.pendingProfile == nil)
        #expect(state.offeredProfile == nil)
        #expect(controller.activeProfile == last)
        #expect(fixture.preferences.lastAppliedProfileID == last.id)
        #expect(!fixture.recordingController.isRecording)
        #expect(!fixture.recordingController.showsNotice)
        #expect(fixture.catalog.reactions == fixture.temporary.store.reactions())
    }

    @Test func changingArchivesDuringAFolderEditDoesNotApplySettingsToTheNewArchive() async throws {
        let fixture = try makeFixture()
        defer {
            fixture.clipboardOrigin.stop()
            fixture.cleanupPreferences()
        }
        let next = try TemporaryStore()
        let catalog = fixture.catalog
        let nextStore = next.store
        let trash = fixture.temporary.directory
        let store = ItemStore(rootDirectory: fixture.temporary.store.rootDirectory, moveToTrash: { folder in
            guard !Thread.isMainThread else {
                Issue.record("A setup moved a folder to Trash on the UI thread")
                throw CocoaError(.userCancelled)
            }
            DispatchQueue.main.sync {
                if catalog.store.rootDirectory != nextStore.rootDirectory {
                    catalog.open(StoreSession(store: nextStore, indexing: NoOpStoreIndexer()))
                }
            }
            let destination = trash.appending(path: UUID().uuidString)
            try FileManager.default.moveItem(at: folder, to: destination)
            return destination
        })
        catalog.open(StoreSession(store: store, indexing: NoOpStoreIndexer()))
        let profile = try #require(ArchiveProfile.profile(identifiedBy: "manual-vault"))
        let state = GettingStartedState()
        state.select(profile, using: fixture.controller)
        await state.application?.value
        #expect(state.pendingProfile == nil)
        #expect(catalog.store.rootDirectory == next.store.rootDirectory)
        #expect(catalog.reactions == next.store.reactions())
        #expect(fixture.controller.lastAppliedProfileID == nil)
        #expect(fixture.controller.lastOutcome?.contains("archive changed") == true)
        #expect(fixture.recordingController.isRecording)
    }

    @Test func applyingProfilesUpdatesAllSubsystemsAndPreservesNonEmptyAndCustomFolders() async throws {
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
        #expect(await fixture.controller.apply(developer))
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
        #expect(await fixture.controller.apply(visual))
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
        #expect(await fixture.controller.apply(research))
        #expect(fixture.clickController.clickAction == .saveClipboard)
        #expect(fixture.clipboardOrigin.isNoting == true)
        #expect(fixture.history.layout == .list)

        let manual = try #require(ArchiveProfile.profile(identifiedBy: "manual-vault"))
        #expect(await fixture.controller.apply(manual))
        #expect(fixture.recordingController.isRecording == false)
        #expect(fixture.clipboardOrigin.isNoting == false)
        #expect(fixture.history.grouping == .month)

        let shopping = try #require(ArchiveProfile.profile(identifiedBy: "shopping-wishlists"))
        #expect(fixture.controller.previewSummary(for: shopping).contains("records 1 site"))
        #expect(await fixture.controller.apply(shopping))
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

    @Test func aProfileWhoseReactionsCannotBeMadeChangesNothingAndSaysWhy() async throws {
        let fixture = try makeFixture()
        defer {
            fixture.clipboardOrigin.stop()
            fixture.cleanupPreferences()
        }
        let previous = try #require(ArchiveProfile.profile(identifiedBy: "passive-archive"))
        #expect(await fixture.controller.apply(previous))
        await fixture.history.waitUntilShown()
        let root = fixture.temporary.store.rootDirectory.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root) }
        let layout = fixture.history.layout
        let clickAction = fixture.clickController.clickAction

        let developer = try #require(ArchiveProfile.profile(identifiedBy: "developer-memory"))
        let state = GettingStartedState(offeredProfile: developer)
        state.select(developer, using: fixture.controller)
        #expect(state.selectedProfileID(using: fixture.controller) == developer.id)
        await state.application?.value
        #expect(state.pendingProfile == nil)
        #expect(state.selectedProfileID(using: fixture.controller) == previous.id)
        #expect(state.offeredProfile == developer)
        #expect(fixture.controller.lastOutcome?.hasPrefix("\(developer.title) was not applied: ") == true)
        #expect(fixture.preferences.lastAppliedProfileID == previous.id)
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
