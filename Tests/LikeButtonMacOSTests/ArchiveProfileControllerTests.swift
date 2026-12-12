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
        let history = fixture.history
        let nextStore = next.store
        let trash = fixture.temporary.directory
        let store = ItemStore(rootDirectory: fixture.temporary.store.rootDirectory, moveToTrash: { folder in
            guard !Thread.isMainThread else {
                Issue.record("A setup moved a folder to Trash on the UI thread")
                throw CocoaError(.userCancelled)
            }
            DispatchQueue.main.sync {
                if catalog.store.rootDirectory != nextStore.rootDirectory {
                    let nextSession = StoreSession(store: nextStore, indexing: NoOpStoreIndexer())
                    catalog.open(nextSession)
                    history.open(nextSession)
                }
            }
            let destination = trash.appending(path: UUID().uuidString)
            try FileManager.default.moveItem(at: folder, to: destination)
            return destination
        })
        let current = StoreSession(store: store, indexing: NoOpStoreIndexer())
        catalog.open(current)
        history.open(current)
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

    @Test func aSetupDoesNotAnswerOrResetTheSeparateRecordingNotice() async throws {
        let fixture = try makeFixture()
        defer {
            fixture.clipboardOrigin.stop()
            fixture.cleanupPreferences()
        }
        let manual = try #require(ArchiveProfile.profile(identifiedBy: "manual-vault"))
        let visual = try #require(ArchiveProfile.profile(identifiedBy: "visual-library"))
        #expect(await fixture.controller.apply(manual))
        #expect(!fixture.recordingController.showsNotice)
        fixture.recordingController.keepRecording()
        #expect(!fixture.preferences.hasAnsweredRecordingNotice)
        #expect(await fixture.controller.apply(visual))
        #expect(fixture.recordingController.showsNotice)
        fixture.recordingController.keepRecording()
        #expect(fixture.preferences.hasAnsweredRecordingNotice)
        #expect(fixture.recordingController.choice == visual.recordingChoice)
        #expect(await fixture.controller.apply(manual))
        #expect(await fixture.controller.apply(visual))
        #expect(!fixture.recordingController.showsNotice)
    }

    @Test func everySetupCanBeAppliedAndDeliberatelyReappliedAfterCustomization() async throws {
        let fixture = try makeFixture()
        defer {
            fixture.clipboardOrigin.stop()
            fixture.cleanupPreferences()
        }
        let controller = fixture.controller
        let state = GettingStartedState()
        let settings = fixture.temporary.settings
        try settings.mutate {
            $0.captureBar.setHostPolicy(.excluded, for: "retained.example")
            $0.discordSaveEmoji = "🌊"
        }
        let custom = try #require(fixture.catalog.addReaction())
        let folder = fixture.temporary.store.folder(of: custom)
        let file = folder.appending(path: "Keep this.txt")
        let data = Data("A note from Finder".utf8)
        try data.write(to: file)
        #expect(ArchiveProfile.all.count == 7)
        for profile in ArchiveProfile.all {
            state.select(profile, using: controller)
            #expect(state.pendingProfile == profile)
            await state.application?.value
            let saved = try settings.readForMutation()
            #expect(saved.recordingChoice == profile.recordingChoice)
            #expect(saved.symbolStyle == profile.symbolStyle)
            #expect(saved.captureBar.hostRules == ["retained.example": .excluded])
            #expect(saved.discordSaveEmoji == "🌊")
            #expect(saved.notesClipboardOrigin == profile.notesClipboardOrigin)
            #expect(fixture.buttonVisibleBox.value == profile.showsFloatingButton)
            #expect(fixture.history.layout == profile.historyLayout)
            #expect(fixture.history.grouping == profile.historyGrouping)
            #expect(fixture.catalog.reactions.contains(custom))
            #expect(try Data(contentsOf: file) == data)
            #expect(controller.retryProfile == nil)
            fixture.recordingController.isRecording.toggle()
            let reopened = GettingStartedState()
            #expect(reopened.selectedProfileID(using: controller) == profile.id)
            #expect(fixture.recordingController.isRecording != profile.recordingChoice.isRecording)
            reopened.select(profile, using: controller)
            await reopened.application?.value
            #expect(fixture.recordingController.choice == profile.recordingChoice)
        }
    }

    @Test func returningToTheRunningChoiceCoalescesClicksAndPreservesANewerOffer() async throws {
        let fixture = try makeFixture()
        defer {
            fixture.clipboardOrigin.stop()
            fixture.cleanupPreferences()
        }
        await fixture.history.waitUntilShown()
        let first = try #require(ArchiveProfile.profile(identifiedBy: "visual-library"))
        let other = try #require(ArchiveProfile.profile(identifiedBy: "manual-vault"))
        let state = GettingStartedState(offeredProfile: first)
        let controller = fixture.controller
        var notifications = 0
        fixture.catalog.observe { [weak controller] in
            guard let controller else { return }
            notifications += 1
            if notifications == 1 {
                state.select(other, using: controller)
                state.select(first, using: controller)
                state.select(first, using: controller)
                state.offeredProfile = first
            }
        }
        state.select(first, using: controller)
        await state.application?.value
        await fixture.history.waitUntilShown()
        #expect(notifications == 1)
        #expect(controller.activeProfile == first)
        #expect(state.offeredProfile == first)
        #expect(state.pendingProfile == nil)
    }

    @Test func failedSettingsWriteCanBeRetriedWithoutLosingOrResurrectingBindings() async throws {
        let fixture = try makeFixture()
        defer {
            fixture.clipboardOrigin.stop()
            fixture.cleanupPreferences()
        }
        await fixture.history.waitUntilShown()
        let store = fixture.temporary.store
        let settings = fixture.temporary.settings
        let kept = try #require(fixture.catalog.reactions.first)
        let removed = try #require(fixture.catalog.reactions.last)
        _ = try store.save(Capture(content: .text("Do not remove")), reaction: kept, method: .drop)
        let destination = DiscordWebhookDestination(name: "Fixture", createdAt: Date(timeIntervalSince1970: 123))
        try settings.mutate {
            $0.discordWebhooks = [destination]
            _ = $0.setWebhookBinding(destination.id, for: kept, in: store)
            _ = $0.setWebhookBinding(destination.id, for: removed, in: store)
        }
        let before = try settings.readForMutation()
        #expect(before.webhookDestination(for: kept, in: store) == destination)
        #expect(before.webhookDestination(for: removed, in: store) == destination)
        let previous = try Data(contentsOf: settings.file)
        let broken = Data("not valid settings".utf8)
        try broken.write(to: settings.file, options: .atomic)
        let manual = try #require(ArchiveProfile.profile(identifiedBy: "manual-vault"))
        let controller = fixture.controller
        #expect(await controller.apply(manual) == false)
        #expect(controller.lastAppliedProfileID == nil)
        #expect(controller.lastOutcome?.contains("Reactions updated") == true)
        #expect(fixture.catalog.reaction(removed.id) == nil)
        #expect(try Data(contentsOf: settings.file) == broken)
        let retry = try #require(controller.retryProfile)
        #expect(retry == manual)
        try previous.write(to: settings.file, options: .atomic)
        #expect(await controller.apply(retry))
        #expect(controller.retryProfile == nil)
        let saved = try settings.readForMutation()
        #expect(saved.webhookDestination(for: kept, in: store) == destination)
        #expect(saved.webhookDestination(for: removed, in: store) == nil)
        #expect(saved.recordingChoice == manual.recordingChoice)
    }

    @Test func aSetupInvalidatesAnOlderScanAndDoesNotFollowAQueuedChangeIntoAnotherArchive() async throws {
        let fixture = try makeFixture()
        defer {
            fixture.clipboardOrigin.stop()
            fixture.cleanupPreferences()
        }
        let history = fixture.history
        await history.waitUntilShown()
        let id = history.sessionID
        let revision = try #require(await history.settledScanRevision(for: id))
        let manual = try #require(ArchiveProfile.profile(identifiedBy: "manual-vault"))
        #expect(await fixture.controller.apply(manual))
        #expect(!history.acceptsScan(sessionID: id, revision: revision))
        let newRevision = try #require(await history.settledScanRevision(for: id))
        #expect(history.acceptsScan(sessionID: id, revision: newRevision))

        let next = try TemporaryStore()
        let session = StoreSession(store: next.store, indexing: NoOpStoreIndexer())
        let original = next.store.reactions()
        let (pending, gate) = AsyncStream<Void>.makeStream()
        history.enqueueUserMutation { for await _ in pending { break } }
        let profile = try #require(ArchiveProfile.profile(identifiedBy: "visual-library"))
        let (started, ready) = AsyncStream<Void>.makeStream()
        let queued = Task { @MainActor in
            ready.yield()
            return await fixture.controller.apply(profile)
        }
        for await _ in started { break }
        fixture.catalog.open(session)
        history.open(session)
        gate.finish()
        #expect(await queued.value == false)
        #expect(fixture.controller.activeProfile == manual)
        #expect(next.store.reactions() == original)
        #expect(fixture.controller.lastOutcome?.contains("archive changed") == true)
    }

    @Test func changingArchivesWhileTheSettingsLockIsBusyDoesNotChangeRecording() async throws {
        let fixture = try makeFixture()
        defer {
            fixture.clipboardOrigin.stop()
            fixture.cleanupPreferences()
        }
        await fixture.history.waitUntilShown()
        let next = try TemporaryStore()
        let store = fixture.temporary.store
        let settings = fixture.temporary.settings
        try settings.mutate { $0.recordsExternalReactions = true }
        let (held, ready) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let lock = Task.detached {
            defer { ready.finish() }
            try FileLock.withLock(at: settings.lockURL) {
                ready.yield()
                _ = release.wait(timeout: .now() + 5)
            }
        }
        for await _ in held { break }
        defer { release.signal() }
        let manual = try #require(ArchiveProfile.profile(identifiedBy: "manual-vault"))
        let state = GettingStartedState()
        state.select(manual, using: fixture.controller)
        let deadline = ContinuousClock.now + .seconds(3)
        while store.reactions().first?.id != manual.reactionSet.entries.first?.id, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(store.reactions().first?.id == manual.reactionSet.entries.first?.id)
        #expect(state.pendingProfile == manual)
        let nextSession = StoreSession(store: next.store, indexing: NoOpStoreIndexer())
        fixture.catalog.open(nextSession)
        fixture.history.open(nextSession)
        release.signal()
        try await lock.value
        await state.application?.value
        #expect(settings.read().recordsExternalReactions)
        #expect(fixture.controller.lastAppliedProfileID == nil)
        #expect(fixture.controller.retryProfile == nil)
        #expect(fixture.controller.lastOutcome?.contains("archive changed") == true)
        #expect(next.store.reactions() == Reaction.standard)
    }

    @Test func closingWhileASaveIsPendingKeepsTheClickAndReopeningRespectsManualChanges() async throws {
        let fixture = try makeFixture()
        defer {
            fixture.clipboardOrigin.stop()
            fixture.cleanupPreferences()
        }
        let window = GettingStartedWindow(
            catalog: fixture.catalog, chooseReactions: {},
            connection: BrowserConnection(settings: fixture.temporary.settings, registration: .noBrowserFound) { .init() },
            recording: fixture.recordingController,
            storeLocation: StoreLocationController(
                directory: fixture.temporary.store.rootDirectory,
                setting: StoreLocationSetting(settings: fixture.temporary.settings)
            ),
            profileController: fixture.controller, showSettings: { _ in }, showHistory: {}
        )
        defer { window.close() }
        let content = try #require(window.contentView)
        let size = content.fittingSize
        await fixture.history.waitUntilShown()
        for profile in ArchiveProfile.all {
            window.state.select(profile, using: fixture.controller)
            #expect(window.state.pendingProfile == profile)
            window.close()
            await window.state.application?.value
            #expect(fixture.controller.activeProfile == profile)
            #expect(fixture.history.isButtonVisible == profile.showsFloatingButton)
            let visible = fixture.history.isButtonVisible
            let guidance = LocalSave.instruction(buttonVisible: visible)
            #expect(guidance.contains(visible ? "Drop a file" : "Save Clipboard As"))
            fixture.preferences.isButtonVisible.toggle()
            let before = fixture.recordingController.choice
            window.reopen(offering: nil)
            content.layoutSubtreeIfNeeded()
            #expect(content.fittingSize == size)
            #expect(window.state.pendingProfile == nil)
            #expect(fixture.history.isButtonVisible != visible)
            #expect(LocalSave.instruction(buttonVisible: fixture.history.isButtonVisible) != guidance)
            #expect(fixture.recordingController.choice == before)
        }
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
