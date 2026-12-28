// SPDX-License-Identifier: MIT

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Verified filesystem capabilities probed on a candidate external replica or migration target.
///
/// Filesystems that fail `supportsAtomicNoReplace` are never eligible as writable managed replica
/// or migration targets (no `O_CREAT|O_EXCL` rename-over-reservation fallback is permitted) and
/// remain eligible solely as read-only `.library` roots.
public struct ReplicaTargetCapabilities: Codable, Sendable, Equatable {
    public let directoryPath: String
    /// Native `RENAME_EXCL` / `RENAME_NOREPLACE` (or Windows atomic equivalent) verified to
    /// reject overwriting an existing file with `EEXIST`.
    public let supportsAtomicNoReplace: Bool
    /// Whether native extended attributes (`StoreCodec.recordAttributeName`) can be written on
    /// this filesystem. When `false`, callers must opt into `.portableCompanion` (`.ulb.json`).
    public let supportsExtendedAttributes: Bool
    /// Whether the destination resides on a local volume where system Trash is reliably available.
    public let supportsReliableTrash: Bool
    /// Stable volume/share identity resolved for remount verification.
    public let volumeIdentity: PhysicalVolumeIdentity?
    /// Whether the target resides inside ubiquitous cloud storage (requiring `NSFileCoordinator`).
    public let isUbiquitous: Bool
    /// Non-nil explanation when `supportsAtomicNoReplace == false` or probe failed.
    public let failureReason: String?

    public var isEligibleForReplica: Bool {
        supportsAtomicNoReplace && failureReason == nil
    }

    public var recommendedMetadataMode: ReplicaMetadataMode {
        supportsExtendedAttributes ? .nativeXattr : .portableCompanion
    }

    public init(
        directoryPath: String,
        supportsAtomicNoReplace: Bool,
        supportsExtendedAttributes: Bool,
        supportsReliableTrash: Bool,
        volumeIdentity: PhysicalVolumeIdentity?,
        isUbiquitous: Bool,
        failureReason: String? = nil
    ) {
        self.directoryPath = directoryPath
        self.supportsAtomicNoReplace = supportsAtomicNoReplace
        self.supportsExtendedAttributes = supportsExtendedAttributes
        self.supportsReliableTrash = supportsReliableTrash
        self.volumeIdentity = volumeIdentity
        self.isUbiquitous = isUbiquitous
        self.failureReason = failureReason
    }
}

/// Actively probes a candidate external directory for native atomic no-replace placement,
/// volume identity stability, extended attribute support, and reliable Trash support.
public enum ReplicaCapabilityProbe: Sendable {
    public static let probePrefix = ".ulb-replica-tmp-probe-"

    public static func probe(
        directory: URL,
        bindingID: RootBindingID? = nil
    ) -> ReplicaTargetCapabilities {
        let rawPath = directory.nativePath
        if RootBindingStore.isUNCPath(rawPath) {
            return ReplicaTargetCapabilities(
                directoryPath: rawPath,
                supportsAtomicNoReplace: false,
                supportsExtendedAttributes: false,
                supportsReliableTrash: false,
                volumeIdentity: nil,
                isUbiquitous: false,
                failureReason: RootBindingError.uncPathNotSupported(rawPath).localizedDescription
            )
        }
        guard StoreLocation.isSelectableDirectory(directory) else {
            return ReplicaTargetCapabilities(
                directoryPath: rawPath,
                supportsAtomicNoReplace: false,
                supportsExtendedAttributes: false,
                supportsReliableTrash: false,
                volumeIdentity: nil,
                isUbiquitous: false,
                failureReason: RootBindingError.invalidDirectory(rawPath).localizedDescription
            )
        }

        let normalizedPath = StoreLocation.comparablePath(of: directory.standardizedFileURL)
        let normalizedURL = URL(fileURLWithPath: normalizedPath, isDirectory: true)

        do {
            return try RootIOExecutor.shared.perform(for: bindingID) {
                try performProbeOnWorker(directory: normalizedURL, normalizedPath: normalizedPath)
            }
        } catch {
            return ReplicaTargetCapabilities(
                directoryPath: normalizedPath,
                supportsAtomicNoReplace: false,
                supportsExtendedAttributes: false,
                supportsReliableTrash: false,
                volumeIdentity: PhysicalVolumeIdentity.of(normalizedURL),
                isUbiquitous: FileAvailability.isUbiquitous(normalizedURL),
                failureReason: error.localizedDescription
            )
        }
    }

