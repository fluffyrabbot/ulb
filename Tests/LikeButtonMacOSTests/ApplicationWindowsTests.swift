import AppKit
import Observation
import os
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

@MainActor
@Suite struct ApplicationWindowsTests {
    @Test func buttonVisibilityDefaultsToTrueAndPersistsAcrossToggles() throws {
        let temporary = try TemporaryStore()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }

        #expect(preferences.isButtonVisible == true)

        let parts = ApplicationParts(
            storeDirectory: temporary.store.rootDirectory,
            settings: temporary.settings,
            preferences: preferences
        )
        defer { parts.stop() }
        let windows = ApplicationWindows(parts: parts)

        windows.installPanel(contextMenu: nil)
        #expect(windows.isButtonVisible == true)

        let changed = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            #expect(parts.history.isButtonVisible)
        } onChange: {
            changed.withLock { $0 = true }
        }
        windows.toggleButton()
        #expect(changed.withLock { $0 })
        #expect(!parts.history.isButtonVisible)
        #expect(windows.isButtonVisible == false)
        #expect(preferences.isButtonVisible == false)
        #expect(Preferences(defaults: preferences.defaults).isButtonVisible == false)

        // A fresh ApplicationWindows created with persisted false keeps the button hidden.
        let relaunched = ApplicationWindows(parts: parts)
        relaunched.installPanel(contextMenu: nil)
        #expect(relaunched.isButtonVisible == false)

        relaunched.toggleButton()
        #expect(relaunched.isButtonVisible == true)
        #expect(preferences.isButtonVisible == true)
    }

    @Test func aLocalDropAndHiddenButtonClipboardSaveCanBeFoundInHistoryAndFinder() async throws {
        let temporary = try TemporaryStore()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        var revealed: [[URL]] = []
        let desktop = Desktop(revealInFinder: { revealed.append($0) })
        let parts = ApplicationParts(
            storeDirectory: temporary.store.rootDirectory, settings: temporary.settings, preferences: preferences, desktop: desktop
        )
        defer { parts.stop() }
        let windows = ApplicationWindows(parts: parts)
        await parts.history.waitUntilShown()
        let reaction = try #require(parts.catalog.buttonReactions.first)
        let originalChoice = parts.recordingController.choice
        let file = temporary.directory.appending(path: "Sample.txt")
        try Data("From a local drop".utf8).write(to: file)
        let drop = temporaryPasteboard([(.fileURL, Data(file.absoluteString.utf8))])
        let clipboard = temporaryPasteboard([(.string, Data("From a local clipboard".utf8))])
        defer {
            drop.releaseGlobally()
            clipboard.releaseGlobally()
        }
        let saved = await parts.captureController.save(
            contentsOf: drop, reaction: reaction, method: .drop, application: nil
        ).value
        #expect(saved.count == 1)
        await parts.history.waitUntilShown()
        #expect(parts.history.visibleItemIDs == saved.map(\.id))
        windows.setButtonVisible(false)
        #expect(!parts.history.isButtonVisible)
        #expect(parts.captureController.saveClipboard(clipboard, under: reaction) == .saved)
        #expect(parts.captureController.saveClipboard(clipboard, under: reaction) == .alreadySaved)
        await parts.captureController.waitForPendingSaves()
        await parts.history.waitUntilShown()
        let items = parts.history.visibleItems
        #expect(items.count == 2)
        #expect(Set(items.map(\.id)).count == 2)
        for item in items {
            let url = parts.store.fileURL(of: item)
            HistoryActions.showInFinder([item], in: parts.history)
            #expect(revealed.last == [url])
            #expect(FileManager.default.fileExists(atPath: url.path))
            #expect(url.deletingLastPathComponent().standardizedFileURL == parts.store.folder(of: reaction).standardizedFileURL)
        }
        parts.storeLocation.showInFinder()
        #expect(revealed.last == [parts.store.rootDirectory])
        #expect(parts.recordingController.choice == originalChoice)
    }

    @Test func firstLaunchShowsGettingStartedWithoutHijackingWithReactionPicker() throws {
        let temporary = try TemporaryStore()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }

        let parts = ApplicationParts(
            storeDirectory: temporary.store.rootDirectory,
            settings: temporary.settings,
            preferences: preferences
        )
        defer { parts.stop() }
        let windows = ApplicationWindows(parts: parts)

        windows.showGettingStartedAtFirstLaunch()
        #expect(preferences.hasShownGettingStarted == true)
        #expect(windows.gettingStartedWindow?.isVisible == true)
        #expect(windows.reactionPickerWindow == nil)
        #expect(windows.gettingStartedWindow?.state.isReturningUser == false)
        windows.gettingStartedWindow?.close()
        windows.showGettingStartedAtFirstLaunch()
        #expect(windows.gettingStartedWindow?.isVisible == false)
        #expect(preferences.lastAppliedProfileID == nil)
        #expect(!preferences.hasAnsweredRecordingNotice)
    }

    @Test func doneClosesSetupWithoutAnsweringTheRecordingNotice() async throws {
        let temporary = try TemporaryStore()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let parts = ApplicationParts(
            storeDirectory: temporary.store.rootDirectory, settings: temporary.settings, preferences: preferences
        )
        defer { parts.stop() }
        let windows = ApplicationWindows(parts: parts)
        windows.showGettingStartedAtFirstLaunch()
        let window = try #require(windows.gettingStartedWindow)
        let choice = parts.recordingController.choice
        #expect(parts.recordingController.showsNotice)
        #expect(window.isVisible)
        #expect(window.state.page == .setup)
        // Stepping through Setup -> Browser -> Start Saving -> Done with Return never answers the recording notice.
        try pressKey("\r", keyCode: 36, in: window)
        try await Task.sleep(for: .milliseconds(50))
        #expect(window.state.page == .browser)
        #expect(window.isVisible)
        try pressKey("\r", keyCode: 36, in: window)
        try await Task.sleep(for: .milliseconds(50))
        #expect(window.state.page == .finish)
        #expect(window.isVisible)
        try pressKey("\r", keyCode: 36, in: window)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!window.isVisible)
        #expect(preferences.hasShownGettingStarted)
        #expect(!preferences.hasAnsweredRecordingNotice)
        #expect(parts.recordingController.choice == choice)
        windows.showGettingStarted()
        #expect(window.state.page == .setup)
        #expect(parts.recordingController.showsNotice)
        window.close()
    }

    @Test func aReturningUserCanReopenAndPreviewASetupWithoutChangingTheArchiveOrRecording() async throws {
        let temporary = try TemporaryStore()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        preferences.hasShownGettingStarted = true
        preferences.lastAppliedProfileID = "developer-memory"
        preferences.isButtonVisible = false
        preferences.hasAnsweredRecordingNotice = true
        try temporary.settings.mutate {
            $0.recordsExternalReactions = false
            $0.captureBar.setHostPolicy(.excluded, for: "private.example")
        }
        let reaction = try #require(temporary.store.reactions().first)
        let saved = try temporary.store.save(Capture(content: .text("Existing document")), reaction: reaction, method: .drop)
        let parts = ApplicationParts(
            storeDirectory: temporary.store.rootDirectory,
            settings: temporary.settings,
            preferences: Preferences(defaults: preferences.defaults)
        )
        defer { parts.stop() }
        await parts.history.waitUntilShown()
        let before = try Data(contentsOf: temporary.settings.file)
        let windows = ApplicationWindows(parts: parts)
        windows.showGettingStartedAtFirstLaunch()
        #expect(windows.gettingStartedWindow == nil)
        windows.showGettingStarted()
        let window = try #require(windows.gettingStartedWindow)
        defer { window.close() }
        #expect(window.state.isReturningUser)
        window.close()
        let offer = try #require(ArchiveProfile.profile(identifiedBy: "visual-library"))
        windows.showGettingStarted(offering: offer)
        #expect(windows.gettingStartedWindow === window)
        #expect(window.state.offeredProfile == offer)
        #expect(window.state.pendingProfile == nil)
        #expect(preferences.lastAppliedProfileID == "developer-memory")
        #expect(!preferences.isButtonVisible)
        #expect(!parts.recordingController.isRecording)
        #expect(try Data(contentsOf: temporary.settings.file) == before)
        #expect(parts.history.visibleItemIDs == [saved.id])
    }

    @Test func gettingStartedSampleSaveCreatesOrdinaryFileAndRevealsItInFinder() async throws {
        let temporary = try TemporaryStore()
        try temporary.store.prepareReactions()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        var revealed: [[URL]] = []
        let desktop = Desktop(revealInFinder: { revealed.append($0) })
        let parts = ApplicationParts(
            storeDirectory: temporary.store.rootDirectory,
            settings: temporary.settings,
            preferences: preferences,
            desktop: desktop
        )
        defer { parts.stop() }
        await parts.history.waitUntilShown()
        let reaction = try #require(parts.catalog.buttonReactions.first)

        let windows = ApplicationWindows(parts: parts)
        windows.showGettingStarted()
        let liveWindow = try #require(windows.gettingStartedWindow)
        defer { liveWindow.close() }
        liveWindow.state.page = .finish
        #expect(liveWindow.state.saveSampleItemHandler != nil)
        #expect(liveWindow.state.revealFileHandler != nil)
        _ = try render(liveWindow, named: "getting-started-finish-before-sample")

        let confirmation = try #require(liveWindow.state.saveSampleItem())
        #expect(liveWindow.state.savedSample == confirmation)
        #expect(liveWindow.state.sampleSaveError == nil)
        #expect(confirmation.reactionTitle == reaction.title)
        #expect(FileManager.default.fileExists(atPath: confirmation.fileURL.path))
        #expect(confirmation.fileURL.deletingLastPathComponent().standardizedFileURL == parts.store.folder(of: reaction).standardizedFileURL)
        await parts.history.waitUntilShown()
        #expect(parts.history.items.count == 1)

        liveWindow.state.revealSavedSample()
        #expect(revealed.last == [confirmation.fileURL])
        _ = try render(liveWindow, named: "getting-started-finish-after-sample")

        // Verify error surfacing when saving throws.
        let failingState = GettingStartedState()
        failingState.saveSampleItemHandler = { throw CocoaError(.fileWriteNoPermission) }
        #expect(failingState.saveSampleItem() == nil)
        #expect(failingState.sampleSaveError?.contains("Couldn’t save a sample item.") == true)
    }

    @Test func switchStoreRebindsPartsInProcessWithoutRelaunch() async throws {
        let first = try TemporaryStore()
        let second = try TemporaryStore()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }

        let firstLike = try #require(first.store.reactions().first)
        _ = try first.store.save(Capture(content: .text("in first store")), reaction: firstLike, method: .drop)
        let secondLike = try #require(second.store.reactions().first)
        _ = try second.store.save(Capture(content: .text("in second store")), reaction: secondLike, method: .drop)

        let parts = ApplicationParts(
            storeDirectory: first.store.rootDirectory,
            settings: first.settings,
            preferences: preferences
        )
        defer { parts.stop() }
        await parts.session.waitUntilIdle()
        #expect(parts.history.items.map(\.payload) == [.text("in first store")])

        parts.switchStore(to: second.store.rootDirectory)
        #expect(parts.store.rootDirectory == second.store.rootDirectory)
        #expect(parts.storeLocation.directory == second.store.rootDirectory)
        #expect(parts.catalog.store.rootDirectory == second.store.rootDirectory)
        #expect(parts.captureController.store.rootDirectory == second.store.rootDirectory)
        #expect(parts.history.store.rootDirectory == second.store.rootDirectory)
        for _ in 0..<80 where parts.history.items.map(\.payload) != [.text("in second store")] {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(parts.history.items.map(\.payload) == [.text("in second store")])
    }

    /// The warm MCP server follows the license while the application runs: a license that
    /// unlocks context packs starts the one configured, and losing it stops the server.
    @Test func activatingTheLicenseStartsTheWarmServerAndDeactivatingItStopsIt() async throws {
        let temporary = try TemporaryStore()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let license = StubLicenseProvider(isConfigured: true, status: .unlicensed, onPreview: { _ in .unlicensed })
        let port = try unusedLocalPort()
        let parts = ApplicationParts(
            storeDirectory: temporary.store.rootDirectory,
            settings: temporary.settings,
            preferences: preferences,
            capabilities: ProCapabilities(license: license, contextPacks: LicensedContextPacks(license: license, port: port))
        )
        defer { parts.stop() }
        #expect(parts.activeWarmMCPPort == nil)

        license.setStatus(.licensed(edition: "v2", email: nil))
        for _ in 0..<40 where parts.activeWarmMCPPort == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(parts.activeWarmMCPPort == port)

        license.setStatus(.unlicensed)
        for _ in 0..<40 where parts.activeWarmMCPPort != nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(parts.activeWarmMCPPort == nil)
    }

    @Test func proCapabilitiesAndSettingsPassThroughToHistoryAndSettingsControllers() async throws {
        let temporary = try TemporaryStore()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }

        let enrichment = StubEnrichmentReader()
        let indexer = StubStoreIndexer()
        let license = StubLicenseProvider(
            isConfigured: true,
            status: .licensed(edition: "v1", email: "buyer@example.com"),
            onPreview: { _ in .licensed(edition: "v1", email: "buyer@example.com") }
        )
        let markdownExport = StubMarkdownExporter(isAvailable: true)
        let capabilities = ProCapabilities(
            enrichment: enrichment,
            indexing: indexer,
            license: license,
            markdownExport: markdownExport
        )

        let parts = ApplicationParts(
            storeDirectory: temporary.store.rootDirectory,
            settings: temporary.settings,
            preferences: preferences,
            capabilities: capabilities
        )
        defer { parts.stop() }

        // The window asks the application's one set of features, made of these engines.
        #expect(parts.history.features === parts.features)
        #expect((parts.features.capabilities.license as AnyObject) === license)
        #expect((parts.history.enrichment as AnyObject) === enrichment)
        #expect((parts.history.indexing as AnyObject) === indexer)
        #expect((parts.history.markdownExport as AnyObject) === markdownExport)
        #expect(parts.features.licenseStatus == .licensed(edition: "v1", email: "buyer@example.com"))

        // A license change reaches the window through them.
        let initialGeneration = parts.history.enrichmentGeneration
        license.setStatus(.unlicensed)
        for _ in 0..<40 where parts.features.licenseStatus != .unlicensed {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(parts.features.licenseStatus == .unlicensed)
        #expect(parts.history.enrichmentGeneration > initialGeneration)

        let windows = ApplicationWindows(parts: parts)
        windows.showSettings(at: .archive)
        defer { windows.settingsWindow?.close() }

        #expect(windows.settingsWindow?.pane == .archive)
        #expect(windows.settingsWindow?.title == "Import & Export")
        let archiveController = try #require(windows.archiveSettingsController)
        #expect(archiveController.features === parts.features)
        #expect((archiveController.indexing as AnyObject) === indexer)
        #expect(archiveController.features.isMarkdownExportAvailable)

        let updatedIndexStatus = StoreIndexStatus(
            isIndexing: true,
            catalogItemCount: 5,
            ocrIndexedCount: 3,
            pendingOCRCount: 2,
            linkIndexedCount: 1,
            pendingLinkCount: 1
        )
        indexer.emitStatus(updatedIndexStatus)
        for _ in 0..<40 where parts.history.indexStatus != updatedIndexStatus || archiveController.indexStatus != updatedIndexStatus {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(parts.history.indexStatus == updatedIndexStatus)
        #expect(archiveController.indexStatus == updatedIndexStatus)

        #expect(archiveController.linkIndexingEnabled == false)
        archiveController.linkIndexingEnabled = true
        #expect(temporary.settings.read().linkIndexingEnabled == true)
        for _ in 0..<40 where indexer.refreshPolicyCount == 0 {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(indexer.refreshPolicyCount == 1)
    }

    @Test func applicationPartsDoesNotWireRedundantHistoryMutationReconciliation() async throws {
        let temporary = try TemporaryStore()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }

        let reactions = temporary.store.reactions()
        let firstReaction = try #require(reactions.first)
        let secondReaction = try #require(reactions.dropFirst().first)
        _ = try temporary.store.save(Capture(content: .text("optimistic note")), reaction: firstReaction, method: .drop)

        let parts = ApplicationParts(
            storeDirectory: temporary.store.rootDirectory,
            settings: temporary.settings,
            preferences: preferences
        )
        defer { parts.stop() }

        await parts.session.waitUntilIdle()
        let item = try #require(parts.history.items.first)

        try await parts.history.move([item], to: secondReaction.id)
        #expect(parts.history.items.map(\.reactionIdentifier) == [secondReaction.id])
    }

    @Test func licenseDeepLinkInOpenSourceBuildShowsInformationalAlertAndOpensGeneralSettings() throws {
        let fixture = try LicenseDeepLinkFixture(capabilities: .openSource, shouldConfirm: true)
        defer { fixture.close() }

        try fixture.open("universal-like-button://license/ULB1.open.source")

        #expect(fixture.windows.settingsWindow?.pane == .general)
        #expect(fixture.prompts.count == 1)
        guard case .unconfigured(let title, let message) = try #require(fixture.prompts.first) else {
            Issue.record("Expected unconfigured alert, got \(fixture.prompts)")
            return
        }
        #expect(fixture.prompts[0].makeAlert().alertStyle == .informational)
        #expect(title.localizedCaseInsensitiveContains("license"))
        #expect(message.localizedCaseInsensitiveContains("open-source"))
        #expect(message.localizedCaseInsensitiveContains("memorysynchub.com"))
        #expect(message.localizedCaseInsensitiveContains("Pro"))
    }

    @Test func licenseDeepLinkInvalidKeyShowsWarningWithoutEchoingRawKey() throws {
        let secretKey = "ULB1.invalid_payload_marker.signature"
        let license = StubLicenseProvider(
            isConfigured: true,
            status: .unlicensed,
            onPreview: { _ in throw StubLicenseError("The license signature is invalid.") }
        )
        let indexer = StubStoreIndexer()
        let fixture = try LicenseDeepLinkFixture(
            capabilities: ProCapabilities(indexing: indexer, license: license),
            shouldConfirm: true
        )
        defer { fixture.close() }

        try fixture.open("universal-like-button://license/\(secretKey)")

        #expect(fixture.windows.settingsWindow?.pane == .general)
        #expect(license.previewedKeys == [secretKey])
        #expect(license.activatedKeys.isEmpty)
        #expect(indexer.refreshPolicyCount == 0)
        guard case .previewFailed(let title, let message) = try #require(fixture.prompts.first) else {
            Issue.record("Expected previewFailed alert, got \(fixture.prompts)")
            return
        }
        #expect(fixture.prompts.count == 1)
        #expect(fixture.prompts[0].makeAlert().alertStyle == .warning)
        #expect(message == "The license signature is invalid.")
        #expect(!title.contains(secretKey))
        #expect(!message.contains(secretKey))
    }

    @Test func licenseDeepLinkRequiresConfirmationBeforeActivatingAndRefreshingIndexing() async throws {
        let key = "ULB1.valid_payload.signature"
        let license = StubLicenseProvider(
            isConfigured: true,
            status: .unlicensed,
            onPreview: { _ in .licensed(edition: "v1", email: "buyer@example.com") }
        )
        let indexer = StubStoreIndexer()
        let fixture = try LicenseDeepLinkFixture(
            capabilities: ProCapabilities(indexing: indexer, license: license),
            shouldConfirm: false
        )
        defer { fixture.close() }

        // Cancelling the confirmation alert must leave the license inactive.
        try fixture.open("universal-like-button://license/\(key)")
        #expect(fixture.windows.settingsWindow?.pane == .general)
        #expect(license.previewedKeys == [key])
        #expect(license.activatedKeys.isEmpty)
        #expect(license.status == .unlicensed)
        #expect(indexer.refreshPolicyCount == 0)
        guard case .confirmActivation(
            let edition, let email, let isOverwriting, _, let message, let confirmTitle
        ) = try #require(fixture.prompts.first) else {
            Issue.record("Expected confirmActivation prompt, got \(fixture.prompts)")
            return
        }
        #expect(edition == "v1")
        #expect(email == "buyer@example.com")
        #expect(isOverwriting == false)
        #expect(message.contains("v1"))
        #expect(message.contains("buyer@example.com"))
        #expect(confirmTitle == "Activate License")
        let alert = fixture.prompts[0].makeAlert()
        #expect(alert.alertStyle == .informational)
        #expect(alert.buttons.map(\.title) == ["Activate License", "Cancel"])

        // Confirming activates the key and refreshes the indexer policy.
        fixture.prompts.removeAll()
        fixture.shouldConfirm = true
        try fixture.open("universal-like-button://license/\(key)")
        #expect(license.activatedKeys == [key])
        #expect(license.status == .licensed(edition: "v1", email: "buyer@example.com"))
        for _ in 0..<40 where indexer.refreshPolicyCount == 0 {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(indexer.refreshPolicyCount == 1)
    }

    @Test func licenseDeepLinkWarnsExplicitlyBeforeOverwritingExistingLicense() async throws {
        let replacementKey = "ULB1.replacement_payload.signature"
        let license = StubLicenseProvider(
            isConfigured: true,
            status: .licensed(edition: "v1", email: "existing@example.com"),
            onPreview: { _ in .licensed(edition: "v1.1", email: "replacement@example.com") }
        )
        let indexer = StubStoreIndexer()
        let fixture = try LicenseDeepLinkFixture(
            capabilities: ProCapabilities(indexing: indexer, license: license),
            shouldConfirm: false
        )
        defer { fixture.close() }

        try fixture.open("universal-like-button://license/\(replacementKey)")
        guard case .confirmActivation(
            let edition, let email, let isOverwriting, _, let message, let confirmTitle
        ) = try #require(fixture.prompts.first) else {
            Issue.record("Expected overwrite confirmActivation prompt, got \(fixture.prompts)")
            return
        }
        #expect(edition == "v1.1")
        #expect(email == "replacement@example.com")
        #expect(isOverwriting == true)
        #expect(confirmTitle == "Replace License")
        #expect(message.contains("v1.1"))
        #expect(message.contains("replacement@example.com"))
        #expect(message.contains("existing@example.com"))
        #expect(message.localizedCaseInsensitiveContains("replace"))
        let alert = fixture.prompts[0].makeAlert()
        #expect(alert.alertStyle == .warning)
        #expect(alert.buttons.map(\.title) == ["Replace License", "Cancel"])
        #expect(license.activatedKeys.isEmpty)
        #expect(license.status == .licensed(edition: "v1", email: "existing@example.com"))

        fixture.shouldConfirm = true
        try fixture.open("universal-like-button://license/\(replacementKey)")
        #expect(license.activatedKeys == [replacementKey])
        #expect(license.status == .licensed(edition: "v1.1", email: "replacement@example.com"))
        for _ in 0..<40 where indexer.refreshPolicyCount == 0 {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(indexer.refreshPolicyCount == 1)
    }

    @Test func licenseDeepLinkActivationErrorShowsWarningWithoutEchoingRawKey() throws {
        let key = "ULB1.activate_fail_payload.signature"
        let license = StubLicenseProvider(
            isConfigured: true,
            status: .unlicensed,
            onPreview: { _ in .licensed(edition: "v1", email: nil) },
            onActivate: { _ in throw StubLicenseError("Keychain write failed.") }
        )
        let indexer = StubStoreIndexer()
        let fixture = try LicenseDeepLinkFixture(
            capabilities: ProCapabilities(indexing: indexer, license: license),
            shouldConfirm: true
        )
        defer { fixture.close() }

        try fixture.open("universal-like-button://license/\(key)")

        #expect(fixture.prompts.count == 2)
        guard case .confirmActivation(let edition, let email, _, _, let confirmMessage, _) = fixture.prompts[0] else {
            Issue.record("Expected confirmActivation prompt first, got \(fixture.prompts)")
            return
        }
        #expect(edition == "v1")
        #expect(email == nil)
        #expect(!confirmMessage.contains("nil"))
        guard case .activationFailed(let title, let message) = fixture.prompts[1] else {
            Issue.record("Expected activationFailed prompt, got \(fixture.prompts)")
            return
        }
        #expect(fixture.prompts[1].makeAlert().alertStyle == .warning)
        #expect(message == "Keychain write failed.")
        #expect(!title.contains(key))
        #expect(!message.contains(key))
        #expect(indexer.refreshPolicyCount == 0)
    }
}

