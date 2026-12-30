// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import LikeButtonHost
import Observation

/// Applies a one-click `ArchiveProfile` across existing preferences, host settings,
/// reaction folders, and history display options without locking the user into a mode.
@MainActor
@Observable
final class ArchiveProfileController {
    let catalog: ReactionCatalog
    let clickController: ClickController
    let buttonOrientation: OrientationController
    let captureBar: CaptureBarController?
    let recordingController: RecordingController
    let clipboardOrigin: ClipboardOriginController
    let history: History
    let preferences: Preferences
    @ObservationIgnored let setButtonVisible: (Bool) -> Void

    private(set) var lastAppliedProfileID: String?
    /// What came of the last profile applied, said for people.
    private(set) var lastOutcome: String?
    private var failedWrite: (profile: ArchiveProfile, sessionID: UUID)?
    var retryProfile: ArchiveProfile? {
        guard let failedWrite, failedWrite.sessionID == catalog.session.id else { return nil }
        return failedWrite.profile
    }

    init(
        catalog: ReactionCatalog,
        clickController: ClickController,
        buttonOrientation: OrientationController,
        captureBar: CaptureBarController? = nil,
        recordingController: RecordingController,
        clipboardOrigin: ClipboardOriginController,
        history: History,
        preferences: Preferences,
        setButtonVisible: @escaping (Bool) -> Void
    ) {
        self.catalog = catalog
        self.clickController = clickController
        self.buttonOrientation = buttonOrientation
        self.captureBar = captureBar
        self.recordingController = recordingController
        self.clipboardOrigin = clipboardOrigin
        self.history = history
        self.preferences = preferences
        self.setButtonVisible = setButtonVisible
        self.lastAppliedProfileID = preferences.lastAppliedProfileID
    }

    var activeProfile: ArchiveProfile? {
        lastAppliedProfileID.flatMap(ArchiveProfile.profile(identifiedBy:))
    }

    /// Applies `profile` to the store and preferences, and says whether it was. Non-empty
    /// and custom reaction folders always remain untouched. A profile whose reactions
    /// cannot be made changes nothing, and `lastOutcome` says why.
    func apply(_ profile: ArchiveProfile) async -> Bool {
        failedWrite = nil
        let target = catalog.session
        do {
            return try await history.performStoreMutation(sessionID: target.id) { [self] in
                guard catalog.session === target else { throw CancellationError() }
                return await applySettings(profile)
            }
        } catch is CancellationError {
            lastOutcome = String(localized: "\(profile.localizedTitle) was not applied because the archive changed.", bundle: .module)
        } catch {
            lastOutcome = String(localized: "\(profile.localizedTitle) was not applied: \(error.localizedDescription)", bundle: .module)
        }
        return false
    }

    private func applySettings(_ profile: ArchiveProfile) async -> Bool {
        let result = await catalog.applyForSetup(profile.reactionSet) { [hasCaptureBar = captureBar != nil] settings in
            if hasCaptureBar { settings.captureBar.applyProfileDefaults(from: profile.captureBar) }
            settings.recordingChoice = profile.recordingChoice
            settings.notesClipboardOrigin = profile.notesClipboardOrigin
            settings.symbolStyle = profile.symbolStyle
        }
        switch result {
        case .archiveChanged:
            lastOutcome = String(localized: "\(profile.localizedTitle) was not applied because the archive changed.", bundle: .module)
            return false
        case .folderFailure(let reason):
            lastOutcome = String(localized: "\(profile.localizedTitle) was not applied: \(reason)", bundle: .module)
            return false
        case .settingsFailure(let reason):
            failedWrite = (profile, catalog.session.id)
            lastOutcome = String(localized: "Reactions updated, but \(profile.localizedTitle) settings could not be saved. \(reason)", bundle: .module)
            return false
        case .applied:
            break
        }
        clickController.clickAction = switch profile.clickBehavior {
        case .openHistory: .showHistory
        case .saveClipboard: .saveClipboard
        }
        buttonOrientation.orientation = profile.buttonOrientation
        captureBar?.settingDidChangeElsewhere()
        setButtonVisible(profile.showsFloatingButton)
        recordingController.settingsDidChangeElsewhere()
        clipboardOrigin.settingDidChangeElsewhere()
        history.layout = profile.historyLayout
        history.grouping = profile.historyGrouping
        history.itemSize = switch profile.historyDensity {
        case .compact: HistoryItemSize(100)
        case .standard: .standard
        }
        preferences.lastAppliedProfileID = profile.id
        lastAppliedProfileID = profile.id
        lastOutcome = String(localized: "Last applied setup · \(profile.localizedTitle)", bundle: .module)
        return true
    }

    /// Plain-prose summary of what applying `profile` will change right now.
    func previewSummary(for profile: ArchiveProfile) -> String {
        let change = ReactionSetChange(
            applying: profile.reactionSet,
            to: catalog.reactions + catalog.externalReactions,
            itemCount: { catalog.itemCounts[$0.id] ?? 0 }
        )
        var parts: [String] = []
        if !change.added.isEmpty {
            parts.append(change.added.count == 1 ? String(localized: "Adds 1 reaction", bundle: .module) : String(localized: "Adds \(change.added.count) reactions", bundle: .module))
        }
        if !change.removed.isEmpty {
            parts.append(change.removed.count == 1 ? String(localized: "removes 1 empty reaction", bundle: .module) : String(localized: "removes \(change.removed.count) empty reactions", bundle: .module))
        }
        let nonEmptyOrCustomCount = catalog.reactions.filter {
            (catalog.itemCounts[$0.id] ?? 0) > 0 || ReactionRegistry.entry(of: $0) == nil
        }.count
        if nonEmptyOrCustomCount > 0 {
            parts.append(String(localized: "keeps existing items and custom folders", bundle: .module))
        }
        let buttonText = profile.showsFloatingButton
            ? (profile.buttonOrientation == .vertical ? String(localized: "shows vertical floating button", bundle: .module) : String(localized: "shows floating button", bundle: .module))
            : String(localized: "hides floating button", bundle: .module)
        parts.append(buttonText)
        if profile.recordingChoice.isRecording {
            let siteCount = profile.recordedSites.count
            parts.append(siteCount == ExternalReaction.Site.allCases.count ? String(localized: "records all \(siteCount) sites", bundle: .module) : (siteCount == 1 ? String(localized: "records 1 site", bundle: .module) : String(localized: "records \(siteCount) sites", bundle: .module)))
        } else {
            parts.append(String(localized: "turns site recording off", bundle: .module))
        }
        parts.append(profile.notesClipboardOrigin ? String(localized: "notes clipboard origins", bundle: .module) : String(localized: "clipboard origin off", bundle: .module))
        parts.append(profile.historyLayout == .list ? String(localized: "opens History as list", bundle: .module) : String(localized: "opens History as grid", bundle: .module))
        return parts.joined(separator: ", ") + "."
    }
}
