// SPDX-License-Identifier: MIT

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Single deterministic bounded recursive directory walker shared across mounted `library`
/// snapshots, counts, export, diagnostics, and verification.
///
/// Safety guarantees:
/// - Never follows symlinks (`O_NOFOLLOW` + `lstat` on POSIX; `VerifiedPath` checks everywhere).
/// - Cycle guard on `(deviceID, inode)` ancestor chain.
/// - Explicit `.truncated` coverage when subdirectories exceed `maxDepth` (never silent).
/// - Cross-platform package extension allowlist treated as atomic leaves without descending.
/// - Executes inside `RootIOExecutor` so cloud files are never materialized and hung external
///   mounts never block `LocalFileWorker.shared`.
public enum DirectoryWalker: Sendable {
    public static let defaultMaxDepth = 8

    /// Cross-platform bundle/package extensions treated as single leaf entries rather than
    /// recursively descended into.
    public static let defaultPackageExtensions: Set<String> = [
        "app", "appex", "band", "bundle", "fcpbundle", "framework", "graffle",
        "key", "kext", "logicx", "mpkg", "numbers", "pages", "parallels",
        "photolibrary", "photoslibrary", "pkg", "playground", "plugin",
        "rtfd", "scptd", "sketch", "vmwarevm", "xcodeproj", "xcworkspace", "xpc",
    ]

    public struct Options: Sendable, Equatable {
        public var maxDepth: Int
        public var filesOnly: Bool
        public var packageExtensions: Set<String>
        /// When `true`, walks hidden/dot-prefixed files and subdirectories (still skipping `.` and `..`)
        /// and flags symlinks/non-regular entries explicitly (used for physical package integrity hashing).
        public var includeHidden: Bool

        public init(
            maxDepth: Int = DirectoryWalker.defaultMaxDepth,
            filesOnly: Bool = false,
            packageExtensions: Set<String> = DirectoryWalker.defaultPackageExtensions,
            includeHidden: Bool = false
        ) {
            self.maxDepth = max(0, maxDepth)
            self.filesOnly = filesOnly
            self.packageExtensions = packageExtensions
            self.includeHidden = includeHidden
        }
    }

    package struct Entry: Sendable {
        package let url: URL
        package let relativeComponents: [String]
        package let stat: SnapshotEntryCache.FileStat
        package let isPackage: Bool
        package let isDataless: Bool
    }

    package struct Result: Sendable {
        package let entries: [Entry]
        package let coverageStatus: RootCoverageStatus
        package let truncatedEntryCount: Int
        package let errorReason: String?
        package let symlinkDetected: Bool

        package var isComplete: Bool { coverageStatus.isComplete && !symlinkDetected }

        package init(
            entries: [Entry],
            coverageStatus: RootCoverageStatus,
            truncatedEntryCount: Int,
            errorReason: String?,
            symlinkDetected: Bool = false
        ) {
            self.entries = entries
            self.coverageStatus = coverageStatus
            self.truncatedEntryCount = truncatedEntryCount
            self.errorReason = errorReason
            self.symlinkDetected = symlinkDetected
        }
    }

    private struct DirectoryID: Hashable {
        let deviceID: Int64
        let inode: Int64
    }

    /// Walks `rootDirectory` deterministically under `RootIOExecutor` (pass `bindingID: nil` for primary).
    package static func walk(
        rootDirectory: URL,
        relativePrefix: [String] = [],
        bindingID: RootBindingID?,
        options: Options = Options(),
        isFileDataless: (@Sendable (URL) -> Bool)? = nil
    ) -> Result {
        do {
            return try RootIOExecutor.shared.perform(for: bindingID) {
                walkOnCurrentWorker(
                    rootDirectory: rootDirectory,
                    relativePrefix: relativePrefix,
                    options: options,
                    isFileDataless: isFileDataless
                )
            }
        } catch let error as RootOperationError {
            return Result(
                entries: [],
                coverageStatus: .unavailable,
                truncatedEntryCount: 0,
                errorReason: error.localizedDescription
            )
        } catch let error as LocalFileReadError {
            return Result(
                entries: [],
                coverageStatus: .unavailable,
                truncatedEntryCount: 0,
                errorReason: error.localizedDescription
            )
        } catch {
            return Result(
                entries: [],
                coverageStatus: classifyError(error),
                truncatedEntryCount: 0,
                errorReason: error.localizedDescription
            )
        }
    }

