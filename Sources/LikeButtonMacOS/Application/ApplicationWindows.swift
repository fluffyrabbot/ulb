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
    private var settingsWindow: SettingsWindow?
    private var archiveController: ArchiveSettingsController?
    private(set) var gettingStartedWindow: GettingStartedWindow?
    private(set) var reactionPickerWindow: ReactionPickerWindow?
    private var isTellingOfFailedSave = false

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
        parts.onEnrichmentStatusChange = { [weak self] status in
            self?.archiveController?.enrichmentStatus = status
        }
    }

    var isButtonVisible: Bool {
        panel?.isVisible == true
    }

    func installPanel(contextMenu: NSMenu?) {
        let panel = ReactionPanel(reactions: parts.catalog.buttonReactions, preferences: parts.preferences)
        panel.dropView.face = { [catalog = parts.catalog] reaction in catalog.face(of: reaction) }
        panel.dropView.dropHandler = { [captureController = parts.captureController] pasteboard, reaction, application in
            guard captureController.canSave(contentsOf: pasteboard) else { return false }
            captureController.save(contentsOf: pasteboard, reaction: reaction, method: .drop, application: application)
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

    func showGettingStartedAtFirstLaunch(registeringBrowsers: Bool = true) {
        guard !parts.preferences.hasShownGettingStarted else { return }
        if registeringBrowsers {
            parts.registerAtFirstLaunch()
        }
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
            NSApplication.shared.activateRegardless()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = failure.message
            alert.informativeText = failure.explanation
            alert.runModal()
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
            let archiveController = ArchiveSettingsController(
                store: parts.store,
                catalog: parts.catalog,
                isArchiveImportUnlocked: parts.capabilities.isUnlocked(.archiveImport),
                isOCRAvailable: parts.capabilities.ocr.isAvailable,
                enrichmentStatus: parts.enrichmentStatus,
                onRebuildIndex: { [weak parts] in parts?.rebuildEnrichmentIndex() },
                onPauseWatcher: { [weak parts] in parts?.pauseStoreWatcher() },
                onResumeWatcher: { [weak parts] flush in parts?.resumeStoreWatcher(flushChanges: flush) },
                onDidImport: { [weak parts] in parts?.requestStoreReload(preparing: true) }
            )
            self.archiveController = archiveController
            settingsWindow = SettingsWindow(
                catalog: parts.catalog,
                clickController: parts.clickController,
                storeLocation: parts.storeLocation,
                browserConnection: parts.browserConnection,
                recordingController: parts.recordingController,
                buttonOrientation: parts.buttonOrientation,
                reactionBarOrientation: parts.reactionBarOrientation,
                clipboardOrigin: parts.clipboardOrigin,
                rates: parts.rates,
                loginItemController: parts.loginItemController,
                updateController: parts.updateController,
                license: parts.capabilities.license,
                archiveController: archiveController,
                registrationStatus: ApplicationParts.currentRegistrationStatus,
                isClipboardShortcutAvailable: isClipboardShortcutAvailable,
                desktop: parts.desktop,
                chooseReactions: { [weak self] in self?.showReactionPicker() },
                showGettingStarted: { [weak self] in self?.showGettingStarted() },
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
}
