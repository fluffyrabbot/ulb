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
            alert.messageText = "Discord delivery status is unknown for \(outcome.destination.name)."
            alert.informativeText = "Your item was saved locally, but the connection dropped after sending. Check \(outcome.destination.name) in Discord before resending."
            alert.addButton(withTitle: "OK")
            alert.runModal()
        } else {
            let reason = outcome.report.entries.first(where: {
                if case .unsent = $0.status { return true }
                return false
            })?.status.detailText ?? "The Discord webhook rejected the upload."
            alert.messageText = "Saved locally, but could not send to \(outcome.destination.name)."
            alert.informativeText = "\(reason)\n\nYour local file in \(outcome.reaction.title) was not changed."
            alert.addButton(withTitle: "Retry")
            alert.addButton(withTitle: "Dismiss")
            if alert.runModal() == .alertFirstButtonReturn {
                retry()
            }
        }
    }

    init(parts: ApplicationParts) {
        self.parts = parts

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
                let targetStore = ItemStore(
                    rootDirectory: outcome.storeDirectory,
                    catalogCacheFile: StoreCatalogCache.defaultFile(for: outcome.storeDirectory)
                )
                Task { @MainActor in
                    await self.parts.discordWebhooks.dispatchDropChute(
                        items: outcome.items,
                        in: targetStore,
                        reaction: outcome.reaction,
                        destination: outcome.destination
                    )
                }
            }
        }
    }

    var isButtonVisible: Bool {
        panel?.isVisible == true
    }

    func installPanel(contextMenu: NSMenu?) {
        let panel = ReactionPanel(reactions: parts.catalog.buttonReactions, preferences: parts.preferences)
        panel.dropView.face = { [catalog = parts.catalog] reaction in catalog.face(of: reaction) }
        panel.dropView.outboundDestinationName = { [parts] reaction in
            parts.discordWebhooks.boundDestination(for: reaction, in: parts.store.rootDirectory)?.name
        }
        panel.dropView.dropHandler = { [parts] pasteboard, reaction, application in
            guard parts.captureController.canSave(contentsOf: pasteboard) else { return false }
            let targetStore = parts.store
            let boundDestination = parts.discordWebhooks.boundDestination(for: reaction, in: targetStore.rootDirectory)
            let saveTask = parts.captureController.save(
                contentsOf: pasteboard,
                reaction: reaction,
                method: .drop,
                application: application
            )
            if let boundDestination {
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
    }

    func showGettingStartedAtFirstLaunch() {
        guard !parts.preferences.hasShownGettingStarted else { return }
        parts.inspectBrowserRegistration()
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
        panel?.dropView.face = { [catalog = parts.catalog] reaction in catalog.face(of: reaction) }
        refreshOutboundBadges()
    }

    /// Updates outbound drop-chute badges on the floating button for the active store.
    func refreshOutboundBadges() {
        parts.discordWebhooks.reload()
        panel?.dropView.outboundDestinationName = { [parts] reaction in
            parts.discordWebhooks.boundDestination(for: reaction, in: parts.store.rootDirectory)?.name
        }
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
        parts.catalog.reload()
        parts.loginItemController.refresh()
        if settingsWindow == nil {
            let parts = parts
            let archiveController = ArchiveSettingsController(
                storeProvider: { [weak parts] in parts?.store ?? ItemStore(rootDirectory: StoreLocation.defaultDirectory) },
                onPauseWatcher: { [weak parts] in parts?.pauseStoreWatcher() },
                onResumeWatcher: { [weak parts] flush in parts?.resumeStoreWatcher(flushChanges: flush) },
                onDidImport: { [weak parts] in parts?.requestStoreReload(preparing: true) },
                settings: parts.settings,
                enrichment: parts.capabilities.enrichment,
                indexing: parts.capabilities.indexing,
                markdownExport: parts.capabilities.markdownExport,
                license: parts.capabilities.license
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
                license: parts.capabilities.license,
                archiveController: archiveController,
                discordWebhooks: parts.discordWebhooks,
                registrationStatus: ApplicationParts.currentRegistrationStatus,
                isClipboardShortcutAvailable: isClipboardShortcutAvailable,
                desktop: parts.desktop,
                chooseReactions: { [weak self] in self?.showReactionPicker() },
                showGettingStarted: { [weak self] in self?.showGettingStarted() },
                enrichment: parts.capabilities.enrichment,
                indexing: parts.capabilities.indexing,
                markdownExport: parts.capabilities.markdownExport,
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
        parts.browserConnection.contactDidChangeElsewhere()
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
                chooseReactions: { [weak self] in self?.showReactionPicker() },
                connection: parts.browserConnection,
                recording: parts.recordingController,
                storeLocation: parts.storeLocation,
                profileController: profileController,
                offeredProfile: offeredProfile,
                openArchiveSettings: { [weak self] in self?.showSettings(at: .archive) }
            )
        } else if let offeredProfile {
            gettingStartedWindow?.offer(offeredProfile)
        }
        gettingStartedWindow?.bringToFront()
    }

    /// Opens the choosing of the button's reactions, in a window of its own in front
    /// of the others, with a set someone else told offered in it if there is one.
    func showReactionPicker(onlyIfStoreIsUntouched: Bool = false, offering set: ReactionSet? = nil) {
        let picker = ReactionPicker(catalog: parts.catalog)
        guard !onlyIfStoreIsUntouched || picker.storeIsUntouched else { return }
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

        let license = parts.capabilities.license
        guard license.isConfigured else {
            _ = presentLicensePrompt(.unconfigured(
                title: "License keys are not used in this build.",
                message: "This open-source build does not use license keys. Official .dmg releases include Pro recall."
            ))
            return false
        }

        let previewStatus: LicenseStatus
        do {
            previewStatus = try license.preview(key: key)
        } catch {
            _ = presentLicensePrompt(.previewFailed(
                title: "The license key could not be verified.",
                message: error.localizedDescription
            ))
            return false
        }

        guard case .licensed(let edition, let email) = previewStatus else {
            _ = presentLicensePrompt(.previewFailed(
                title: "The license key could not be verified.",
                message: "This license key does not unlock a Pro edition."
            ))
            return false
        }

        let isOverwritingExistingLicense: Bool
        var details: [String] = []
        if let email, !email.isEmpty {
            details.append("Edition: \(edition)\nLicensed to: \(email)")
        } else {
            details.append("Edition: \(edition)")
        }
        if case .licensed(let existingEdition, let existingEmail) = license.status {
            isOverwritingExistingLicense = true
            let existingLabel = if let existingEmail, !existingEmail.isEmpty {
                "\(existingEdition) (\(existingEmail))"
            } else {
                existingEdition
            }
            details.append("Warning: This Mac already has an active \(existingLabel) license. Activating this key will replace it.")
        } else {
            isOverwritingExistingLicense = false
        }

        let confirmed = presentLicensePrompt(.confirmActivation(
            edition: edition,
            email: email,
            isOverwritingExistingLicense: isOverwritingExistingLicense,
            title: isOverwritingExistingLicense ? "Replace active Pro license?" : "Activate Pro license?",
            message: details.joined(separator: "\n\n"),
            confirmButtonTitle: isOverwritingExistingLicense ? "Replace License" : "Activate License"
        ))
        guard confirmed else { return false }

        do {
            try license.activate(key: key)
        } catch {
            _ = presentLicensePrompt(.activationFailed(
                title: "The license could not be activated.",
                message: error.localizedDescription
            ))
            return false
        }

        let indexing = parts.capabilities.indexing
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
            alert.addButton(withTitle: "OK")
        case .previewFailed(let title, let message), .activationFailed(let title, let message):
            alert.alertStyle = .warning
            alert.messageText = title
            alert.informativeText = message
            alert.addButton(withTitle: "OK")
        case .confirmActivation(_, _, let isOverwriting, let title, let message, let confirmButtonTitle):
            alert.alertStyle = isOverwriting ? .warning : .informational
            alert.messageText = title
            alert.informativeText = message
            alert.addButton(withTitle: confirmButtonTitle)
            alert.addButton(withTitle: "Cancel")
        }
        return alert
    }
}