    private static func walkOnCurrentWorker(
        rootDirectory: URL,
        relativePrefix: [String],
        options: Options,
        isFileDataless: (@Sendable (URL) -> Bool)?
    ) -> Result {
        // Validate root without following symlinks and verify it is a readable directory.
        do {
            try VerifiedPath.ensureDirectory(rootDirectory)
        } catch {
            return Result(
                entries: [],
                coverageStatus: classifyError(error),
                truncatedEntryCount: 0,
                errorReason: error.localizedDescription
            )
        }

        guard let rootStat = SnapshotEntryCache.FileStat.of(rootDirectory), rootStat.isDirectory else {
            return Result(
                entries: [],
                coverageStatus: .unavailable,
                truncatedEntryCount: 0,
                errorReason: "Directory is unavailable or not a folder."
            )
        }

        var entries: [Entry] = []
        var truncatedCount = 0
        var symlinkDetected = false
        var firstError: (status: RootCoverageStatus, reason: String)?
        var ancestorChain: Set<DirectoryID> = [
            DirectoryID(deviceID: rootStat.fingerprint.deviceID, inode: rootStat.fingerprint.inode)
        ]

        func visit(directory: URL, prefix: [String], depth: Int) {
            let children: [(name: String, stat: SnapshotEntryCache.FileStat)]
            do {
                let listed = try listDirectChildren(in: directory, includeHidden: options.includeHidden)
                children = listed.children
                if listed.symlinkDetected {
                    symlinkDetected = true
                }
            } catch {
                if firstError == nil {
                    firstError = (classifyError(error), error.localizedDescription)
                }
                return
            }

            for (name, stat) in children {
                let childURL = directory.appending(
                    path: name,
                    directoryHint: stat.isDirectory ? .isDirectory : .notDirectory
                )
                let childComponents = prefix + [name]
                let dataless = isFileDataless?(childURL) ?? stat.hasDatalessFlag

                if !stat.isDirectory {
                    entries.append(Entry(
                        url: childURL,
                        relativeComponents: childComponents,
                        stat: stat,
                        isPackage: false,
                        isDataless: dataless
                    ))
                    continue
                }

                // Directory entry: check package allowlist first.
                if isPackageDirectory(childURL, name: name, packageExtensions: options.packageExtensions) {
                    entries.append(Entry(
                        url: childURL,
                        relativeComponents: childComponents,
                        stat: stat,
                        isPackage: true,
                        isDataless: dataless
                    ))
                    continue
                }

                // For files-only top-level projections, ignore subdirectories cleanly without truncation.
                if options.filesOnly {
                    continue
                }

                // Bounded recursion check: never silently drop deeper directories.
                if depth >= options.maxDepth {
                    truncatedCount += 1
                    continue
                }

                // Cycle guard on (deviceID, inode) ancestor set.
                let dirID = DirectoryID(deviceID: stat.fingerprint.deviceID, inode: stat.fingerprint.inode)
                guard ancestorChain.insert(dirID).inserted else {
                    continue
                }
                defer { ancestorChain.remove(dirID) }

                visit(directory: childURL, prefix: childComponents, depth: depth + 1)
            }
        }

        visit(directory: rootDirectory, prefix: relativePrefix, depth: 0)

        let status: RootCoverageStatus
        let reason: String?
        if let firstError {
            status = firstError.status
            reason = firstError.reason
        } else if symlinkDetected && options.includeHidden {
            status = .failed
            reason = "Directory contains a symbolic link, which is refused during physical verification."
        } else if truncatedCount > 0 {
            status = .truncated
            reason = "Stopped at maximum folder depth (\(options.maxDepth)); \(truncatedCount) deeper subfolder(s) were not scanned."
        } else {
            status = .current
            reason = nil
        }

        return Result(
            entries: entries,
            coverageStatus: status,
            truncatedEntryCount: truncatedCount,
            errorReason: reason,
            symlinkDetected: symlinkDetected
        )
    }

