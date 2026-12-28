// SPDX-License-Identifier: MIT

import Foundation

/// Receipt stored alongside a file moved into a disclosed durable recovery directory on volumes
/// that lack reliable Trash (e.g., SMB/NAS mounts or Windows volumes where Recycle Bin returns `nil`).
public struct RecoveryEntryRecord: Codable, Sendable, Equatable, Identifiable {
    public static let schemaVersion = 1

    public var id: UUID { recoveryID }
    public var schemaVersion: Int
    public var recoveryID: UUID
    public var bindingID: RootBindingID?
    public var originalRootPath: String
    public var relativeComponents: [String]
    public var recoveredPayloadRelativePath: String
    public var byteLength: Int64
    public var rawSHA256: String
    public var removedAt: Date
    /// Optional base64-encoded extended attributes (such as ULB provenance records) preserved
    /// alongside the recovered payload so restoring never loses xattr-only metadata.
    public var preservedAttributes: [String: String]?

    public init(
        schemaVersion: Int = RecoveryEntryRecord.schemaVersion,
        recoveryID: UUID,
        bindingID: RootBindingID?,
        originalRootPath: String,
        relativeComponents: [String],
        recoveredPayloadRelativePath: String,
        byteLength: Int64,
        rawSHA256: String,
        removedAt: Date,
        preservedAttributes: [String: String]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.recoveryID = recoveryID
        self.bindingID = bindingID
        self.originalRootPath = originalRootPath
        self.relativeComponents = relativeComponents
        self.recoveredPayloadRelativePath = recoveredPayloadRelativePath
        self.byteLength = byteLength
        self.rawSHA256 = rawSHA256
        self.removedAt = removedAt
        self.preservedAttributes = preservedAttributes
    }

    public var originalURL: URL {
        var url = URL(fileURLWithPath: originalRootPath, isDirectory: true)
        for comp in relativeComponents.dropLast() {
            url = url.appending(path: comp, directoryHint: .isDirectory)
        }
        if let last = relativeComponents.last {
            url = url.appending(path: last, directoryHint: .notDirectory)
        }
        return url
    }
}

public enum RecoveryDirectoryError: Error, LocalizedError, Equatable, Sendable {
    case invalidDirectory(String)
    case overlapsProtectedDirectory(String)
    case quotaExceeded(currentBytes: Int64, incomingBytes: Int64, quotaBytes: Int64)
    case entryNotFound(UUID)
    case originalDestinationOccupied(String)
    case integrityCheckFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidDirectory(let path):
            "Recovery directory '\(path)' is not a valid non-symlink local folder."
        case .overlapsProtectedDirectory(let path):
            "Recovery directory '\(path)' overlaps a store, library, or replica folder."
        case .quotaExceeded(let current, let incoming, let quota):
            "Recovery directory quota exceeded (\(current + incoming) bytes > \(quota) bytes). Free space or raise the quota before removing more files."
        case .entryNotFound(let id):
            "Recovery entry '\(id.uuidString)' was not found."
        case .originalDestinationOccupied(let path):
            "Cannot restore to '\(path)' because a file already exists there."
        case .integrityCheckFailed(let detail):
            "Recovery integrity verification failed: \(detail)"
        }
    }
}

/// Quota-bounded, disclosed durable recovery directory preserving relative folder hierarchy and
/// explicit no-overwrite restore for volumes without reliable system Trash.
public struct RecoveryDirectory: Sendable {
    public static let defaultQuotaBytes: Int64 = 2 * 1024 * 1024 * 1024 // 2 GiB
    public static let metadataFileName = ".ulb-recovery-meta.json"

    public let rootDirectory: URL
    public let quotaBytes: Int64

    public init(rootDirectory: URL, quotaBytes: Int64 = RecoveryDirectory.defaultQuotaBytes) {
        self.rootDirectory = rootDirectory
        self.quotaBytes = max(1, quotaBytes)
    }