@MainActor
private final class LicenseDeepLinkFixture {
    private let temporary: TemporaryStore
    private let removePreferences: () -> Void
    private let parts: ApplicationParts
    let windows: ApplicationWindows
    private let controller: ApplicationController
    var prompts: [LicensePrompt] = []
    var shouldConfirm: Bool

    init(capabilities: ProCapabilities, shouldConfirm: Bool) throws {
        self.temporary = try TemporaryStore()
        let (preferences, remove) = try temporaryPreferences()
        self.removePreferences = remove
        self.shouldConfirm = shouldConfirm
        self.parts = ApplicationParts(
            storeDirectory: temporary.store.rootDirectory,
            settings: temporary.settings,
            preferences: preferences,
            capabilities: capabilities
        )
        self.windows = ApplicationWindows(parts: parts)
        self.controller = ApplicationController(parts: parts, windows: windows)
        self.windows.presentLicensePrompt = { [weak self] prompt in
            self?.prompts.append(prompt)
            return self?.shouldConfirm ?? false
        }
    }

    func open(_ rawURL: String) throws {
        let url = try #require(URL(string: rawURL))
        controller.application(NSApplication.shared, open: [url])
    }

    func close() {
        windows.settingsWindow?.close()
        parts.stop()
        removePreferences()
    }
}

