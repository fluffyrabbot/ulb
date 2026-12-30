// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import Observation

/// The three compact pages of the Getting Started window.
enum GettingStartedPage: Int, CaseIterable, Identifiable, Hashable {
    case setup = 0
    case browser = 1
    case finish = 2

    var id: Int { rawValue }

    var stepNumber: Int { rawValue + 1 }

    var title: String {
        switch self {
        case .setup: String(localized: "Setup", bundle: .module, comment: "Noun: first step of Getting Started")
        case .browser: String(localized: "Browser", bundle: .module)
        case .finish: String(localized: "Start Saving", bundle: .module)
        }
    }

    var next: GettingStartedPage? {
        GettingStartedPage(rawValue: rawValue + 1)
    }

    var previous: GettingStartedPage? {
        GettingStartedPage(rawValue: rawValue - 1)
    }
}

struct SampleSaveConfirmation: Equatable, Sendable {
    let reactionTitle: String
    let fileURL: URL

    var fileName: String { fileURL.lastPathComponent }
}

/// A step of the Getting Started window after the choice of a starting setup.
enum GettingStartedStep: Hashable {
    /// Connecting an AI assistant over the Model Context Protocol.
    case assistant
    case browser
    /// Where the items are kept.
    case location
    case startAtLogin
    /// A permission in System Settings the build offers, by its identifier.
    case permission(id: String)
}

@MainActor
@Observable
final class GettingStartedState {
    var page: GettingStartedPage = .setup
    var isReturningUser = false
    var savedSample: SampleSaveConfirmation?
    var sampleSaveError: String?
    @ObservationIgnored var saveSampleItemHandler: (@MainActor () throws -> SampleSaveConfirmation)?
    @ObservationIgnored var revealFileHandler: (@MainActor (URL) -> Void)?

    @discardableResult
    func saveSampleItem() -> SampleSaveConfirmation? {
        guard let saveSampleItemHandler else { return nil }
        sampleSaveError = nil
        do {
            let confirmation = try saveSampleItemHandler()
            savedSample = confirmation
            return confirmation
        } catch {
            sampleSaveError = String(localized: "Couldn’t save a sample item. \(error.localizedDescription)", bundle: .module)
            return nil
        }
    }

    func revealSavedSample(fallback: () -> Void = {}) {
        guard let fileURL = savedSample?.fileURL, let revealFileHandler else {
            fallback()
            return
        }
        revealFileHandler(fileURL)
    }

    var offeredProfile: ArchiveProfile? {
        didSet {
            offerRevision &+= 1
            if offeredProfile != nil { page = .setup }
        }
    }
    private(set) var offerRevision = 0
    private var selection: (profile: ArchiveProfile, session: StoreSession, offerRevision: Int)?
    @ObservationIgnored private(set) var application: Task<Void, Never>?

    var pendingProfile: ArchiveProfile? { selection?.profile }

    func selectedProfileID(using controller: ArchiveProfileController?) -> String? {
        pendingProfile?.id ?? controller?.lastAppliedProfileID
    }

    init(offeredProfile: ArchiveProfile? = nil) {
        self.offeredProfile = offeredProfile
    }

    /// Highlight immediately. Never interrupt a folder edit, but keep only the latest
    /// choice waiting behind it. Closing the window doesn't cancel an accepted click.
    func select(_ profile: ArchiveProfile, using controller: ArchiveProfileController) {
        selection = (profile, controller.catalog.session, offerRevision)
        guard application == nil else { return }
        application = Task {
            defer {
                selection = nil
                application = nil
            }
            while let current = selection, current.session === controller.catalog.session {
                let applied = await controller.apply(current.profile)
                guard selection?.session === current.session, pendingProfile?.id == current.profile.id else { continue }
                // Opening another link, even to the same setup, is a new preview.
                if applied, current.offerRevision == offerRevision { offeredProfile = nil }
                break
            }
        }
    }
}