    /// Validates that `directory` is selectable, non-UNC, non-symlink, and non-overlapping with
    /// any store, library, or replica root.
    public static func validate(
        directory: URL,
        protectedRoots: [URL]
    ) throws {
        let rawPath = directory.nativePath
        if RootBindingStore.isUNCPath(rawPath) || !StoreLocation.isSelectableDirectory(directory) {
            throw RecoveryDirectoryError.invalidDirectory(rawPath)
        }
        for protected in protectedRoots {
            if StoreLocation.directoriesOverlap(directory, protected) {
                throw RecoveryDirectoryError.overlapsProtectedDirectory(rawPath)
            }
        }
    }

    /// Total bytes currently held inside the recovery directory across all recovery entries.
    public func currentByteUsage() -> Int64 {
        entries().reduce(0) { $0 + $1.byteLength }
    }

    /// Lists all restorable recovery entries currently stored in this recovery directory.
    public func entries() -> [RecoveryEntryRecord] {
        guard FileManager.default.fileExists(atPath: rootDirectory.nativePath),
              let enumerator = FileManager.default.enumerator(
                  at: rootDirectory,
                  includingPropertiesForKeys: [.isRegularFileKey],
                  options: []
              )
        else { return [] }
        var results: [RecoveryEntryRecord] = []
        for case let url as URL in enumerator {
            guard url.lastPathComponent == Self.metadataFileName,
                  !FileAvailability.isDataless(url),
                  let data = try? VerifiedPath.localData(url, limit: 256 * 1024),
                  let decoded = try? StoreCodec.decoder.decode(RecoveryEntryRecord.self, from: data),
                  decoded.schemaVersion == RecoveryEntryRecord.schemaVersion
            else { continue }
            results.append(decoded)
        }
        return results.sorted { $0.removedAt > $1.removedAt }
    }