private struct StubLicenseError: Error, LocalizedError {
    let errorDescription: String?
    init(_ description: String) { self.errorDescription = description }
}

/// Context packs that a license unlocks, with the warm server turned on at `port`.
private struct LicensedContextPacks: ContextPackProviding {
    let license: StubLicenseProvider
    let port: UInt16

    var isAvailable: Bool {
        if case .licensed = license.status { return true }
        return false
    }

    func warmServerConfiguration() -> WarmMCPServerConfiguration {
        WarmMCPServerConfiguration(isEnabled: true, port: port)
    }
}

/// A port on 127.0.0.1 that nothing listens on now, as the system gives one for the asking.
private func unusedLocalPort() throws -> UInt16 {
    let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard socket >= 0 else { throw POSIXError(.EBADF) }
    defer { close(socket) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    address.sin_port = 0
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
            bind(socket, generic, length) == 0 && getsockname(socket, generic, &length) == 0
        }
    }
    guard bound else { throw POSIXError(.EADDRINUSE) }
    return UInt16(bigEndian: address.sin_port)
}

private final class StubLicenseProvider: LicenseProviding, @unchecked Sendable {
    private struct State {
        var status: LicenseStatus
        var previewedKeys: [String] = []
        var activatedKeys: [String] = []
        var observers: [UUID: @Sendable (LicenseStatus) -> Void] = [:]
    }

