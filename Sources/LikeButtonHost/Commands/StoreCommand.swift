// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// The commands that work on the store without a browser or a window, run from the
/// application's executable on a Mac and from `like-button-host` elsewhere:
///
/// - `export` writes every item as JSON Lines on standard output (see `ItemExport`).
/// - `serve-mcp` serves the history over the Model Context Protocol on standard input
///   and output (see `ModelContextServer`).
/// - `share-storage` makes files that hold the same bytes keep them once (see
///   `ItemStore.shareStorageOfDuplicates()`).
///
/// Each takes `--store <folder>` to work on a store other than the one the application uses.
package enum StoreCommand {
    package static let exportName = "export"
    package static let modelContextServerName = "serve-mcp"
    package static let shareStorageName = "share-storage"
    static let names = [exportName, modelContextServerName, shareStorageName]
    static let storeOption = "--store"

    package static func usage(programName: String = "like-button-host") -> String {
        """
          \(programName) export [--store <folder>]
            Writes every saved item as JSON Lines on standard output: one item to a
            line, with its reaction, kind, date, origin, a link's address and a text's
            words, for a language model or any other program to read.
          \(programName) serve-mcp [--store <folder>]
            Serves the saved items over the Model Context Protocol on standard input and
            output, for an assistant such as Claude or ChatGPT to search. It only reads.
          \(programName) share-storage [--store <folder>]
            Makes saved files that hold the same bytes share their storage, where the
            file system can (APFS, Btrfs, XFS). Every file keeps its name, record and dates.
        """
    }

    /// Whether the arguments name one of these commands.
    package static func isNamed(in arguments: [String]) -> Bool {
        guard let name = arguments.dropFirst().first else { return false }
        return names.contains(name)
    }

    /// Returns the explicit `--store <folder>` directory when `arguments` name a store command with one.
    package static func explicitStoreDirectory(in arguments: [String]) -> URL? {
        let words = Array(arguments.dropFirst())
        guard let name = words.first, names.contains(name) else { return nil }
        let options = Array(words.dropFirst())
        guard options.count == 2, options[0] == storeOption, !options[1].isEmpty else { return nil }
        return URL(fileURLWithPath: options[1], isDirectory: true)
    }

    /// Runs the command the arguments name, and returns the program's exit status.
    ///
    /// - Parameter storeDirectory: the store the application uses, and whether it is a
    ///   folder the person chose that is not there; asked only when no store is given.
    package static func run(
        arguments: [String],
        programName: String = "like-button-host",
        version: String = BuildVersion.stated,
        capabilities: ProCapabilities = .openSource,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool)
    ) -> Int32 {
        run(
            arguments: arguments,
            programName: programName,
            version: version,
            capabilities: capabilities,
            storeDirectory: storeDirectory,
            input: .standardInput,
            output: .standardOutput,
            errorOutput: .standardError
        )
    }

    package static func run(
        arguments: [String],
        programName: String = "like-button-host",
        version: String = BuildVersion.stated,
        capabilities: ProCapabilities = .openSource,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        input: FileHandle,
        output: FileHandle,
        errorOutput: FileHandle = .standardError
    ) -> Int32 {
        let words = Array(arguments.dropFirst())
        guard let name = words.first, names.contains(name) else { return 64 }
        let options = Array(words.dropFirst())
        let location: @Sendable () throws -> (directory: URL, isMissing: Bool)
        switch options.count {
        case 0:
            location = storeDirectory
        case 2 where options[0] == storeOption && !options[1].isEmpty:
            let directory = URL(fileURLWithPath: options[1], isDirectory: true)
            location = { HostSettingsStore.explicitStoreLocation(directory) }
        default:
            writeError("Usage:\n\(usage(programName: programName))", to: errorOutput)
            return 64
        }
        let cache = StoreCache { directory in
            ItemStore(
                rootDirectory: directory
            )
        }
        let resolveStore: @Sendable () throws -> (store: ItemStore, isStoreMissing: Bool) = {
            let resolved = try location()
            return (cache.store(at: resolved.directory), resolved.isMissing)
        }
        if name == modelContextServerName {
            return ModelContextServer(
                resolveStore: resolveStore,
                version: version,
                capabilities: capabilities
            ).run(input: input, output: output, errorOutput: errorOutput)
        }
        let resolved: (store: ItemStore, isStoreMissing: Bool)
        do {
            resolved = try resolveStore()
        } catch {
            writeError("The store location could not be read: \(error.localizedDescription)", to: errorOutput)
            return 1
        }
        let itemStore = resolved.store
        if resolved.isStoreMissing {
            writeError("The folder the items are kept in, \(itemStore.rootDirectory.nativePath), is not there.", to: errorOutput)
            return 1
        }
        if itemStore.isBeingMoved() {
            writeError(ItemStore.StoreError.beingMoved.errorDescription ?? "The items are being moved.", to: errorOutput)
            return 1
        }
        if name == shareStorageName {
            do {
                let report = try itemStore.shareStorageOfDuplicates()
                writeError(description(of: report, in: itemStore), to: errorOutput)
                return report.isSupported ? 0 : 1
            } catch {
                writeError("The files could not be made to share storage: \(error.localizedDescription)", to: errorOutput)
                return 1
            }
        }
        do {
            let count = try ItemExport.write(itemStore, to: output, enrichment: capabilities.enrichment)
            writeError("Exported \(count) \(count == 1 ? "item" : "items") from \(itemStore.rootDirectory.nativePath).", to: errorOutput)
            return 0
        } catch {
            writeError("The items could not be exported: \(error.localizedDescription)", to: errorOutput)
            return 1
        }
    }

    static func description(of report: StorageSharingReport, in store: ItemStore) -> String {
        let place = store.rootDirectory.nativePath
        guard report.isSupported else {
            return "The files in \(place) are on a file system, or in a cloud folder, where files cannot share storage."
        }
        func files(_ count: Int) -> String { "\(count) \(count == 1 ? "file" : "files")" }
        var sentences = [
            "\(files(report.sharedFileCount)) in \(place) now share the storage of a file holding the same bytes: "
                + "\(report.sharedByteCount) bytes are no longer kept twice.",
        ]
        if report.alreadySharedFileCount > 0 {
            sentences.append("\(files(report.alreadySharedFileCount)) shared storage already.")
        }
        return sentences.joined(separator: " ")
    }

    final class StoreCache: @unchecked Sendable {
        private let lock = NSLock()
        private var current: ItemStore?
        private let open: @Sendable (URL) -> ItemStore

        init(open: @escaping @Sendable (URL) -> ItemStore = { ItemStore(rootDirectory: $0) }) {
            self.open = open
        }

        func store(at directory: URL) -> ItemStore {
            lock.withLock {
                if let current, current.rootDirectory == directory { return current }
                let store = open(directory)
                current = store
                return store
            }
        }
    }

    static func writeError(_ message: String, to errorOutput: FileHandle = .standardError) {
        try? errorOutput.write(contentsOf: Data("\(message)\n".utf8))
    }
}
