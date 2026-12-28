// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// Severity of an individual `StoreDoctor` diagnostic check.
public enum DoctorSeverity: String, Codable, Sendable, Equatable, CaseIterable, Comparable {
    case ok
    case warning
    case error

    private var rank: Int {
        switch self {
        case .ok: 0
        case .warning: 1
        case .error: 2
        }
    }

    public static func < (lhs: DoctorSeverity, rhs: DoctorSeverity) -> Bool {
        lhs.rank < rhs.rank
    }
}

/// One privacy-safe local health check produced by `StoreDoctor` (contains zero item titles,
/// saved URLs, credentials, bearer tokens, or webhook URLs).
public struct DoctorCheck: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let severity: DoctorSeverity
    public let summary: String
    public let remediation: String?

    public init(
        id: String,
        title: String,
        severity: DoctorSeverity,
        summary: String,
        remediation: String? = nil
    ) {
        self.id = id
        self.title = title
        self.severity = severity
        self.summary = summary
        self.remediation = remediation
    }
}

/// Complete privacy-safe self-diagnostic report for a local ULB archive (`like-button-host doctor`).
public struct StoreDoctorReport: Codable, Sendable, Equatable {
    public let generatedAt: Date
    public let storePath: String
    public let storeIdentity: String?
    public let overallSeverity: DoctorSeverity
    public let checks: [DoctorCheck]

    public var isHealthy: Bool { overallSeverity == .ok }

    public var exitCode: Int32 {
        switch overallSeverity {
        case .ok: 0
        case .warning: 1
        case .error: 2
        }
    }

    public init(
        generatedAt: Date = Date(),
        storePath: String,
        storeIdentity: String?,
        overallSeverity: DoctorSeverity,
        checks: [DoctorCheck]
    ) {
        self.generatedAt = generatedAt
        self.storePath = storePath
        self.storeIdentity = storeIdentity
        self.overallSeverity = overallSeverity
        self.checks = checks
    }
}

