// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import LikeButtonHost

/// The button's panel and every window the application shows: the history, the
/// settings, Getting Started, the choosing of reactions and About. It also says how
/// a save went, on the button or in an alert.
@MainActor
final class ApplicationWindows {
    private let parts: ApplicationParts
    var isClipboardShortcutAvailable = true

    private(set) var panel: ReactionPanel?
    private var historyWindow: NSWindow?
    private(set) var settingsWindow: SettingsWindow?
    private(set) var archiveSettingsController: ArchiveSettingsController?
    private(set) var gettingStartedWindow: GettingStartedWindow?
    private(set) var reactionPickerWindow: ReactionPickerWindow?
    private var isTellingOfFailedSave = false
    private var isHandlingLicensePrompt = false
    var presentLicensePrompt: @MainActor (LicensePrompt) -> Bool = { prompt in
        prompt.makeAlert().runModal() == .alertFirstButtonReturn
    }
    var presentSaveFailure: @MainActor (SaveFailure) -> Void = { failure in
        NSApplication.shared.activateRegardless()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = failure.message
        alert.informativeText = failure.explanation
        alert.runModal()
    }
    var presentDropChuteOutcome: @MainActor (DiscordDropChuteOutcome, @escaping @MainActor () -> Void) -> Void = { outcome, retry in
        guard !outcome.report.isAllConfirmed else { return }
        NSApplication.shared.activateRegardless()
        let alert = NSAlert()
        alert.alertStyle = .warning
        if outcome.report.hasDeliveryUnknown {
            alert.messageText = String(localized: "Discord delivery status is unknown for \(outcome.destination.name).", bundle: .module)
            alert.informativeText = String(localized: "Your item was saved locally, but the connection dropped after sending. Check \(outcome.destination.name) in Discord before resending.", bundle: .module)
            if outcome.report.hasUnsent { alert.addButton(withTitle: String(localized: "Retry Unsent", bundle: .module)) }
            alert.addButton(withTitle: String(localized: "Dismiss", bundle: .module))
            if alert.runModal() == .alertFirstButtonReturn, outcome.report.hasUnsent { retry() }
        } else {
            let reason = outcome.report.entries.first(where: {
                if case .unsent = $0.status { return true }
                return false
            })?.status.detailText ?? String(localized: "The Discord webhook rejected the upload.", bundle: .module)
            alert.messageText = String(localized: "Saved locally, but could not send to \(outcome.destination.name).", bundle: .module)
            alert.informativeText = String(localized: "\(reason)\n\nYour local file in \(outcome.reaction.title) was not changed.", bundle: .module)
            alert.addButton(withTitle: String(localized: "Retry", bundle: .module))
            alert.addButton(withTitle: String(localized: "Dismiss", bundle: .module))
            if alert.runModal() == .alertFirstButtonReturn {
                retry()
            }
        }
    }

    init(parts: ApplicationParts) {
        self.parts = parts

        parts.onStoreActivation = { [weak self] in
            self?.archiveSettingsController?.storeDidChange()
            self?.reactionPickerWindow?.close()
        }
        parts.onStoreReload = { [weak self] result in
            guard let self else { return }
            for identifier in result.confirmedReactionIDs {
                // An external reaction has no place on the button to confirm it at.
                if let reaction = self.parts.catalog.reactions.first(where: { $0.id == identifier }) {
                    self.panel?.dropView.showConfirmation(for: reaction)
                }
            }
        }
        parts.captureController.saveDidSucceed = { [weak self] reaction in
            self?.panel?.dropView.showConfirmation(for: reaction)
        }
        parts.captureController.saveDidFail = { [weak self] failure in
            self?.tell(of: failure)
        }
        parts.catalog.observe { [weak self] in
            self?.reactionsDidChange()
        }
        parts.discordWebhooks.onBindingsChanged = { [weak self] in
            self?.refreshOutboundBadges()
        }
        parts.discordWebhooks.onDropChuteCompleted = { [weak self] outcome in
            guard let self, !outcome.report.isAllConfirmed else { return }
            self.presentDropChuteOutcome(outcome) { [weak self] in
                guard let self else { return }
                Task { await self.parts.discordWebhooks.retryDropChute(outcome) }
            }
        }
    }

    var isButtonVisible: Bool {
        panel?.isVisible == true
    }