    private static func performProbeOnWorker(
        directory: URL,
        normalizedPath: String
    ) throws -> ReplicaTargetCapabilities {
        try VerifiedPath.ensureDirectory(directory)
        let volumeIdentity = PhysicalVolumeIdentity.of(directory)
        let isUbiquitous = FileAvailability.isUbiquitous(directory)
        let supportsReliableTrash = Self.detectReliableTrash(for: directory, volumeIdentity: volumeIdentity)

        let token = UUID().uuidString.lowercased()
        let probeA = directory.appending(path: "\(probePrefix)\(token)-a", directoryHint: .notDirectory)
        let probeB = directory.appending(path: "\(probePrefix)\(token)-b", directoryHint: .notDirectory)
        let probeC = directory.appending(path: "\(probePrefix)\(token)-c", directoryHint: .notDirectory)
        defer {
            try? FileManager.default.removeItem(at: probeA)
            try? FileManager.default.removeItem(at: probeB)
            try? FileManager.default.removeItem(at: probeC)
        }

        // Create two probe files via O_NOFOLLOW + O_EXCL without touching any user files.
        do {
            try VerifiedPath.write(Data("ulb-probe-a".utf8), to: probeA)
            try VerifiedPath.write(Data("ulb-probe-b".utf8), to: probeB)
        } catch {
            return ReplicaTargetCapabilities(
                directoryPath: normalizedPath,
                supportsAtomicNoReplace: false,
                supportsExtendedAttributes: false,
                supportsReliableTrash: supportsReliableTrash,
                volumeIdentity: volumeIdentity,
                isUbiquitous: isUbiquitous,
                failureReason: "Destination directory is not writable: \(error.localizedDescription)"
            )
        }

        // 1. Probe native extended attributes on the temporary file.
        let supportsXattr: Bool
        do {
            try ExtendedAttribute.set(StoreCodec.recordAttributeName, to: Data("{}".utf8), on: probeA)
            let readBack = ExtendedAttribute.value(StoreCodec.recordAttributeName, of: probeA)
            supportsXattr = readBack == Data("{}".utf8)
        } catch {
            supportsXattr = false
        }

        // 2. Verify native atomic no-replace placement:
        //    (a) renaming A onto existing B MUST fail with EEXIST and leave B's bytes untouched;
        //    (b) renaming A onto non-existent C MUST succeed.
        var rejectedOverwrite = false
        do {
            try FileManager.default.renameWithoutReplacing(probeA, to: probeB)
            // Danger: filesystem silently overwrote B! Refuse replica eligibility.
            return ReplicaTargetCapabilities(
                directoryPath: normalizedPath,
                supportsAtomicNoReplace: false,
                supportsExtendedAttributes: supportsXattr,
                supportsReliableTrash: supportsReliableTrash,
                volumeIdentity: volumeIdentity,
                isUbiquitous: isUbiquitous,
                failureReason: "Filesystem did not enforce atomic no-replace rename; only read-only library mounting is permitted."
            )
        } catch let posix as POSIXError where posix.code == .EEXIST {
            let bData = try? VerifiedPath.localData(probeB, limit: 64)
            rejectedOverwrite = (bData == Data("ulb-probe-b".utf8))
        } catch {
            return ReplicaTargetCapabilities(
                directoryPath: normalizedPath,
                supportsAtomicNoReplace: false,
                supportsExtendedAttributes: supportsXattr,
                supportsReliableTrash: supportsReliableTrash,
                volumeIdentity: volumeIdentity,
                isUbiquitous: isUbiquitous,
                failureReason: "Filesystem does not support native atomic no-replace rename (\(error.localizedDescription)); only read-only library mounting is permitted."
            )
        }

        guard rejectedOverwrite else {
            return ReplicaTargetCapabilities(
                directoryPath: normalizedPath,
                supportsAtomicNoReplace: false,
                supportsExtendedAttributes: supportsXattr,
                supportsReliableTrash: supportsReliableTrash,
                volumeIdentity: volumeIdentity,
                isUbiquitous: isUbiquitous,
                failureReason: "Atomic no-replace verification failed to preserve existing file bytes."
            )
        }

        do {
            try FileManager.default.renameWithoutReplacing(probeA, to: probeC)
            let cData = try? VerifiedPath.localData(probeC, limit: 64)
            guard cData == Data("ulb-probe-a".utf8) else {
                return ReplicaTargetCapabilities(
                    directoryPath: normalizedPath,
                    supportsAtomicNoReplace: false,
                    supportsExtendedAttributes: supportsXattr,
                    supportsReliableTrash: supportsReliableTrash,
                    volumeIdentity: volumeIdentity,
                    isUbiquitous: isUbiquitous,
                    failureReason: "Atomic rename succeeded but destination bytes could not be verified."
                )
            }
        } catch {
            return ReplicaTargetCapabilities(
                directoryPath: normalizedPath,
                supportsAtomicNoReplace: false,
                supportsExtendedAttributes: supportsXattr,
                supportsReliableTrash: supportsReliableTrash,
                volumeIdentity: volumeIdentity,
                isUbiquitous: isUbiquitous,
                failureReason: "Atomic rename to fresh target failed: \(error.localizedDescription)"
            )
        }

        return ReplicaTargetCapabilities(
            directoryPath: normalizedPath,
            supportsAtomicNoReplace: true,
            supportsExtendedAttributes: supportsXattr,
            supportsReliableTrash: supportsReliableTrash,
            volumeIdentity: volumeIdentity,
            isUbiquitous: isUbiquitous,
            failureReason: nil
        )
    }

    /// Read-only check for whether `directory` supports reliable restorable Trash (never writes
    /// temporary probe files into `directory`).
    package static func supportsReliableTrash(for directory: URL) -> Bool {
        detectReliableTrash(for: directory, volumeIdentity: PhysicalVolumeIdentity.of(directory))
    }

    private static func detectReliableTrash(
        for directory: URL,
        volumeIdentity: PhysicalVolumeIdentity?
    ) -> Bool {
        #if canImport(Darwin)
        if case .network = volumeIdentity { return false }
        let values = try? directory.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsReadOnlyKey])
        return values?.volumeIsLocal == true && values?.volumeIsReadOnly != true
        #elseif os(Windows)
        // On Windows, Recycle Bin SHFileOperation does not return a restorable URL.
        return false
        #else
        if case .network = volumeIdentity { return false }
        return true
        #endif
    }
}
