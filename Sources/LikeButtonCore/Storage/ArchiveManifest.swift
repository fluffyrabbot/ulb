// SPDX-License-Identifier: MIT

import Foundation

/// Versioned checksum manifest recording logical root IDs (independent of host paths),
/// relative components, streaming raw SHA-256 digests, logical ULB `ContentDigest`s,
/// companion integrity, package member digests, and explicit excluded/unverifiable entries.
public struct ArchiveManifest: Codable, Sendable, Equatable {
    public static let schemaVersion = 1
    public static let primaryRootID = "primary"

    public enum PackageMemberPolicy: String, Codable, Sendable, Equatable {
        case recursiveRegularFiles = "recursive-regular-files"
    }

    public struct Scope: Codable, Sendable, Equatable {
        public var includeMountedRoots: Bool
        public var reactionFilter: ReactionID?
        public var packageMemberPolicy: PackageMemberPolicy

        public init(
            includeMountedRoots: Bool = true,
            reactionFilter: ReactionID? = nil,
            packageMemberPolicy: PackageMemberPolicy = .recursiveRegularFiles
        ) {
            self.includeMountedRoots = includeMountedRoots
            self.reactionFilter = reactionFilter
            self.packageMemberPolicy = packageMemberPolicy
        }
    }

    public struct RootDescriptor: Codable, Sendable, Equatable {
        public var rootID: String
        public var kind: RootKind
        public var generation: UInt64
        public var coverageStatus: RootCoverageStatus
        public var reason: String?
        public var truncatedEntryCount: Int

        public init(
            rootID: String,
            kind: RootKind,
            generation: UInt64,
            coverageStatus: RootCoverageStatus,
            reason: String? = nil,
            truncatedEntryCount: Int = 0
        ) {
            self.rootID = rootID
            self.kind = kind
            self.generation = generation
            self.coverageStatus = coverageStatus
            self.reason = reason
            self.truncatedEntryCount = truncatedEntryCount
        }
    }

    public struct CompanionDigest: Codable, Sendable, Equatable {
        public var fileName: String
        public var byteLength: Int64
        public var rawSHA256: String
        public var hasMetadataConflict: Bool
        public var conflictDetails: [String]

        public init(
            fileName: String,
            byteLength: Int64,
            rawSHA256: String,
            hasMetadataConflict: Bool = false,
            conflictDetails: [String] = []
        ) {
            self.fileName = fileName
            self.byteLength = byteLength
            self.rawSHA256 = rawSHA256
            self.hasMetadataConflict = hasMetadataConflict
            self.conflictDetails = conflictDetails
        }
    }

    public struct PackageMemberDigest: Codable, Sendable, Equatable {
        public var relativeComponents: [String]
        public var byteLength: Int64
        public var rawSHA256: String

        public init(relativeComponents: [String], byteLength: Int64, rawSHA256: String) {
            self.relativeComponents = relativeComponents
            self.byteLength = byteLength
            self.rawSHA256 = rawSHA256
        }
    }

    public struct Entry: Codable, Sendable, Equatable {
        public var rootID: String
        public var reactionID: ReactionID
        public var reactionFolder: String
        public var relativeComponents: [String]
        public var itemID: ItemID
        public var kind: String
        public var byteLength: Int64
        public var rawSHA256: String
        public var logicalContentSHA256: String?
        public var originalAcquisitionSHA256: String?
        public var companion: CompanionDigest?
        public var packageMembers: [PackageMemberDigest]?

        public init(
            rootID: String,
            reactionID: ReactionID,
            reactionFolder: String,
            relativeComponents: [String],
            itemID: ItemID,
            kind: String,
            byteLength: Int64,
            rawSHA256: String,
            logicalContentSHA256: String? = nil,
            originalAcquisitionSHA256: String? = nil,
            companion: CompanionDigest? = nil,
            packageMembers: [PackageMemberDigest]? = nil
        ) {
            self.rootID = rootID
            self.reactionID = reactionID
            self.reactionFolder = reactionFolder
            self.relativeComponents = relativeComponents
            self.itemID = itemID
            self.kind = kind
            self.byteLength = byteLength
            self.rawSHA256 = rawSHA256
            self.logicalContentSHA256 = logicalContentSHA256
            self.originalAcquisitionSHA256 = originalAcquisitionSHA256
            self.companion = companion
            self.packageMembers = packageMembers
        }
    }

    public enum ExclusionReason: String, Codable, Sendable, Equatable {
        case datalessCloudFile = "dataless-cloud-file"
        case unreadable
        case ambiguousCollision = "ambiguous-collision"
        case rootUnavailable = "root-unavailable"
        case rootDenied = "root-denied"
        case rootReplaced = "root-replaced"
        case rootTruncated = "root-truncated"
        case rootFailed = "root-failed"
        case changedDuringRead = "changed-during-read"
        case symlinkRefused = "symlink-refused"
        case unsupportedEntry = "unsupported-entry"
    }

    public struct ExcludedEntry: Codable, Sendable, Equatable {
        public var rootID: String
        public var itemID: ItemID?
        public var relativeComponents: [String]
        public var reason: ExclusionReason
        public var detail: String?

        public init(
            rootID: String,
            itemID: ItemID? = nil,
            relativeComponents: [String] = [],
            reason: ExclusionReason,
            detail: String? = nil
        ) {
            self.rootID = rootID
            self.itemID = itemID
            self.relativeComponents = relativeComponents
            self.reason = reason
            self.detail = detail
        }
    }

