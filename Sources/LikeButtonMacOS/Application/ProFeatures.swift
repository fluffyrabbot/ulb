// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonCore
import Observation

/// What the paid capabilities of this build offer now, as its license allows: the one place
/// the application asks, and the one that watches the license. A view that asks is drawn
/// again when the license changes; what is not a view asks to be told with `observe(_:)`.
///
/// Whether a capability is available is the capability's own to say: a private build's
/// engines ask its license, and the open build's offer nothing. This only makes the answer
/// observed, and says whether the build has the paid capabilities but no license unlocks them.
@MainActor
@Observable
final class ProFeatures {
    /// The engines of the build, which the windows and commands use.
    @ObservationIgnored let capabilities: ProCapabilities
    /// The license the build holds, as General settings shows it.
    private(set) var licenseStatus: LicenseStatus
    @ObservationIgnored private var observers: [@MainActor () -> Void] = []
    @ObservationIgnored private nonisolated(unsafe) var licenseObserverID: UUID?

    init(capabilities: ProCapabilities) {
        self.capabilities = capabilities
        licenseStatus = capabilities.license.status
        licenseObserverID = capabilities.license.addStatusObserver { [weak self] status in
            deliverToMainActor { self?.follow(status) }
        }
    }

    deinit {
        if let licenseObserverID { capabilities.license.removeStatusObserver(licenseObserverID) }
    }

    /// Calls `observer` after the license changes, once the answers below are the new ones.
    func observe(_ observer: @escaping @MainActor () -> Void) {
        observers.append(observer)
    }

    /// Reads the license's status again, as after it is activated or deactivated here.
    func readLicenseStatus() {
        follow(capabilities.license.status)
    }

    private func follow(_ status: LicenseStatus) {
        guard status != licenseStatus else { return }
        licenseStatus = status
        for observer in observers { observer() }
    }

    /// Whether a capability the license decides is available now. Read where it is
    /// observed, it is read again when the license changes.
    func allows(_ isAvailable: () -> Bool) -> Bool {
        _ = licenseStatus
        return isAvailable()
    }

    /// Whether the build has a license to activate: false in the open build.
    var isLicenseConfigured: Bool { capabilities.license.isConfigured }

    var isLicensed: Bool {
        if case .licensed = licenseStatus { return true }
        return false
    }

    /// Whether the build has the paid capabilities and no license unlocks them, where the
    /// application says what activating one would add.
    var isLocked: Bool { isLicenseConfigured && licenseStatus == .unlicensed }

    var isSemanticSearchAvailable: Bool { allows { capabilities.semantic.isAvailable } }
    var isVisualIntelligenceAvailable: Bool { allows { capabilities.semantic.isVisualIntelligenceAvailable } }
    var isMediaTranscriptionAvailable: Bool { allows { capabilities.enrichment.isMediaTranscriptionAvailable } }
    var isEntityExtractionAvailable: Bool { allows { capabilities.entities.isAvailable } }
    var isLinkSnapshottingAvailable: Bool { allows { capabilities.linkSnapshotting.isAvailable } }
    var isSmartSearchesAvailable: Bool { allows { capabilities.smartSearches.isAvailable } }
    var isMarkdownExportAvailable: Bool { allows { capabilities.markdownExport.isAvailable } }
    var isBacklogRescueAvailable: Bool { allows { capabilities.backlogRescue.isAvailable } }
    var isContextPacksAvailable: Bool { allows { capabilities.contextPacks.isAvailable } }
}
