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
        let target = catalog.session
        guard await catalog.applyForSetup(profile.reactionSet) != nil else {
            let reason = catalog.session === target
                ? catalog.lastProblem ?? "its reactions could not be made."
                : "the archive changed."
            lastOutcome = "\(profile.title) was not applied: \(reason)"
            return false
        }
        // Keep site rules and unrelated browser settings intact under a single file lock.
        do {
            try catalog.settings.mutate { settings in
                if captureBar != nil { settings.captureBar.applyProfileDefaults(from: profile.captureBar) }
                settings.recordingChoice = profile.recordingChoice
                settings.notesClipboardOrigin = profile.notesClipboardOrigin
            }
        } catch {
            lastOutcome = "Reactions updated, but \(profile.title) settings could not be saved: \(error.localizedDescription)"
            return false
        }
        catalog.symbolStyle = profile.symbolStyle
        clickController.clickAction = switch profile.clickBehavior {
        case .openHistory: .showHistory
        case .saveClipboard: .saveClipboard
        }
        buttonOrientation.orientation = profile.buttonOrientation
        captureBar?.settingDidChangeElsewhere()
        setButtonVisible(profile.showsFloatingButton)
        preferences.hasAnsweredRecordingNotice = true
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
        lastOutcome = "Applied \(profile.title). Every setting can still be changed individually."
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
            parts.append(change.added.count == 1 ? "Adds 1 reaction" : "Adds \(change.added.count) reactions")
        }
        if !change.removed.isEmpty {
            parts.append(change.removed.count == 1 ? "removes 1 empty reaction" : "removes \(change.removed.count) empty reactions")
        }
        let nonEmptyOrCustomCount = catalog.reactions.filter {
            (catalog.itemCounts[$0.id] ?? 0) > 0 || ReactionRegistry.entry(of: $0) == nil
        }.count
        if nonEmptyOrCustomCount > 0 {
            parts.append("keeps existing items and custom folders")
        }
        let buttonText = profile.showsFloatingButton
            ? (profile.buttonOrientation == .vertical ? "shows vertical floating button" : "shows floating button")
            : "hides floating button"
        parts.append(buttonText)
        if profile.recordingChoice.isRecording {
            let siteCount = profile.recordedSites.count
            parts.append(siteCount == ExternalReaction.Site.allCases.count ? "records all \(siteCount) sites" : (siteCount == 1 ? "records 1 site" : "records \(siteCount) sites"))
        } else {
            parts.append("turns site recording off")
        }
        parts.append(profile.notesClipboardOrigin ? "notes clipboard origins" : "clipboard origin off")
        parts.append(profile.historyLayout == .list ? "opens History as list" : "opens History as grid")
        return parts.joined(separator: ", ") + "."
    }
}