    /// Moves `sourceURL` (preserving `relativeComponents` under `originalRootDirectory`) into the
    /// quota-bounded recovery directory with streaming SHA-256 verification before removing the source.
    @discardableResult
    public func moveToRecovery(
        _ sourceURL: URL,
        originalRootDirectory: URL,
        relativeComponents: [String],
        bindingID: RootBindingID?
    ) throws -> RecoveryEntryRecord {
        guard !relativeComponents.isEmpty,
              relativeComponents.allSatisfy({ VerifiedPath.isComponent($0) && !$0.hasPrefix(".") })
        else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        guard let sourceStat = SnapshotEntryCache.FileStat.of(sourceURL), !sourceStat.isDirectory else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let incomingBytes = sourceStat.fingerprint.fileSize
        let currentUsage = currentByteUsage()
        guard currentUsage + incomingBytes <= quotaBytes else {
            throw RecoveryDirectoryError.quotaExceeded(
                currentBytes: currentUsage,
                incomingBytes: incomingBytes,
                quotaBytes: quotaBytes
            )
        }

        // Capture ULB extended attributes / streams from the source before copying so recovery
        // and restore preserve UUID and provenance even on xattr-only text files.
        var preservedAttributes: [String: String] = [:]
        for attrName in StoreRelocator.carriedAttributeNames {
            if let attrData = ExtendedAttribute.value(attrName, of: sourceURL) {
                preservedAttributes[attrName] = attrData.base64EncodedString()
            }
        }

        let recoveryID = UUID()
        let scopeFolder = bindingID?.rawValue ?? "primary"
        let bundleDir = rootDirectory
            .appending(path: scopeFolder, directoryHint: .isDirectory)
            .appending(path: recoveryID.uuidString.lowercased(), directoryHint: .isDirectory)
        var destURL = bundleDir
        for comp in relativeComponents.dropLast() {
            destURL = destURL.appending(path: comp, directoryHint: .isDirectory)
        }
        let payloadDir = destURL
        destURL = payloadDir.appending(path: relativeComponents.last!, directoryHint: .notDirectory)

        try VerifiedPath.ensureDirectory(payloadDir, create: true)
        let copied: (byteLength: Int64, rawSHA256: String)
        do {
            copied = try Self.streamCopyAndHash(from: sourceURL, to: destURL)
        } catch {
            try? FileManager.default.removeItem(at: bundleDir)
            throw error
        }

        // Re-check source identity after streaming so we never archive one file and delete another.
        guard let statAfterRead = SnapshotEntryCache.FileStat.of(sourceURL),
              statAfterRead.fingerprint.matchesContentIdentity(of: sourceStat.fingerprint)
        else {
            try? FileManager.default.removeItem(at: bundleDir)
            throw RecoveryDirectoryError.integrityCheckFailed("Source file changed while reading into recovery.")
        }

        // Verify written recovery bytes match via streaming SHA-256 before unlinking original!
        guard let verified = try? ReplicaDeliveryEngine.streamHashLocal(at: destURL, bindingID: nil),
              verified.byteLength == copied.byteLength,
              verified.rawSHA256 == copied.rawSHA256
        else {
            try? FileManager.default.removeItem(at: bundleDir)
            throw RecoveryDirectoryError.integrityCheckFailed("Recovered copy SHA-256 mismatch.")
        }

        let record = RecoveryEntryRecord(
            schemaVersion: RecoveryEntryRecord.schemaVersion,
            recoveryID: recoveryID,
            bindingID: bindingID,
            originalRootPath: StoreLocation.comparablePath(of: originalRootDirectory.standardizedFileURL),
            relativeComponents: relativeComponents,
            recoveredPayloadRelativePath: ([scopeFolder, recoveryID.uuidString.lowercased()] + relativeComponents).joined(separator: "/"),
            byteLength: copied.byteLength,
            rawSHA256: copied.rawSHA256,
            removedAt: Date(),
            preservedAttributes: preservedAttributes.isEmpty ? nil : preservedAttributes
        )
        let metaURL = bundleDir.appending(path: Self.metadataFileName, directoryHint: .notDirectory)
        try VerifiedPath.write(try StoreCodec.prettyExportEncoder.encode(record), to: metaURL)

        // Verify the source pathname still refers to the exact same regular file object before unlinking.
        guard let statBeforeUnlink = SnapshotEntryCache.FileStat.of(sourceURL),
              !statBeforeUnlink.isDirectory,
              statBeforeUnlink.fingerprint.matchesContentIdentity(of: sourceStat.fingerprint)
        else {
            try? FileManager.default.removeItem(at: bundleDir)
            throw RecoveryDirectoryError.integrityCheckFailed("Source file was replaced before removal; original left untouched.")
        }
        try VerifiedPath.removeFile(sourceURL)
        return record
    }

