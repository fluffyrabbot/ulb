// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import LikeButtonHost
import Observation

/// What is recorded of the reactions given on sites, as the Settings window and the
/// menu show and set it.
///
/// The choice is kept in unified `HostSettingsStore` (`settings.json`) and mutated
/// atomically so the Settings window, the menu, and the native messaging host never
/// disagree or clobber each other. Whether the recording notice has been answered stays
/// in `Preferences`.
@MainActor
@Observable
final class RecordingController {
    let settings: HostSettingsStore
    let preferences: Preferences
    private(set) var recordingError: String?
    @ObservationIgnored private var cachedSettings: HostSettings
    @ObservationIgnored private var cachedSitesNotFound: [SiteNotFound]?

    init(settings: HostSettingsStore = .resolved(), preferences: Preferences = Preferences()) {
        self.settings = settings
        self.preferences = preferences
        self.cachedSettings = settings.read()
    }

    /// What the person has chosen: everything recorded, until they choose otherwise.
    var choice: RecordingChoice {
        access(keyPath: \.choice)
        return cachedSettings.recordingChoice
    }

    /// Whether anything is recorded: the one switch over all the others. Setting it
    /// is an answer to the notice, which speaks of this switch.
    var isRecording: Bool {
        get { choice.isRecording }
        set {
            withMutation(keyPath: \.choice) {
                do {
                    try settings.mutate { $0.recordsExternalReactions = newValue }
                    cachedSettings = settings.read()
                    preferences.hasAnsweredRecordingNotice = true
                    recordingError = nil
                } catch {
                    recordingError = String(localized: "Couldn’t save your recording choice. Check the setting and try again.", bundle: .module)
                }
            }
            withMutation(keyPath: \.sitesNotFound) { cachedSitesNotFound = nil }
        }
    }

    /// Whether the posts seen on sites are counted, for the Rates pane: off until the
    /// person turns it on.
    var countsPostsSeen: Bool {
        get { choice.countsPostsSeen }
        set {
            withMutation(keyPath: \.choice) {
                settings.mutateLoggingFailure { $0.countsPostsSeen = newValue }
                cachedSettings = settings.read()
            }
        }
    }

    /// Trigger emoji watched on Discord Web when `saveOnDiscord` is enabled (NFC-normalized).
    var discordSaveEmoji: String {
        get {
            access(keyPath: \.choice)
            return HostSettings.normalizedDiscordSaveEmoji(cachedSettings.discordSaveEmoji)
        }
        set {
            let normalized = HostSettings.normalizedDiscordSaveEmoji(newValue)
            withMutation(keyPath: \.choice) {
                settings.mutateLoggingFailure { $0.discordSaveEmoji = normalized }
                cachedSettings = settings.read()
            }
        }
    }

    /// Whether Discord Direct Messages (`discord.com/channels/@me/...`) are included in
    /// automatic trigger-emoji watching and clipboard-origin attribution (default `false`).
    var discordIncludeDirectMessages: Bool {
        get {
            access(keyPath: \.choice)
            return cachedSettings.discordIncludeDirectMessages
        }
        set {
            withMutation(keyPath: \.choice) {
                settings.mutateLoggingFailure { $0.discordIncludeDirectMessages = newValue }
                cachedSettings = settings.read()
            }
        }
    }

    /// Whether an external reaction's own switch is on, whatever the one over all says.
    func includes(_ external: ExternalReaction) -> Bool {
        choice.includes(external)
    }

    /// Turns an external reaction's own switch on or off.
    func setIncluded(_ external: ExternalReaction, _ isIncluded: Bool) {
        withMutation(keyPath: \.choice) {
            settings.mutateLoggingFailure {
                var changed = $0.recordingChoice
                changed.setIncluded(external, isIncluded)
                $0.recordingChoice = changed
            }
            cachedSettings = settings.read()
        }
        withMutation(keyPath: \.sitesNotFound) { cachedSitesNotFound = nil }
    }

    /// Whether the notice that reactions given on sites are recorded is still to be
    /// answered.
    var showsNotice: Bool {
        access(keyPath: \.choice)
        // A setup can turn recording off without answering a notice. Only
        // offer Keep Recording when there are reactions to keep.
        return !preferences.hasAnsweredRecordingNotice && !choice.recorded.isEmpty
    }

    /// The explicit Keep Recording button leaves the current site choices intact.
    func keepRecording() {
        guard showsNotice else { return }
        withMutation(keyPath: \.choice) {
            preferences.hasAnsweredRecordingNotice = true
            recordingError = nil
        }
    }

    /// Reads the settings again, after the native messaging host set them.
    func settingsDidChangeElsewhere() {
        withMutation(keyPath: \.choice) {
            cachedSettings = settings.read()
        }
        withMutation(keyPath: \.sitesNotFound) {
            cachedSitesNotFound = nil
        }
    }

    /// The sites, among those with a reaction recorded, whose checks in the browser have
    /// not found a control the record can use: reactions given there may not be recorded.
    var sitesNotFound: [SiteNotFound] {
        access(keyPath: \.sitesNotFound)
        if let cached = cachedSitesNotFound { return cached }
        let loaded = settings.siteChecksFile.sitesNotFound(among: cachedSettings.recordingChoice.recordedSites)
        cachedSitesNotFound = loaded
        return loaded
    }

    /// Reads the checks of sites again, after the native messaging host added to them.
    func siteChecksDidChangeElsewhere() {
        withMutation(keyPath: \.sitesNotFound) {
            cachedSitesNotFound = nil
        }
    }
}
