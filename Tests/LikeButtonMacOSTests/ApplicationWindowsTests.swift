import AppKit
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

        windows.toggleButton()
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
        windows.gettingStartedWindow?.close()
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
        parts.history.reload()
        #expect(parts.history.items.map(\.payload) == [.text("in first store")])

        parts.switchStore(to: second.store.rootDirectory)
        #expect(parts.store.rootDirectory == second.store.rootDirectory)
        #expect(parts.storeLocation.directory == second.store.rootDirectory)
        #expect(parts.catalog.store.rootDirectory == second.store.rootDirectory)
        #expect(parts.captureController.store.rootDirectory == second.store.rootDirectory)
        #expect(parts.history.store.rootDirectory == second.store.rootDirectory)
        #expect(parts.history.items.map(\.payload) == [.text("in second store")])
    }

    @Test func applicationPartsDoesNotWireRedundantHistoryMutationReconciliation() throws {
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

        #expect(parts.history.onMutationNeedsReconciliation == nil)
        parts.history.reload()
        let item = try #require(parts.history.items.first)
        var reloadCallbacks = 0
        parts.onStoreReload = { _ in reloadCallbacks += 1 }

        try parts.history.move([item], to: secondReaction.id)
        #expect(parts.history.items.map(\.reactionIdentifier) == [secondReaction.id])
        #expect(reloadCallbacks == 0)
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
        #expect(message.localizedCaseInsensitiveContains(".dmg"))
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

private final class StubLicenseProvider: LicenseProviding, @unchecked Sendable {
    private struct State {
        var status: LicenseStatus
        var previewedKeys: [String] = []
        var activatedKeys: [String] = []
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
        state.withLock {
            $0.activatedKeys.append(key)
            $0.status = next
        }
        return next
    }
}

private final class StubStoreIndexer: StoreIndexing, @unchecked Sendable {
    private let refreshCount = OSAllocatedUnfairLock(initialState: 0)
    var refreshPolicyCount: Int { refreshCount.withLock { $0 } }

    func update(_ snapshot: StoreSnapshot, of store: ItemStore) async throws {}
    func pause() async {}
    func resume() async {}
    func stop() async {}
    func refreshPolicy() async {
        refreshCount.withLock { $0 += 1 }
    }
}