    let isConfigured: Bool
    private let state: OSAllocatedUnfairLock<State>
    private let onPreview: @Sendable (String) throws -> LicenseStatus
    private let onActivate: (@Sendable (String) throws -> LicenseStatus)?

    init(
        isConfigured: Bool,
        status: LicenseStatus,
        onPreview: @escaping @Sendable (String) throws -> LicenseStatus,
        onActivate: (@Sendable (String) throws -> LicenseStatus)? = nil
    ) {
        self.isConfigured = isConfigured
        self.state = OSAllocatedUnfairLock(initialState: State(status: status))
        self.onPreview = onPreview
        self.onActivate = onActivate
    }

    var status: LicenseStatus { state.withLock { $0.status } }
    var previewedKeys: [String] { state.withLock { $0.previewedKeys } }
    var activatedKeys: [String] { state.withLock { $0.activatedKeys } }

    func setStatus(_ next: LicenseStatus) {
        let observers = state.withLock { state -> [@Sendable (LicenseStatus) -> Void] in
            state.status = next
            return Array(state.observers.values)
        }
        for observer in observers {
            observer(next)
        }
    }

    func preview(key: String) throws -> LicenseStatus {
        state.withLock { $0.previewedKeys.append(key) }
        return try onPreview(key)
    }

    @discardableResult
    func activate(key: String) throws -> LicenseStatus {
        let next = if let onActivate {
            try onActivate(key)
        } else {
            try onPreview(key)
        }
        let observers = state.withLock { state -> [@Sendable (LicenseStatus) -> Void] in
            state.activatedKeys.append(key)
            state.status = next
            return Array(state.observers.values)
        }
        for observer in observers {
            observer(next)
        }
        return next
    }