    public var schemaVersion: Int
    public var generatedAt: String
    public var storeIdentity: String?
    public var scope: Scope
    public var roots: [RootDescriptor]
    public var entries: [Entry]
    public var excluded: [ExcludedEntry]

    public var isComplete: Bool {
        excluded.isEmpty && roots.allSatisfy { $0.coverageStatus.isComplete }
    }

    public init(
        schemaVersion: Int = ArchiveManifest.schemaVersion,
        generatedAt: String = ItemDescription.text(of: Date()),
        storeIdentity: String?,
        scope: Scope,
        roots: [RootDescriptor],
        entries: [Entry],
        excluded: [ExcludedEntry]
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.storeIdentity = storeIdentity
        self.scope = scope
        self.roots = roots
        self.entries = entries
        self.excluded = excluded
    }
}

/// Four explicit exit statuses emitted by `ArchiveVerifier.verify` and the CLI `verify` command.
public enum ArchiveVerificationStatus: String, Codable, Sendable, Equatable {
    /// Every entry and companion verified cleanly with zero discrepancies and zero incomplete roots.
    case verified
    /// One or more files are missing, byte-length mismatched, hash-corrupted, conflicting, or unexpected.
    case changed
    /// Verification could not read every file completely (offline, evicted, unreadable, truncated, or changed mid-read).
    case incomplete
    /// Manifest itself is malformed, unsupported, contains unsafe/traversal paths, or has duplicate/ambiguous entries.
    case invalid

    public var exitCode: Int32 {
        switch self {
        case .verified: 0
        case .changed: 1
        case .incomplete: 2
        case .invalid: 3
        }
    }
}

public struct ArchiveVerificationFinding: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, Equatable {
        case missing
        case byteLengthMismatch = "byte-length-mismatch"
        case digestMismatch = "digest-mismatch"
        case companionMissing = "companion-missing"
        case companionMismatch = "companion-mismatch"
        case companionMetadataConflict = "companion-metadata-conflict"
        case packageMemberMismatch = "package-member-mismatch"
        case unexpectedFile = "unexpected-file"
        case datalessCloudFile = "dataless-cloud-file"
        case unreadable
        case changedDuringRead = "changed-during-read"
        case rootIncomplete = "root-incomplete"
        case manifestExcluded = "manifest-excluded"
        case invalidManifest = "invalid-manifest"
    }

    public var severity: ArchiveVerificationStatus
    public var kind: Kind
    public var rootID: String?
    public var itemID: ItemID?
    public var detail: String

    public init(
        severity: ArchiveVerificationStatus,
        kind: Kind,
        rootID: String? = nil,
        itemID: ItemID? = nil,
        detail: String
    ) {
        self.severity = severity
        self.kind = kind
        self.rootID = rootID
        self.itemID = itemID
        self.detail = detail
    }
}

public struct ArchiveVerificationReport: Codable, Sendable, Equatable {
    public var status: ArchiveVerificationStatus
    public var verifiedEntryCount: Int
    public var totalManifestEntryCount: Int
    public var changedCount: Int
    public var incompleteCount: Int
    public var invalidCount: Int
    public var findings: [ArchiveVerificationFinding]

    public init(
        status: ArchiveVerificationStatus,
        verifiedEntryCount: Int,
        totalManifestEntryCount: Int,
        changedCount: Int,
        incompleteCount: Int,
        invalidCount: Int,
        findings: [ArchiveVerificationFinding]
    ) {
        self.status = status
        self.verifiedEntryCount = verifiedEntryCount
        self.totalManifestEntryCount = totalManifestEntryCount
        self.changedCount = changedCount
        self.incompleteCount = incompleteCount
        self.invalidCount = invalidCount
        self.findings = findings
    }
}

/// Streaming raw-SHA-256 manifest generator and verifier honoring cloud-eviction safety,
/// symlink refusal, isolated per-root I/O lanes, and before/after fingerprint validation.
public enum ArchiveVerifier: Sendable {
    private enum StreamHashResult: Sendable {
        case hashed(byteLength: Int64, rawSHA256: String)
        case dataless
        case missing
        case unreadable(String)
        case changedDuringRead
        case symlinkRefused
    }