    func installPanel(contextMenu: NSMenu?) {
        let panel = ReactionPanel(reactions: parts.catalog.buttonReactions, preferences: parts.preferences)
        panel.dropView.dropHandler = { [parts, weak view = panel.dropView] pasteboard, reaction, application in
            let targetStore = parts.store
            let boundDestination = parts.discordWebhooks.boundDestination(for: reaction, in: targetStore)
            guard let saveTask = parts.captureController.saveIfAvailable(
                contentsOf: pasteboard,
                reaction: reaction,
                method: .drop,
                application: application
            ) else { return false }
            if let boundDestination, view?.displayedDestination(for: reaction) == boundDestination {
                Task { @MainActor in
                    let savedItems = await saveTask.value
                    guard !savedItems.isEmpty else { return }
                    await parts.discordWebhooks.dispatchDropChute(
                        items: savedItems,
                        in: targetStore,
                        reaction: reaction,
                        destination: boundDestination
                    )
                }
            }
            return true
        }
        parts.clickController.showHistory = { [weak self] reaction in
            self?.showHistory(section: .reaction(reaction.id))
        }
        parts.clickController.showClipboardSaveOutcome = { [weak self] outcome, reaction in
            self?.show(outcome, for: reaction)
        }
        panel.dropView.clickHandler = { [clickController = parts.clickController] reaction in
            clickController.click(on: reaction)
        }
        panel.dropView.menu = contextMenu
        // The button's tool tip says what a click on it does.
        panel.dropView.toolTip = parts.clickController.clickAction.buttonToolTip
        parts.clickController.clickActionDidChange = { [weak panel] action in
            panel?.dropView.toolTip = action.buttonToolTip
        }
        parts.buttonOrientation.orientationDidChange = { [weak panel] orientation in
            panel?.orientation = orientation
        }
        if parts.preferences.isButtonVisible {
            panel.orderFrontRegardless()
        }
        self.panel = panel
        refreshOutboundBadges()
    }

    func showGettingStartedAtFirstLaunch() {
        guard !parts.preferences.hasShownGettingStarted else { return }
        showGettingStarted()
        // If opened via a shared `#set=` deep link before first-launch UI settled, keep
        // that offered set visible in front; otherwise leave Getting Started unobscured.
        if let window = reactionPickerWindow, window.isVisible {
            window.bringToFront()
        }
        parts.preferences.hasShownGettingStarted = true
    }

    /// Shows the reactions as they now are on the button.
    func reactionsDidChange() {
        panel?.show(parts.catalog.buttonReactions)
        refreshOutboundBadges()
    }

    /// Updates outbound drop-chute badges on the floating button for the active store.
    func refreshOutboundBadges() {
        guard let view = panel?.dropView else { return }
        let reactions = parts.catalog.buttonReactions
        view.setAppearance(
            faces: Dictionary(uniqueKeysWithValues: reactions.map { ($0.id, parts.catalog.face(of: $0)) }),
            destinations: parts.discordWebhooks.boundDestinations(for: reactions, in: parts.store)
        )
    }

    func toggleButton() {
        setButtonVisible(!isButtonVisible)
    }

    func setButtonVisible(_ isVisible: Bool) {
        if let panel {
            if isVisible {
                panel.orderFrontRegardless()
            } else {
                panel.orderOut(nil)
            }
        }
        parts.preferences.isButtonVisible = isVisible
    }

    /// Saves the clipboard under a reaction, or beeps when the clipboard holds nothing
    /// to save. The reaction is marked on the button once the contents are stored (see
    /// `CaptureController.saveDidSucceed`). Clipboard contents already saved under the
    /// reaction are marked at once: they are in the history, which is what the mark says.
    func saveClipboardAndShowOutcome(under reaction: Reaction) {
        show(parts.captureController.saveClipboard(.general, under: reaction), for: reaction)
    }

    func show(_ outcome: ClipboardSaveOutcome, for reaction: Reaction) {
        switch outcome {
        case .saved:
            // Marked when it is stored, and told of when it is not.
            break
        case .alreadySaved:
            panel?.dropView.showConfirmation(for: reaction)
        case .nothingToSave:
            NSSound.beep()
        }
    }

    /// Tells the person that a save stored less than it was given, and why.
    ///
    /// The alert is shown once whatever led here has returned: a drop is answered
    /// before it, so the application dragged from is not kept waiting on the alert.
    /// One alert stands at a time; a save that fails while it does is in the log.
    func tell(of failure: SaveFailure) {
        guard !isTellingOfFailedSave else { return }
        isTellingOfFailedSave = true
        Task { [weak self] in
            defer { self?.isTellingOfFailedSave = false }
            self?.presentSaveFailure(failure)
        }
    }

    /// Opens the history at a section. The menu's Show History leaves the section as it was.
    func showHistory(section: HistorySection? = nil) {
        if let section {
            parts.history.section = section
        }
        parts.requestStoreReload(preparing: false)
        if historyWindow == nil {
            historyWindow = HistoryWindow(history: parts.history) { [weak self] in
                self?.showReactions()
            }
        }
        historyWindow?.bringToFront()
    }