    @discardableResult
    func addStatusObserver(_ observer: @escaping @Sendable (LicenseStatus) -> Void) -> UUID {
        let id = UUID()
        state.withLock { $0.observers[id] = observer }
        return id
    }

    func removeStatusObserver(_ id: UUID) {
        _ = state.withLock { $0.observers.removeValue(forKey: id) }
    }
}

private final class StubEnrichmentReader: EnrichmentReading, @unchecked Sendable {
    func ocrText(for itemID: ItemID) -> String? { nil }
    func matchingItemIDs(forWords words: [String]) -> Set<ItemID> { [] }
}

private final class StubMarkdownExporter: MarkdownExporting, @unchecked Sendable {
    let isAvailable: Bool
    init(isAvailable: Bool) { self.isAvailable = isAvailable }

    func markdown(for item: Item, reaction: Reaction, store: ItemStore, enrichment: any EnrichmentReading) -> String? {
        isAvailable ? "# Stub\n" : nil
    }

    func exportVault(
        snapshot: StoreSnapshot,
        store: ItemStore,
        enrichment: any EnrichmentReading,
        semantic: any SemanticScoring,
        to destinationDirectory: URL,
        options: MarkdownExportOptions
    ) throws -> MarkdownExportReport {
        MarkdownExportReport(writtenCount: 0, mediaCopiedCount: 0, destinationDirectory: destinationDirectory)
    }
}