    /// Generates a versioned `ArchiveManifest` across `store` without mutating any files or
    /// materializing cloud-evicted placeholders.
    public static func generateManifest(
        for store: ItemStore,
        includeMountedRoots: Bool = true,
        reactionFilter: ReactionID? = nil
    ) -> ArchiveManifest {
        let snapshot = store.snapshot(preparing: false, digestingContent: false)
        let reactionsByID = Dictionary(snapshot.reactions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let scope = ArchiveManifest.Scope(
            includeMountedRoots: includeMountedRoots,
            reactionFilter: reactionFilter,
            packageMemberPolicy: .recursiveRegularFiles
        )

        var roots: [ArchiveManifest.RootDescriptor] = []
        var excluded: [ArchiveManifest.ExcludedEntry] = []

        for cov in snapshot.rootCoverages {
            if !includeMountedRoots, cov.bindingID != nil { continue }
            let rootID = cov.bindingID?.rawValue ?? ArchiveManifest.primaryRootID
            roots.append(ArchiveManifest.RootDescriptor(
                rootID: rootID,
                kind: cov.kind,
                generation: cov.bindingGeneration,
                coverageStatus: cov.status,
                reason: cov.reason,
                truncatedEntryCount: cov.truncatedEntryCount
            ))
            if !cov.isComplete {
                excluded.append(ArchiveManifest.ExcludedEntry(
                    rootID: rootID,
                    reason: exclusionReason(for: cov.status),
                    detail: cov.reason
                ))
            }
        }
        for (folder, reason) in snapshot.unreadableFolders.sorted(by: { $0.key < $1.key }) {
            excluded.append(ArchiveManifest.ExcludedEntry(
                rootID: ArchiveManifest.primaryRootID,
                relativeComponents: folder.isEmpty ? [] : [folder],
                reason: .unreadable,
                detail: reason
            ))
        }
        for ambiguous in snapshot.ambiguousItemIDs.sorted(by: { $0.rawValue < $1.rawValue }) {
            let locator = ItemLocator(itemID: ambiguous)
            if !includeMountedRoots, locator?.isMounted == true { continue }
            excluded.append(ArchiveManifest.ExcludedEntry(
                rootID: locator?.bindingID?.rawValue ?? ArchiveManifest.primaryRootID,
                itemID: ambiguous,
                relativeComponents: locator?.relativeComponents ?? [],
                reason: .ambiguousCollision,
                detail: "Multiple case- or Unicode-colliding files match this identifier."
            ))
        }

        var entries: [ArchiveManifest.Entry] = []
        let authSnapshot = store.rootAuthorizationSnapshot()
        let sortedItems = snapshot.items.sorted { $0.id.rawValue < $1.id.rawValue }
        for item in sortedItems {
            if let reactionFilter, item.reactionIdentifier != reactionFilter { continue }
            guard let locator = ItemLocator(itemID: item.id),
                  let reaction = reactionsByID[item.reactionIdentifier]
            else { continue }
            if !includeMountedRoots, locator.isMounted { continue }

            let rootID = locator.bindingID?.rawValue ?? ArchiveManifest.primaryRootID
            let bindingID = locator.bindingID

            if snapshot.datalessItems.contains(item.id) {
                excluded.append(ArchiveManifest.ExcludedEntry(
                    rootID: rootID,
                    itemID: item.id,
                    relativeComponents: locator.relativeComponents,
                    reason: .datalessCloudFile,
                    detail: "Cloud-evicted file was skipped without materializing."
                ))
                continue
            }

            let fileURL: URL
            do {
                fileURL = try store.itemRepository.validatedFileURL(of: item, authSnapshot: authSnapshot)
            } catch {
                excluded.append(ArchiveManifest.ExcludedEntry(
                    rootID: rootID,
                    itemID: item.id,
                    relativeComponents: locator.relativeComponents,
                    reason: .unreadable,
                    detail: error.localizedDescription
                ))
                continue
            }

            let stat = try? RootIOExecutor.shared.perform(for: bindingID) {
                SnapshotEntryCache.FileStat.of(fileURL)
            }
            if stat?.isDirectory == true {
                // Package directory: deterministically hash every regular member file inside it.
                let packageResult = hashPackage(
                    at: fileURL,
                    bindingID: bindingID,
                    isFileDataless: store.itemRepository.isFileDataless
                )
                switch packageResult {
                case .success(let hashed):
                    let companionInfo = hashCompanionIfPresent(
                        for: fileURL,
                        bindingID: bindingID,
                        isFileDataless: store.itemRepository.isFileDataless
                    )
                    entries.append(ArchiveManifest.Entry(
                        rootID: rootID,
                        reactionID: item.reactionIdentifier,
                        reactionFolder: reaction.folderName,
                        relativeComponents: locator.relativeComponents,
                        itemID: item.id,
                        kind: ItemKind(of: item).name,
                        byteLength: hashed.totalBytes,
                        rawSHA256: hashed.aggregateSHA256,
                        logicalContentSHA256: hashed.aggregateSHA256,
                        originalAcquisitionSHA256: companionInfo?.originalAcquisitionSHA256,
                        companion: companionInfo?.digest,
                        packageMembers: hashed.members
                    ))
                case .failure(let issue):
                    excluded.append(ArchiveManifest.ExcludedEntry(
                        rootID: rootID,
                        itemID: item.id,
                        relativeComponents: locator.relativeComponents,
                        reason: issue.reason,
                        detail: issue.detail
                    ))
                }
                continue
            }

            switch streamHashRegularFile(
                at: fileURL,
                bindingID: bindingID,
                isFileDataless: store.itemRepository.isFileDataless
            ) {
            case .hashed(let byteLength, let rawSHA256):
                let isImage = ItemKind(of: item) == .images
                let logicalSHA256: String
                if isImage, let logical = try? RootIOExecutor.shared.perform(for: bindingID, {
                    try ContentDigest.ofFile(fileURL, isPicture: true)
                }) {
                    logicalSHA256 = logical.description
                } else {
                    logicalSHA256 = rawSHA256
                }
                let companionInfo = hashCompanionIfPresent(
                    for: fileURL,
                    bindingID: bindingID,
                    isFileDataless: store.itemRepository.isFileDataless
                )
                entries.append(ArchiveManifest.Entry(
                    rootID: rootID,
                    reactionID: item.reactionIdentifier,
                    reactionFolder: reaction.folderName,
                    relativeComponents: locator.relativeComponents,
                    itemID: item.id,
                    kind: ItemKind(of: item).name,
                    byteLength: byteLength,
                    rawSHA256: rawSHA256,
                    logicalContentSHA256: logicalSHA256,
                    originalAcquisitionSHA256: companionInfo?.originalAcquisitionSHA256,
                    companion: companionInfo?.digest
                ))
            case .dataless:
                excluded.append(ArchiveManifest.ExcludedEntry(
                    rootID: rootID, itemID: item.id, relativeComponents: locator.relativeComponents,
                    reason: .datalessCloudFile, detail: "Cloud-evicted file skipped."
                ))
            case .changedDuringRead:
                excluded.append(ArchiveManifest.ExcludedEntry(
                    rootID: rootID, itemID: item.id, relativeComponents: locator.relativeComponents,
                    reason: .changedDuringRead, detail: "File changed while computing SHA-256."
                ))
            case .symlinkRefused:
                excluded.append(ArchiveManifest.ExcludedEntry(
                    rootID: rootID, itemID: item.id, relativeComponents: locator.relativeComponents,
                    reason: .symlinkRefused, detail: "Symbolic link refused."
                ))
            case .missing, .unreadable:
                excluded.append(ArchiveManifest.ExcludedEntry(
                    rootID: rootID, itemID: item.id, relativeComponents: locator.relativeComponents,
                    reason: .unreadable, detail: "File could not be read."
                ))
            }
        }

        return ArchiveManifest(
            schemaVersion: ArchiveManifest.schemaVersion,
            generatedAt: ItemDescription.text(of: Date()),
            storeIdentity: store.identity?.description,
            scope: scope,
            roots: roots,
            entries: entries,
            excluded: excluded
        )
    }

    /// Verifies `manifestData` against `store`, returning one of four explicit statuses
    /// (`verified`, `changed`, `incomplete`, `invalid`).
    public static func verify(
        manifestData: Data,
        against store: ItemStore
    ) -> ArchiveVerificationReport {
        let manifest: ArchiveManifest
        do {
            manifest = try StoreCodec.decoder.decode(ArchiveManifest.self, from: manifestData)
        } catch {
            return invalidReport("Malformed manifest JSON: \(error.localizedDescription)")
        }

        if let validationError = validate(manifest: manifest) {
            return invalidReport(validationError)
        }

        var findings: [ArchiveVerificationFinding] = []
        var verifiedCount = 0

        // Any exclusions recorded when generating the manifest itself render verification incomplete.
        for ex in manifest.excluded {
            findings.append(ArchiveVerificationFinding(
                severity: .incomplete,
                kind: .manifestExcluded,
                rootID: ex.rootID,
                itemID: ex.itemID,
                detail: "Manifest excluded entry (\(ex.reason.rawValue)): \(ex.detail ?? "")"
            ))
        }

        let liveSnapshot = store.snapshot(preparing: false, digestingContent: false)
        let coveragesByRootID: [String: RootCoverage] = Dictionary(
            liveSnapshot.rootCoverages.map { ($0.bindingID?.rawValue ?? ArchiveManifest.primaryRootID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let mountedBindingsByID = Dictionary(
            store.mountedBindings().map { ($0.bindingID.rawValue, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // Verify live root completeness for every root declared in the manifest.
        var unavailableRoots: Set<String> = []
        for root in manifest.roots {
            if !root.coverageStatus.isComplete {
                findings.append(ArchiveVerificationFinding(
                    severity: .incomplete,
                    kind: .rootIncomplete,
                    rootID: root.rootID,
                    detail: "Manifest recorded incomplete coverage (\(root.coverageStatus.rawValue)) for root '\(root.rootID)'."
                ))
            }
            if root.rootID != ArchiveManifest.primaryRootID, mountedBindingsByID[root.rootID] == nil {
                unavailableRoots.insert(root.rootID)
                findings.append(ArchiveVerificationFinding(
                    severity: .incomplete,
                    kind: .rootIncomplete,
                    rootID: root.rootID,
                    detail: "Mounted root '\(root.rootID)' is not currently attached to this store."
                ))
                continue
            }
            if let liveCov = coveragesByRootID[root.rootID], !liveCov.isComplete {
                if [.unavailable, .denied, .replaced, .failed].contains(liveCov.status) {
                    unavailableRoots.insert(root.rootID)
                }
                findings.append(ArchiveVerificationFinding(
                    severity: .incomplete,
                    kind: .rootIncomplete,
                    rootID: root.rootID,
                    detail: "Root '\(root.rootID)' is currently \(liveCov.status.rawValue): \(liveCov.reason ?? "incomplete")"
                ))
            }
        }

        if !liveSnapshot.ambiguousItemIDs.isEmpty {
            for ambiguous in liveSnapshot.ambiguousItemIDs.sorted(by: { $0.rawValue < $1.rawValue }) {
                findings.append(ArchiveVerificationFinding(
                    severity: .incomplete,
                    kind: .rootIncomplete,
                    itemID: ambiguous,
                    detail: "Ambiguous case- or Unicode-colliding filename present on disk."
                ))
            }
        }

        // Verify every declared manifest entry by streaming its bytes with before/after fingerprint checks.
        var manifestKeys: Set<String> = []
        for entry in manifest.entries {
            let entryKey = "\(entry.rootID)|\(entry.reactionFolder)|\(entry.relativeComponents.joined(separator: "/"))"
            manifestKeys.insert(entryKey)

            if unavailableRoots.contains(entry.rootID) {
                findings.append(ArchiveVerificationFinding(
                    severity: .incomplete,
                    kind: .rootIncomplete,
                    rootID: entry.rootID,
                    itemID: entry.itemID,
                    detail: "Skipped entry because root '\(entry.rootID)' is currently unavailable."
                ))
                continue
            }

            let bindingID: RootBindingID? = entry.rootID == ArchiveManifest.primaryRootID
                ? nil
                : RootBindingID(rawValue: entry.rootID)
            guard let targetURL = resolveEntryURL(
                entry: entry,
                primaryRoot: store.rootDirectory,
                mountedBindings: mountedBindingsByID
            ) else {
                findings.append(ArchiveVerificationFinding(
                    severity: .incomplete,
                    kind: .rootIncomplete,
                    rootID: entry.rootID,
                    itemID: entry.itemID,
                    detail: "Could not resolve root '\(entry.rootID)'."
                ))
                continue
            }

            var entryOK = true

            if let expectedMembers = entry.packageMembers {
                let packageResult = hashPackage(
                    at: targetURL,
                    bindingID: bindingID,
                    isFileDataless: store.itemRepository.isFileDataless
                )
                switch packageResult {
                case .success(let hashed):
                    if hashed.aggregateSHA256 != entry.rawSHA256 || hashed.members != expectedMembers {
                        entryOK = false
                        findings.append(ArchiveVerificationFinding(
                            severity: .changed,
                            kind: .packageMemberMismatch,
                            rootID: entry.rootID,
                            itemID: entry.itemID,
                            detail: "Package contents changed at '\(entry.relativeComponents.joined(separator: "/"))'."
                        ))
                    }
                case .failure(let issue):
                    entryOK = false
                    let isMissing = issue.reason == .unreadable && !FileManager.default.fileExists(atPath: targetURL.nativePath)
                    findings.append(ArchiveVerificationFinding(
                        severity: isMissing ? .changed : .incomplete,
                        kind: isMissing ? .missing : .unreadable,
                        rootID: entry.rootID,
                        itemID: entry.itemID,
                        detail: issue.detail
                    ))
                }
            } else {
                switch streamHashRegularFile(
                    at: targetURL,
                    bindingID: bindingID,
                    isFileDataless: store.itemRepository.isFileDataless
                ) {
                case .hashed(let byteLength, let rawSHA256):
                    if byteLength != entry.byteLength {
                        entryOK = false
                        findings.append(ArchiveVerificationFinding(
                            severity: .changed,
                            kind: .byteLengthMismatch,
                            rootID: entry.rootID,
                            itemID: entry.itemID,
                            detail: "Expected \(entry.byteLength) bytes, found \(byteLength) bytes."
                        ))
                    } else if rawSHA256 != entry.rawSHA256 {
                        entryOK = false
                        findings.append(ArchiveVerificationFinding(
                            severity: .changed,
                            kind: .digestMismatch,
                            rootID: entry.rootID,
                            itemID: entry.itemID,
                            detail: "Expected SHA-256 \(entry.rawSHA256), found \(rawSHA256)."
                        ))
                    }
                case .missing:
                    entryOK = false
                    findings.append(ArchiveVerificationFinding(
                        severity: .changed,
                        kind: .missing,
                        rootID: entry.rootID,
                        itemID: entry.itemID,
                        detail: "File is missing at expected path."
                    ))
                case .dataless:
                    entryOK = false
                    findings.append(ArchiveVerificationFinding(
                        severity: .incomplete,
                        kind: .datalessCloudFile,
                        rootID: entry.rootID,
                        itemID: entry.itemID,
                        detail: "File is cloud-evicted (dataless) and cannot be hashed locally."
                    ))
                case .changedDuringRead:
                    entryOK = false
                    findings.append(ArchiveVerificationFinding(
                        severity: .incomplete,
                        kind: .changedDuringRead,
                        rootID: entry.rootID,
                        itemID: entry.itemID,
                        detail: "File was modified while hashing."
                    ))
                case .symlinkRefused, .unreadable:
                    entryOK = false
                    findings.append(ArchiveVerificationFinding(
                        severity: .incomplete,
                        kind: .unreadable,
                        rootID: entry.rootID,
                        itemID: entry.itemID,
                        detail: "File could not be opened safely for verification."
                    ))
                }
            }

            // Verify sibling `.ulb.json` companion if declared in manifest OR present on disk (single bounded read).
            if let expectedCompanion = entry.companion {
                let compURL = targetURL.deletingLastPathComponent()
                    .appending(path: expectedCompanion.fileName, directoryHint: .notDirectory)
                switch readCompanionBounded(
                    at: compURL,
                    bindingID: bindingID,
                    isFileDataless: store.itemRepository.isFileDataless
                ) {
                case .read(let bytes, let hash, let comp):
                    if bytes != expectedCompanion.byteLength || hash != expectedCompanion.rawSHA256 {
                        entryOK = false
                        findings.append(ArchiveVerificationFinding(
                            severity: .changed,
                            kind: .companionMismatch,
                            rootID: entry.rootID,
                            itemID: entry.itemID,
                            detail: "Companion '\(expectedCompanion.fileName)' digest mismatch."
                        ))
                    }
                    if let comp {
                        let record = (try? RootIOExecutor.shared.perform(for: bindingID) {
                            StoreCodec.readRecord(of: targetURL) ?? ImageMetadata.readRecord(of: targetURL)
                        }) ?? nil
                        let resolution = PortableCompanion.resolve(
                            record: record,
                            companion: comp,
                            expectedFileName: targetURL.lastPathComponent
                        )
                        if resolution.hasConflict {
                            entryOK = false
                            findings.append(ArchiveVerificationFinding(
                                severity: .changed,
                                kind: .companionMetadataConflict,
                                rootID: entry.rootID,
                                itemID: entry.itemID,
                                detail: "Companion conflicts with file record: \(resolution.conflictDetails.joined(separator: ", "))."
                            ))
                        }
                    }
                case .missing:
                    entryOK = false
                    findings.append(ArchiveVerificationFinding(
                        severity: .changed,
                        kind: .companionMissing,
                        rootID: entry.rootID,
                        itemID: entry.itemID,
                        detail: "Declared companion '\(expectedCompanion.fileName)' is missing."
                    ))
                case .dataless:
                    entryOK = false
                    findings.append(ArchiveVerificationFinding(
                        severity: .incomplete,
                        kind: .datalessCloudFile,
                        rootID: entry.rootID,
                        itemID: entry.itemID,
                        detail: "Companion '\(expectedCompanion.fileName)' is cloud-evicted."
                    ))
                case .unreadable:
                    entryOK = false
                    findings.append(ArchiveVerificationFinding(
                        severity: .incomplete,
                        kind: .unreadable,
                        rootID: entry.rootID,
                        itemID: entry.itemID,
                        detail: "Companion '\(expectedCompanion.fileName)' could not be read cleanly."
                    ))
                }
            }

            if entryOK {
                verifiedCount += 1
            }
        }

        // Detect unexpected extra items inside roots covered by the manifest scope.
        let declaredRootIDs = Set(manifest.roots.map(\.rootID))
        let reactionsByID = Dictionary(liveSnapshot.reactions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for liveItem in liveSnapshot.items {
            if let reactionFilter = manifest.scope.reactionFilter, liveItem.reactionIdentifier != reactionFilter {
                continue
            }
            guard let locator = ItemLocator(itemID: liveItem.id),
                  let reaction = reactionsByID[liveItem.reactionIdentifier]
            else { continue }
            if !manifest.scope.includeMountedRoots, locator.isMounted { continue }
            let rootID = locator.bindingID?.rawValue ?? ArchiveManifest.primaryRootID
            guard declaredRootIDs.contains(rootID) else { continue }
            let key = "\(rootID)|\(reaction.folderName)|\(locator.relativeComponents.joined(separator: "/"))"
            if !manifestKeys.contains(key) {
                findings.append(ArchiveVerificationFinding(
                    severity: .changed,
                    kind: .unexpectedFile,
                    rootID: rootID,
                    itemID: liveItem.id,
                    detail: "Unexpected item present on disk that was not listed in the manifest."
                ))
            }
        }

        let invalidCount = findings.count { $0.severity == .invalid }
        let changedCount = findings.count { $0.severity == .changed }
        let incompleteCount = findings.count { $0.severity == .incomplete }
        let finalStatus: ArchiveVerificationStatus
        if invalidCount > 0 {
            finalStatus = .invalid
        } else if changedCount > 0 {
            finalStatus = .changed
        } else if incompleteCount > 0 {
            finalStatus = .incomplete
        } else {
            finalStatus = .verified
        }

        return ArchiveVerificationReport(
            status: finalStatus,
            verifiedEntryCount: verifiedCount,
            totalManifestEntryCount: manifest.entries.count,
            changedCount: changedCount,
            incompleteCount: incompleteCount,
            invalidCount: invalidCount,
            findings: findings
        )
    }

    // MARK: - Validation & Streaming Helpers

    private static func invalidReport(_ message: String) -> ArchiveVerificationReport {
        ArchiveVerificationReport(
            status: .invalid,
            verifiedEntryCount: 0,
            totalManifestEntryCount: 0,
            changedCount: 0,
            incompleteCount: 0,
            invalidCount: 1,
            findings: [ArchiveVerificationFinding(severity: .invalid, kind: .invalidManifest, detail: message)]
        )
    }

    private static func validate(manifest: ArchiveManifest) -> String? {
        guard manifest.schemaVersion == ArchiveManifest.schemaVersion else {
            return "Unsupported manifest schemaVersion \(manifest.schemaVersion) (expected \(ArchiveManifest.schemaVersion))."
        }
        guard !manifest.roots.isEmpty else {
            return "Manifest declares no roots."
        }
        var seenRootIDs: Set<String> = []
        for root in manifest.roots {
            if root.rootID != ArchiveManifest.primaryRootID, RootBindingID(rawValue: root.rootID) == nil {
                return "Invalid rootID '\(root.rootID)' in manifest."
            }
            guard seenRootIDs.insert(root.rootID).inserted else {
                return "Duplicate rootID '\(root.rootID)' in manifest."
            }
        }
        guard seenRootIDs.contains(ArchiveManifest.primaryRootID) else {
            return "Manifest is missing the required '\(ArchiveManifest.primaryRootID)' root."
        }
        var seenCanonicalEntries: Set<String> = []
        for entry in manifest.entries {
            guard seenRootIDs.contains(entry.rootID) else {
                return "Entry references undeclared rootID '\(entry.rootID)'."
            }
            guard !entry.relativeComponents.isEmpty,
                  VerifiedPath.isComponent(entry.reactionFolder),
                  !entry.reactionFolder.hasPrefix("."),
                  entry.relativeComponents.allSatisfy({ VerifiedPath.isComponent($0) && !$0.hasPrefix(".") })
            else {
                return "Entry contains unsafe or invalid path components for '\(entry.itemID.rawValue)'."
            }
            guard isValidSHA256Hex(entry.rawSHA256), entry.byteLength >= 0 else {
                return "Entry '\(entry.itemID.rawValue)' has invalid SHA-256 digest or negative byte length."
            }
            if let companion = entry.companion {
                guard VerifiedPath.isComponent(companion.fileName),
                      PortableCompanion.isCompanionFileName(companion.fileName),
                      isValidSHA256Hex(companion.rawSHA256),
                      companion.byteLength >= 0
                else {
                    return "Entry '\(entry.itemID.rawValue)' has invalid companion descriptor."
                }
            }
            let folded = "\(entry.rootID)|\(PortableFileName.composed(entry.reactionFolder).lowercased())|\(entry.relativeComponents.map { PortableFileName.composed($0).lowercased() }.joined(separator: "/"))"
            guard seenCanonicalEntries.insert(folded).inserted else {
                return "Duplicate or case-colliding manifest entry for '\(entry.itemID.rawValue)'."
            }
        }
        return nil
    }

    private static func isValidSHA256Hex(_ hex: String) -> Bool {
        guard hex.utf8.count == 64 else { return false }
        return hex.unicodeScalars.allSatisfy { s in
            (s.value >= 48 && s.value <= 57) || (s.value >= 97 && s.value <= 102)
        }
    }

    private static func resolveEntryURL(
        entry: ArchiveManifest.Entry,
        primaryRoot: URL,
        mountedBindings: [String: MountedRootBinding]
    ) -> URL? {
        var base: URL
        if entry.rootID == ArchiveManifest.primaryRootID {
            base = primaryRoot.appending(path: entry.reactionFolder, directoryHint: .isDirectory)
        } else {
            guard let binding = mountedBindings[entry.rootID] else { return nil }
            base = binding.rootDirectory
        }
        for component in entry.relativeComponents.dropLast() {
            base = base.appending(path: component, directoryHint: .isDirectory)
        }
        guard let leaf = entry.relativeComponents.last else { return nil }
        return base.appending(path: leaf, directoryHint: .notDirectory)
    }

    private static func streamHashRegularFile(
        at url: URL,
        bindingID: RootBindingID?,
        isFileDataless: @escaping @Sendable (URL) -> Bool
    ) -> StreamHashResult {
        do {
            return try RootIOExecutor.shared.perform(for: bindingID) {
                guard let before = SnapshotEntryCache.FileStat.of(url) else {
                    if FileManager.default.fileExists(atPath: url.nativePath) {
                        return .symlinkRefused
                    }
                    return .missing
                }
                if before.hasDatalessFlag || isFileDataless(url) || FileAvailability.hasCloudPlaceholder(for: url) {
                    return .dataless
                }
                guard !before.isDirectory else {
                    return .unreadable("Expected regular file, found directory.")
                }

                let reader: FileHandle
                do {
                    reader = try VerifiedPath.reader(url)
                } catch let posix as POSIXError where posix.code == .ENOENT {
                    return .missing
                } catch let posix as POSIXError where posix.code == .ELOOP {
                    return .symlinkRefused
                } catch {
                    return .unreadable(error.localizedDescription)
                }
                defer { try? reader.close() }

                var digester = ContentDigester()
                var totalBytes: Int64 = 0
                var isAtEnd = false
                while !isAtEnd {
                    do {
                        let readChunk: () throws -> Void = {
                            guard let chunk = try reader.read(upToCount: 1 << 20), !chunk.isEmpty else {
                                isAtEnd = true
                                return
                            }
                            totalBytes += Int64(chunk.count)
                            digester.update(chunk)
                        }
                        #if canImport(ObjectiveC)
                        try autoreleasepool(invoking: readChunk)
                        #else
                        try readChunk()
                        #endif
                    } catch {
                        return .unreadable(error.localizedDescription)
                    }
                }

                guard let after = SnapshotEntryCache.FileStat.of(url),
                      before.fingerprint.matchesContentIdentity(of: after.fingerprint),
                      totalBytes == after.fingerprint.fileSize
                else {
                    return .changedDuringRead
                }
                return .hashed(byteLength: totalBytes, rawSHA256: digester.finalized().description)
            }
        } catch {
            return .unreadable(error.localizedDescription)
        }
    }

    private struct PackageHashSuccess {
        let totalBytes: Int64
        let aggregateSHA256: String
        let members: [ArchiveManifest.PackageMemberDigest]
    }

    private struct PackageHashFailure: Error {
        let reason: ArchiveManifest.ExclusionReason
        let detail: String
    }

    private static func hashPackage(
        at packageURL: URL,
        bindingID: RootBindingID?,
        isFileDataless: @escaping @Sendable (URL) -> Bool
    ) -> Result<PackageHashSuccess, PackageHashFailure> {
        let walked = DirectoryWalker.walk(
            rootDirectory: packageURL,
            bindingID: bindingID,
            options: DirectoryWalker.Options(maxDepth: 16, filesOnly: false, packageExtensions: [], includeHidden: true),
            isFileDataless: isFileDataless
        )
        if walked.symlinkDetected {
            return .failure(PackageHashFailure(
                reason: .symlinkRefused,
                detail: walked.errorReason ?? "Package contains a symbolic link."
            ))
        }
        guard walked.isComplete else {
            return .failure(PackageHashFailure(
                reason: exclusionReason(for: walked.coverageStatus),
                detail: walked.errorReason ?? "Package directory could not be read completely."
            ))
        }
        var members: [ArchiveManifest.PackageMemberDigest] = []
        var totalBytes: Int64 = 0
        var aggregate = ContentDigester()
        let sortedEntries = walked.entries.sorted {
            $0.relativeComponents.joined(separator: "/") < $1.relativeComponents.joined(separator: "/")
        }
        for entry in sortedEntries where !entry.stat.isDirectory {
            switch streamHashRegularFile(at: entry.url, bindingID: bindingID, isFileDataless: isFileDataless) {
            case .hashed(let bytes, let hash):
                members.append(ArchiveManifest.PackageMemberDigest(
                    relativeComponents: entry.relativeComponents,
                    byteLength: bytes,
                    rawSHA256: hash
                ))
                totalBytes += bytes
                let line = "\(entry.relativeComponents.joined(separator: "/"))|\(bytes)|\(hash)\n"
                aggregate.update(Data(line.utf8))
            case .dataless:
                return .failure(PackageHashFailure(reason: .datalessCloudFile, detail: "Package member is cloud-evicted."))
            case .changedDuringRead:
                return .failure(PackageHashFailure(reason: .changedDuringRead, detail: "Package member changed during read."))
            case .symlinkRefused:
                return .failure(PackageHashFailure(reason: .symlinkRefused, detail: "Package contains symlink."))
            case .missing, .unreadable:
                return .failure(PackageHashFailure(reason: .unreadable, detail: "Package member unreadable."))
            }
        }
        return .success(PackageHashSuccess(
            totalBytes: totalBytes,
            aggregateSHA256: aggregate.finalized().description,
            members: members
        ))
    }

    private enum CompanionReadResult {
        case read(byteLength: Int64, rawSHA256: String, companion: PortableCompanion?)
        case missing
        case dataless
        case unreadable(String)
    }

    private static func readCompanionBounded(
        at compURL: URL,
        bindingID: RootBindingID?,
        isFileDataless: @escaping @Sendable (URL) -> Bool
    ) -> CompanionReadResult {
        do {
            return try RootIOExecutor.shared.perform(for: bindingID) {
                if FileAvailability.hasCloudPlaceholder(for: compURL) {
                    return .dataless
                }
                guard let stat = SnapshotEntryCache.FileStat.of(compURL) else {
                    return .missing
                }
                if stat.isDirectory { return .unreadable("Expected regular companion file.") }
                if stat.hasDatalessFlag || isFileDataless(compURL) { return .dataless }
                let data = try VerifiedPath.localData(compURL, limit: PortableCompanion.maximumCompanionBytes)
                guard let afterStat = SnapshotEntryCache.FileStat.of(compURL),
                      stat.fingerprint.matchesContentIdentity(of: afterStat.fingerprint)
                else {
                    return .unreadable("Companion changed while reading.")
                }
                let hash = ContentDigest(of: data).description
                return .read(
                    byteLength: Int64(data.count),
                    rawSHA256: hash,
                    companion: PortableCompanion.decode(from: data)
                )
            }
        } catch LocalFileReadError.datalessCloudFile {
            return .dataless
        } catch where VerifiedPath.isMissingFileError(error) {
            return .missing
        } catch {
            return .unreadable(error.localizedDescription)
        }
    }

    private static func hashCompanionIfPresent(
        for payloadURL: URL,
        bindingID: RootBindingID?,
        isFileDataless: @escaping @Sendable (URL) -> Bool
    ) -> (digest: ArchiveManifest.CompanionDigest, originalAcquisitionSHA256: String?)? {
        let compName = PortableCompanion.companionFileName(for: payloadURL.lastPathComponent)
        let compURL = payloadURL.deletingLastPathComponent().appending(path: compName, directoryHint: .notDirectory)
        guard case .read(let bytes, let hash, let companion) = readCompanionBounded(
            at: compURL,
            bindingID: bindingID,
            isFileDataless: isFileDataless
        ) else {
            return nil
        }
        let record = (try? RootIOExecutor.shared.perform(for: bindingID) {
            StoreCodec.readRecord(of: payloadURL) ?? ImageMetadata.readRecord(of: payloadURL)
        }) ?? nil
        let resolution = PortableCompanion.resolve(
            record: record,
            companion: companion,
            expectedFileName: payloadURL.lastPathComponent
        )
        return (
            ArchiveManifest.CompanionDigest(
                fileName: compName,
                byteLength: bytes,
                rawSHA256: hash,
                hasMetadataConflict: resolution.hasConflict,
                conflictDetails: resolution.conflictDetails
            ),
            companion?.originalAcquisitionSHA256
        )
    }

    private static func exclusionReason(for status: RootCoverageStatus) -> ArchiveManifest.ExclusionReason {
        switch status {
        case .unavailable: .rootUnavailable
        case .denied: .rootDenied
        case .replaced: .rootReplaced
        case .truncated: .rootTruncated
        case .failed, .stale, .scanning, .current: .rootFailed
        }
    }
}