    /// Opens the settings at a pane, or as they were left.
    func showSettings(at pane: SettingsPane? = nil) {
        parts.requestStoreReload(preparing: true)
        parts.loginItemController.refresh()
        if settingsWindow == nil {
            let parts = parts
            let archiveController = ArchiveSettingsController(
                storeProvider: { parts.store },
                sessionProvider: { parts.session },
                reactionsProvider: { parts.catalog.reactions },
                settings: parts.settings,
                features: parts.features
            )
            archiveSettingsController = archiveController
            settingsWindow = SettingsWindow(
                catalog: parts.catalog,
                clickController: parts.clickController,
                storeLocation: parts.storeLocation,
                browserConnection: parts.browserConnection,
                recordingController: parts.recordingController,
                buttonOrientation: parts.buttonOrientation,
                captureBar: parts.captureBar,
                clipboardOrigin: parts.clipboardOrigin,
                rates: parts.rates,
                loginItemController: parts.loginItemController,
                updateController: parts.updateController,
                features: parts.features,
                archiveController: archiveController,
                discordWebhooks: parts.discordWebhooks,
                isClipboardShortcutAvailable: isClipboardShortcutAvailable,
                desktop: parts.desktop,
                chooseReactions: { [weak self] in self?.showReactionPicker() },
                showGettingStarted: { [weak self] in self?.showGettingStarted() },
                unregisterFromBrowsers: ApplicationParts.unregisterFromBrowsers,
                registerWithBrowsers: ApplicationParts.registerWithBrowsers
            )
        }
        if let pane { settingsWindow?.pane = pane }
        settingsWindow?.bringToFront()
    }

    func showReactions() {
        showSettings(at: .reactions)
    }

    func showGettingStarted(offering offeredProfile: ArchiveProfile? = nil) {
        parts.browserConnection.inspectRegistration()
        parts.browserConnection.contactDidChangeElsewhere()
        parts.loginItemController.refresh()
        for permission in parts.permissions { permission.refresh() }
        if gettingStartedWindow == nil {
            let profileController = ArchiveProfileController(
                catalog: parts.catalog,
                clickController: parts.clickController,
                buttonOrientation: parts.buttonOrientation,
                captureBar: parts.captureBar,
                recordingController: parts.recordingController,
                clipboardOrigin: parts.clipboardOrigin,
                history: parts.history,
                preferences: parts.preferences,
                setButtonVisible: { [weak self] isVisible in
                    self?.setButtonVisible(isVisible)
                }
            )
            gettingStartedWindow = GettingStartedWindow(
                catalog: parts.catalog,
                chooseReactions: { [weak self] in self?.showReactions() },
                connection: parts.browserConnection,
                recording: parts.recordingController,
                storeLocation: parts.storeLocation,
                loginItem: parts.loginItemController,
                permissions: parts.permissions,
                profileController: profileController,
                offeredProfile: offeredProfile,
                showSettings: { [weak self] pane in self?.showSettings(at: pane) },
                showHistory: { [weak self] in self?.showHistory(section: .all) },
                saveSampleItem: { [weak self] in
                    guard let self else { throw CocoaError(.userCancelled) }
                    guard let reaction = self.parts.catalog.buttonReactions.first else {
                        throw CocoaError(.fileNoSuchFile, userInfo: [
                            NSLocalizedDescriptionKey: String(localized: "Choose a setup or add a reaction before saving a sample item.", bundle: .module)
                        ])
                    }
                    let sampleText = String(localized: """
                    This is a sample item saved by Universal Like Button.

                    It is an ordinary file in your archive folder — open it, move it, back it up, or drag it to the Trash whenever you like.
                    """, bundle: .module)
                    let item = try self.parts.store.save(
                        Capture(content: .text(sampleText), title: String(localized: "Welcome sample", bundle: .module)),
                        reaction: reaction,
                        method: .drop
                    )
                    self.parts.captureController.itemsDidChange()
                    self.panel?.dropView.showConfirmation(for: reaction)
                    return SampleSaveConfirmation(
                        reactionTitle: reaction.title,
                        fileURL: self.parts.store.fileURL(of: item)
                    )
                },
                revealFile: { [weak self] url in
                    self?.parts.desktop.revealInFinder([url])
                }
            )
        } else {
            gettingStartedWindow?.reopen(offering: offeredProfile)
        }
        gettingStartedWindow?.bringToFront()
    }

    /// Opens the choosing of the button's reactions, in a window of its own in front
    /// of the others, with a set someone else told offered in it if there is one.
    func showReactionPicker(offering set: ReactionSet? = nil) {
        let picker = ReactionPicker(catalog: parts.catalog)
        if let set { picker.offer(set) }
        reactionPickerWindow?.close()
        let window = ReactionPickerWindow(picker: picker)
        reactionPickerWindow = window
        window.bringToFront()
    }