    /// Restores a recovered entry back to its original path via streaming copy and native atomic
    /// no-replace placement (`renameWithoutReplacing` / never overwriting an existing file).
    @discardableResult
    public func restore(recoveryID: UUID) throws -> URL {
        guard let record = entries().first(where: { $0.recoveryID == recoveryID }) else {
            throw RecoveryDirectoryError.entryNotFound(recoveryID)
        }
        let payloadURL = rootDirectory.appending(path: record.recoveredPayloadRelativePath, directoryHint: .notDirectory)
        guard !FileAvailability.isDataless(payloadURL) else {
            throw LocalFileReadError.datalessCloudFile
        }
        let targetURL = record.originalURL
        try VerifiedPath.ensureDirectory(targetURL.deletingLastPathComponent(), create: true)
        if FileManager.default.fileExists(atPath: targetURL.nativePath) {
            throw RecoveryDirectoryError.originalDestinationOccupied(targetURL.nativePath)
        }
        let tempStage = targetURL.deletingLastPathComponent()
            .appending(path: "\(ReplicaDeliveryEngine.stagingPrefix)restore-\(recoveryID.uuidString.lowercased())", directoryHint: .notDirectory)
        let copied = try Self.streamCopyAndHash(from: payloadURL, to: tempStage)
        guard copied.byteLength == record.byteLength, copied.rawSHA256 == record.rawSHA256 else {
            try? FileManager.default.removeItem(at: tempStage)
            throw RecoveryDirectoryError.integrityCheckFailed("Stored recovery file failed SHA-256 check.")
        }
        if let preservedAttributes = record.preservedAttributes {
            for (attrName, base64Value) in preservedAttributes {
                if let attrData = Data(base64Encoded: base64Value) {
                    try? ExtendedAttribute.set(attrName, to: attrData, on: tempStage)
                }
            }
        }
        do {
            try FileManager.default.renameWithoutReplacing(tempStage, to: targetURL)
        } catch let posix as POSIXError where posix.code == .EEXIST {
            try? FileManager.default.removeItem(at: tempStage)
            throw RecoveryDirectoryError.originalDestinationOccupied(targetURL.nativePath)
        } catch {
            try? FileManager.default.removeItem(at: tempStage)
            throw error
        }
        let bundleDir = rootDirectory
            .appending(path: record.bindingID?.rawValue ?? "primary", directoryHint: .isDirectory)
            .appending(path: record.recoveryID.uuidString.lowercased(), directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: bundleDir)
        return targetURL
    }

    private static func streamCopyAndHash(
        from source: URL,
        to destination: URL
    ) throws -> (byteLength: Int64, rawSHA256: String) {
        guard !FileAvailability.isDataless(source) else {
            throw LocalFileReadError.datalessCloudFile
        }
        let reader = try VerifiedPath.reader(source)
        defer { try? reader.close() }
        var digester = ContentDigester()
        var totalBytes: Int64 = 0

        #if !os(Windows)
        let destFD = try VerifiedPath.openFile(destination, flags: O_WRONLY | O_CREAT | O_EXCL)
        var succeeded = false
        defer {
            close(destFD)
            if !succeeded { try? FileManager.default.removeItem(at: destination) }
        }
        var isAtEnd = false
        while !isAtEnd {
            let step: () throws -> Void = {
                guard let chunk = try reader.read(upToCount: 1 << 20), !chunk.isEmpty else {
                    isAtEnd = true
                    return
                }
                digester.update(chunk)
                totalBytes += Int64(chunk.count)
                try chunk.withUnsafeBytes { rawBuffer in
                    guard let base = rawBuffer.baseAddress else { return }
                    var written = 0
                    while written < rawBuffer.count {
                        #if canImport(Darwin)
                        let n = Darwin.write(destFD, base.advanced(by: written), rawBuffer.count - written)
                        #elseif canImport(Glibc)
                        let n = Glibc.write(destFD, base.advanced(by: written), rawBuffer.count - written)
                        #else
                        let n = Musl.write(destFD, base.advanced(by: written), rawBuffer.count - written)
                        #endif
                        if n < 0 {
                            if errno == EINTR { continue }
                            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                        }
                        written += n
                    }
                }
            }
            #if canImport(ObjectiveC)
            try autoreleasepool(invoking: step)
            #else
            try step()
            #endif
        }
        _ = fsync(destFD)
        succeeded = true
        #else
        FileManager.default.createFile(atPath: destination.nativePath, contents: nil)
        var succeeded = false
        defer { if !succeeded { try? FileManager.default.removeItem(at: destination) } }
        let writer = try FileHandle(forWritingTo: destination)
        defer { try? writer.close() }
        while let chunk = try reader.read(upToCount: 1 << 20), !chunk.isEmpty {
            digester.update(chunk)
            totalBytes += Int64(chunk.count)
            try writer.write(contentsOf: chunk)
        }
        try writer.synchronize()
        succeeded = true
        #endif
        return (totalBytes, digester.finalized().description)
    }
}