private final class StubStoreIndexer: StoreIndexing, @unchecked Sendable {
    private struct State {
        var refreshCount = 0
        var status: StoreIndexStatus = .idle
        var observers: [UUID: @Sendable (StoreIndexStatus) -> Void] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    var refreshPolicyCount: Int { state.withLock { $0.refreshCount } }
    var currentStatus: StoreIndexStatus { get async { state.withLock { $0.status } } }

    func update(_ snapshot: StoreSnapshot, of store: ItemStore) async throws {}
    func pause() async {}
    func resume() async {}
    func stop() async {}
    func refreshPolicy() async {
        state.withLock { $0.refreshCount += 1 }
    }

    func emitStatus(_ next: StoreIndexStatus) {
        let observers = state.withLock { state -> [@Sendable (StoreIndexStatus) -> Void] in
            state.status = next
            return Array(state.observers.values)
        }
        for observer in observers {
            observer(next)
        }
    }

    @discardableResult
    func addStatusObserver(_ observer: @escaping @Sendable (StoreIndexStatus) -> Void) -> UUID {
        let id = UUID()
        state.withLock { $0.observers[id] = observer }
        return id
    }

    func removeStatusObserver(_ id: UUID) {
        _ = state.withLock { $0.observers.removeValue(forKey: id) }
    }
}