    func showAbout() {
        AboutPanel.show()
    }

    /// Presents a `universal-like-button://license/<key>` offer in Settings → General,
    /// previewing off-disk before prompting and activating only upon confirmation.
    @discardableResult
    func presentLicenseActivation(forKey key: String) -> Bool {
        guard !isHandlingLicensePrompt else { return false }
        isHandlingLicensePrompt = true
        defer { isHandlingLicensePrompt = false }

        showSettings(at: .general)
        NSApplication.shared.activateRegardless()

        let license = parts.features.capabilities.license
        guard parts.features.isLicenseConfigured else {
            _ = presentLicensePrompt(.unconfigured(
                title: String(localized: "License keys are not used in this build.", bundle: .module),
                message: String(localized: "This open-source build does not use license keys. Download Universal Like Button from memorysynchub.com to activate Pro.", bundle: .module)
            ))
            return false
        }

        let previewStatus: LicenseStatus
        do {
            previewStatus = try license.preview(key: key)
        } catch {
            _ = presentLicensePrompt(.previewFailed(
                title: String(localized: "The license key could not be verified.", bundle: .module),
                message: error.localizedDescription
            ))
            return false
        }

        guard case .licensed(let edition, let email) = previewStatus else {
            _ = presentLicensePrompt(.previewFailed(
                title: String(localized: "The license key could not be verified.", bundle: .module),
                message: String(localized: "This license key does not unlock a Pro edition.", bundle: .module)
            ))
            return false
        }

        let isOverwritingExistingLicense: Bool
        var details: [String] = []
        if let email, !email.isEmpty {
            details.append(String(localized: "Edition: \(edition)\nLicensed to: \(email)", bundle: .module))
        } else {
            details.append(String(localized: "Edition: \(edition)", bundle: .module))
        }
        if case .licensed(let existingEdition, let existingEmail) = parts.features.licenseStatus {
            isOverwritingExistingLicense = true
            let existingLabel = if let existingEmail, !existingEmail.isEmpty {
                "\(existingEdition) (\(existingEmail))"
            } else {
                existingEdition
            }
            details.append(String(localized: "Warning: This Mac already has an active \(existingLabel) license. Activating this key will replace it.", bundle: .module))
        } else {
            isOverwritingExistingLicense = false
        }

        let confirmed = presentLicensePrompt(.confirmActivation(
            edition: edition,
            email: email,
            isOverwritingExistingLicense: isOverwritingExistingLicense,
            title: isOverwritingExistingLicense ? String(localized: "Replace active Pro license?", bundle: .module) : String(localized: "Activate Pro license?", bundle: .module),
            message: details.joined(separator: "\n\n"),
            confirmButtonTitle: isOverwritingExistingLicense ? String(localized: "Replace License", bundle: .module) : String(localized: "Activate License", bundle: .module)
        ))
        guard confirmed else { return false }

        do {
            try license.activate(key: key)
        } catch {
            _ = presentLicensePrompt(.activationFailed(
                title: String(localized: "The license could not be activated.", bundle: .module),
                message: error.localizedDescription
            ))
            return false
        }

        parts.features.readLicenseStatus()
        let indexing = parts.features.capabilities.indexing
        Task { await indexing.refreshPolicy() }
        return true
    }
}

/// Alert payload presented for a `universal-like-button://license/<key>` deep link,
/// modeled explicitly so tests can inspect every branch without blocking on `NSAlert.runModal()`.
enum LicensePrompt: Equatable {
    case unconfigured(title: String, message: String)
    case previewFailed(title: String, message: String)
    case activationFailed(title: String, message: String)
    case confirmActivation(
        edition: String,
        email: String?,
        isOverwritingExistingLicense: Bool,
        title: String,
        message: String,
        confirmButtonTitle: String
    )

    @MainActor
    func makeAlert() -> NSAlert {
        let alert = NSAlert()
        switch self {
        case .unconfigured(let title, let message):
            alert.alertStyle = .informational
            alert.messageText = title
            alert.informativeText = message
            alert.addButton(withTitle: String(localized: "OK", bundle: .module))
        case .previewFailed(let title, let message), .activationFailed(let title, let message):
            alert.alertStyle = .warning
            alert.messageText = title
            alert.informativeText = message
            alert.addButton(withTitle: String(localized: "OK", bundle: .module))
        case .confirmActivation(_, _, let isOverwriting, let title, let message, let confirmButtonTitle):
            alert.alertStyle = isOverwriting ? .warning : .informational
            alert.messageText = title
            alert.informativeText = message
            alert.addButton(withTitle: confirmButtonTitle)
            alert.addButton(withTitle: String(localized: "Cancel", bundle: .module))
        }
        return alert
    }
}