/// Builds deterministic, strictly local, privacy-safe health diagnostics covering store reachability,
/// primary folder integrity, mounted read-only external libraries, live replica drift, pending media
/// retries, site button checks, and image provenance.
public enum StoreDoctor: Sendable {
    package static func run(
        store: ItemStore,
        settings: HostSettingsStore,
        bindingStore: RootBindingStore? = nil,
        replicaJournal: ReplicaJournalStore? = nil,
        queue: PendingMediaQueue? = nil,
        receiptLog: CaptureReceiptLog? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> StoreDoctorReport {
        let now = Date()
        let rootExists = FileManager.default.fileExists(atPath: store.rootDirectory.nativePath)
        let isMoving = store.isBeingMoved()
        let identity = store.identity

        var checks: [DoctorCheck] = []

        // 1. Store location & identity
        if !rootExists {
            checks.append(DoctorCheck(
                id: "store-location",
                title: "Archive Folder & Identity",
                severity: .error,
                summary: "Archive folder does not exist or its volume is disconnected.",
                remediation: "Reconnect the volume or choose a store folder in Settings -> General."
            ))
        } else if isMoving {
            checks.append(DoctorCheck(
                id: "store-location",
                title: "Archive Folder & Identity",
                severity: .warning,
                summary: "Archive folder currently has an active move marker.",
                remediation: "Wait for the move to finish, or reopen Universal Like Button to recover stale markers."
            ))
        } else if let identity {
            checks.append(DoctorCheck(
                id: "store-location",
                title: "Archive Folder & Identity",
                severity: .ok,
                summary: "Reachable with established Store ID \(identity.rawValue.uuidString)."
            ))
        } else {
            checks.append(DoctorCheck(
                id: "store-location",
                title: "Archive Folder & Identity",
                severity: .warning,
                summary: "Archive folder is reachable, but its Store ID has not been established yet.",
                remediation: "Open the archive in Universal Like Button or save an item to establish its Store ID."
            ))
        }

        let snapshot = store.snapshot(preparing: false, digestingContent: false)
        let resolvedBindings = bindingStore ?? RootBindingStore.defaultStore(environment: environment)
        let resolvedJournal = replicaJournal ?? ReplicaJournalStore.defaultStore(environment: environment)
        let resolvedQueue = queue ?? PendingMediaQueue.defaultQueue(for: store.rootDirectory, environment: environment)
        let storePath = NativeMessagingHost.storePath(of: store.rootDirectory)
        let queueSnapshot: (active: [PendingMediaJob], givenUp: [PendingMediaJob]) =
            resolvedQueue?.snapshot(storePath: storePath) ?? (active: [], givenUp: [])
        let custody = StoreCustodyBuilder.build(
            store: store,
            settings: settings,
            queue: resolvedQueue,
            receiptLog: receiptLog,
            environment: environment,
            preloadedSnapshot: snapshot,
            bindingStore: resolvedBindings,
            replicaJournal: resolvedJournal,
            preloadedQueueSnapshot: queueSnapshot
        )

        // 2. Primary folders & collisions
        let unreadableCount = snapshot.unreadableFolders.count
        let ambiguousCount = snapshot.ambiguousItemIDs.count
        if unreadableCount > 0 {
            let names = snapshot.unreadableFolders.keys.sorted().joined(separator: ", ")
            checks.append(DoctorCheck(
                id: "primary-folders",
                title: "Primary Reaction Folders",
                severity: .error,
                summary: "\(unreadableCount) reaction \(unreadableCount == 1 ? "folder is" : "folders are") unreadable (\(names)); \(custody.localItems) local and \(custody.datalessItems) cloud-evicted items scanned.",
                remediation: "Check Finder permissions or macOS Privacy & Security folder access for those folders."
            ))
        } else if ambiguousCount > 0 {
            checks.append(DoctorCheck(
                id: "primary-folders",
                title: "Primary Reaction Folders",
                severity: .warning,
                summary: "\(custody.totalItems) items scanned (\(custody.localItems) local, \(custody.datalessItems) cloud-evicted), with \(ambiguousCount) case/Unicode-colliding filenames.",
                remediation: "Rename colliding files in Finder so cross-platform sync and search stay unambiguous."
            ))
        } else {
            checks.append(DoctorCheck(
                id: "primary-folders",
                title: "Primary Reaction Folders",
                severity: .ok,
                summary: "\(custody.totalItems) items across \(custody.reactions.count) reaction folders (\(custody.localItems) local, \(custody.datalessItems) cloud-evicted)."
            ))
        }

        // 3. Mounted external libraries
        let libraries = resolvedBindings.libraries(for: identity)
        let mountedCoverages = snapshot.rootCoverages.filter { $0.bindingID != nil }
        if libraries.isEmpty && mountedCoverages.isEmpty {
            checks.append(DoctorCheck(
                id: "mounted-libraries",
                title: "External Library Folders",
                severity: .ok,
                summary: "No external read-only libraries mounted."
            ))
        } else {
            let failing = mountedCoverages.filter { [.unavailable, .denied, .replaced, .failed].contains($0.status) }
            let truncated = mountedCoverages.filter { $0.status == .truncated }
            if !failing.isEmpty {
                let details = failing.map { "\($0.bindingID?.rawValue ?? "mounted") (\($0.status.rawValue))" }.joined(separator: ", ")
                checks.append(DoctorCheck(
                    id: "mounted-libraries",
                    title: "External Library Folders",
                    severity: .error,
                    summary: "\(failing.count) of \(max(libraries.count, mountedCoverages.count)) mounted libraries unavailable or blocked: \(details).",
                    remediation: "Reconnect the external drive or detach stale library mounts in Settings -> General -> Storage & Custody."
                ))
            } else if !truncated.isEmpty {
                let details = truncated.map { "\($0.bindingID?.rawValue ?? "mounted") (truncated)" }.joined(separator: ", ")
                checks.append(DoctorCheck(
                    id: "mounted-libraries",
                    title: "External Library Folders",
                    severity: .warning,
                    summary: "\(truncated.count) mounted \(truncated.count == 1 ? "library" : "libraries") reached depth/entry traversal limits: \(details).",
                    remediation: "Mount narrower subfolders or increase the library max depth if deeper files must be indexed."
                ))
            } else {
                let count = max(libraries.count, mountedCoverages.count)
                checks.append(DoctorCheck(
                    id: "mounted-libraries",
                    title: "External Library Folders",
                    severity: .ok,
                    summary: "\(count) mounted read-only \(count == 1 ? "library is" : "libraries are") reachable and complete."
                ))
            }
        }

        // 4. Verified replica destinations (read-only live drift check)
        let replicas = resolvedBindings.replicas(for: identity)
        if replicas.isEmpty {
            checks.append(DoctorCheck(
                id: "replicas",
                title: "Verified Replica Destinations",
                severity: .ok,
                summary: "No replica destinations configured."
            ))
        } else {
            let pendingIDs = Set(queueSnapshot.active.map(\.placeholderItemIdentifier))
            let driftReports = replicas.map {
                ReplicaDeliveryEngine.verifyDrift(
                    for: store,
                    binding: $0,
                    journal: resolvedJournal,
                    pendingItemIDs: pendingIDs
                )
            }
            let offlineCount = driftReports.filter { !$0.isDestinationReachable || $0.volumeMismatch || $0.errorMessage != nil }.count
            let missingTotal = driftReports.reduce(0) { $0 + $1.missingCount }
            let changedTotal = driftReports.reduce(0) { $0 + $1.changedCount }
            let pendingTotal = driftReports.reduce(0) { $0 + $1.pendingCount }
            let verifiedTotal = driftReports.reduce(0) { $0 + $1.verifiedCount }

            if offlineCount > 0 {
                checks.append(DoctorCheck(
                    id: "replicas",
                    title: "Verified Replica Destinations",
                    severity: .error,
                    summary: "\(offlineCount) of \(replicas.count) replica destinations offline or volume-mismatched (\(verifiedTotal) verified across reachable targets).",
                    remediation: "Reconnect the replica volume or re-verify the destination in Storage & Custody."
                ))
            } else if missingTotal > 0 || changedTotal > 0 || pendingTotal > 0 {
                checks.append(DoctorCheck(
                    id: "replicas",
                    title: "Verified Replica Destinations",
                    severity: .warning,
                    summary: "\(replicas.count) replica \(replicas.count == 1 ? "target" : "targets") reachable: \(verifiedTotal) verified, \(missingTotal) missing, \(changedTotal) changed, \(pendingTotal) pending.",
                    remediation: "Run 'like-button-host replicate --repair' or click Repair in Settings -> General -> Storage & Custody."
                ))
            } else {
                checks.append(DoctorCheck(
                    id: "replicas",
                    title: "Verified Replica Destinations",
                    severity: .ok,
                    summary: "All \(replicas.count) replica \(replicas.count == 1 ? "target" : "targets") verified live (\(verifiedTotal) matching SHA-256 copies)."
                ))
            }
        }

        // 5. Pending & incomplete media
        if custody.givenUpMediaJobCount > 0 || custody.incompleteItemCount > 0 {
            checks.append(DoctorCheck(
                id: "pending-media",
                title: "Pending & Incomplete Media",
                severity: .warning,
                summary: "\(custody.incompleteItemCount) incomplete items, \(custody.pendingMediaJobCount) queued retries, \(custody.givenUpMediaJobCount) failed retries.",
                remediation: "Open History -> Incomplete or Capture Activity to inspect or force retry on failed media downloads."
            ))
        } else if custody.pendingMediaJobCount > 0 {
            checks.append(DoctorCheck(
                id: "pending-media",
                title: "Pending & Incomplete Media",
                severity: .ok,
                summary: "\(custody.pendingMediaJobCount) media \(custody.pendingMediaJobCount == 1 ? "download is" : "downloads are") queued for background retry."
            ))
        } else {
            checks.append(DoctorCheck(
                id: "pending-media",
                title: "Pending & Incomplete Media",
                severity: .ok,
                summary: "No incomplete captures or pending media retries."
            ))
        }

        // 6. Site button checks
        let siteWarnings = custody.siteContracts.filter { $0.notFoundSince != nil }
        if !siteWarnings.isEmpty {
            let siteNames = siteWarnings.map(\.name).joined(separator: ", ")
            checks.append(DoctorCheck(
                id: "site-buttons",
                title: "Site Reaction Watchers",
                severity: .warning,
                summary: "Reaction controls were not found recently on: \(siteNames).",
                remediation: "Update the browser extension or verify site recording settings if a site changed its page layout."
            ))
        } else {
            checks.append(DoctorCheck(
                id: "site-buttons",
                title: "Site Reaction Watchers",
                severity: .ok,
                summary: "No site reaction-button failures reported."
            ))
        }

        // 7. Image provenance health
        if custody.provenanceIssueCount > 0 {
            checks.append(DoctorCheck(
                id: "image-provenance",
                title: "Image Provenance",
                severity: .warning,
                summary: "\(custody.provenanceIssueCount) of \(custody.provenanceScannedImages) scanned local images have missing or mismatched embedded metadata.",
                remediation: "Inspect affected images in Archive Health or re-save provenance metadata."
            ))
        } else {
            checks.append(DoctorCheck(
                id: "image-provenance",
                title: "Image Provenance",
                severity: .ok,
                summary: custody.provenanceScannedImages == 0
                    ? "No local images scanned."
                    : "\(custody.provenanceHealthyImages) of \(custody.provenanceScannedImages) scanned local images have matching provenance."
            ))
        }

        let overall = checks.map(\.severity).max() ?? .ok
        return StoreDoctorReport(
            generatedAt: now,
            storePath: store.rootDirectory.nativePath,
            storeIdentity: identity?.rawValue.uuidString,
            overallSeverity: overall,
            checks: checks
        )
    }

    package static func renderText(_ report: StoreDoctorReport) -> String {
        var lines: [String] = []
        lines.append("Universal Like Button Doctor — \(report.overallSeverity.rawValue.uppercased())")
        lines.append("Store: \(report.storePath)")
        lines.append("Store ID: \(report.storeIdentity ?? "(unresolved)")")
        lines.append("")
        for check in report.checks {
            let tag: String
            switch check.severity {
            case .ok: tag = "[OK]"
            case .warning: tag = "[WARN]"
            case .error: tag = "[FAIL]"
            }
            lines.append("\(tag) \(check.title): \(check.summary)")
            if let remediation = check.remediation {
                lines.append("  -> \(remediation)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