    private static func listDirectChildren(
        in directory: URL,
        includeHidden: Bool
    ) throws -> (children: [(name: String, stat: SnapshotEntryCache.FileStat)], symlinkDetected: Bool) {
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        let fd = try VerifiedPath.directory(directory, readable: true)
        guard let stream = fdopendir(fd) else {
            let code = errno
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        defer { closedir(stream) }

        var rawNames: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                let code = errno
                if code != 0 {
                    throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
                }
                break
            }
            guard let name = withUnsafeBytes(of: &entry.pointee.d_name, {
                String(validatingCString: $0.baseAddress!.assumingMemoryBound(to: CChar.self))
            }) else {
                if includeHidden {
                    throw CocoaError(.fileReadInvalidFileName)
                }
                continue
            }
            guard name != ".", name != "..", VerifiedPath.isComponent(name) else { continue }
            if !includeHidden && name.hasPrefix(".") { continue }
            rawNames.append(name)
        }
        // Deterministic UTF-8 codepoint ordering.
        rawNames.sort { $0.utf8.lexicographicallyPrecedes($1.utf8) }

        var results: [(String, SnapshotEntryCache.FileStat)] = []
        results.reserveCapacity(rawNames.count)
        var sawSymlink = false
        for name in rawNames {
            var info = stat()
            if fstatat(dirfd(stream), name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
                let code = errno
                if code == ENOENT { continue }
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            let kind = info.st_mode & S_IFMT
            if kind == S_IFLNK {
                if includeHidden { sawSymlink = true }
                continue
            }
            guard kind == S_IFREG || kind == S_IFDIR else { continue }
            #if canImport(Darwin)
            if !includeHidden && (info.st_flags & UInt32(UF_HIDDEN)) != 0 { continue }
            #endif
            results.append((name, SnapshotEntryCache.FileStat.from(info)))
        }
        return (results, sawSymlink)
        #else
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.nativePath)
            .filter { $0 != "." && $0 != ".." && VerifiedPath.isComponent($0) && (includeHidden || !$0.hasPrefix(".")) }
            .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        var results: [(String, SnapshotEntryCache.FileStat)] = []
        results.reserveCapacity(names.count)
        var sawSymlink = false
        for name in names {
            let child = directory.appending(path: name)
            if let stat = SnapshotEntryCache.FileStat.of(child) {
                results.append((name, stat))
            } else if includeHidden, FileManager.default.fileExists(atPath: child.nativePath) {
                sawSymlink = true
            }
        }
        return (results, sawSymlink)
        #endif
    }

    static func isPackageDirectory(
        _ url: URL,
        name: String,
        packageExtensions: Set<String> = defaultPackageExtensions
    ) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        if !ext.isEmpty, packageExtensions.contains(ext) {
            return true
        }
        #if canImport(Darwin)
        if let values = try? url.resourceValues(forKeys: [.isPackageKey]), values.isPackage == true {
            return true
        }
        #endif
        return false
    }

    static func classifyError(_ error: any Error) -> RootCoverageStatus {
        if let posix = error as? POSIXError {
            switch posix.code {
            case .EACCES, .EPERM: return .denied
            case .ENOENT, .ENOTDIR, .ESTALE, .ENXIO, .ETIMEDOUT: return .unavailable
            default: return .failed
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            switch nsError.code {
            case CocoaError.fileReadNoPermission.rawValue:
                return .denied
            case CocoaError.fileReadNoSuchFile.rawValue, CocoaError.fileNoSuchFile.rawValue:
                return .unavailable
            default:
                return .failed
            }
        }
        if nsError.domain == NSPOSIXErrorDomain {
            switch Int32(nsError.code) {
            case EACCES, EPERM: return .denied
            case ENOENT, ENOTDIR, ESTALE, ENXIO, ETIMEDOUT: return .unavailable
            default: return .failed
            }
        }
        return .failed
    }
}
