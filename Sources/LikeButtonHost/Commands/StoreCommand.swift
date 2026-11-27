// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// The commands that read the store for programs other than a browser, run from the
/// application's executable on a Mac and from `like-button-host` elsewhere:
///
/// - `export` writes every item as JSON Lines on standard output (see `ItemExport`).
/// - `serve-mcp` serves the history over the Model Context Protocol on standard input
///   and output (see `ModelContextServer`).
///
/// Either takes `--store <folder>` to read a store other than the one the application uses.
package enum StoreCommand {
    package static let exportName = "export"
    package static let modelContextServerName = "serve-mcp"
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
        """
    }

    /// Whether the arguments name one of these commands.
    package static func isNamed(in arguments: [String]) -> Bool {
        guard let name = arguments.dropFirst().first else { return false }
        return name == exportName || name == modelContextServerName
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
        storeDirectory: @escaping @Sendable () -> (directory: URL, isMissing: Bool)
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
        storeDirectory: @escaping @Sendable () -> (directory: URL, isMissing: Bool),
        input: FileHandle,
        output: FileHandle,
        errorOutput: FileHandle = .standardError
    ) -> Int32 {
        let words = Array(arguments.dropFirst())
        guard let name = words.first, name == exportName || name == modelContextServerName else { return 64 }
        let options = Array(words.dropFirst())
        let location: @Sendable () -> (directory: URL, isMissing: Bool)
        switch options.count {
        case 0:
            location = storeDirectory
        case 2 where options[0] == storeOption && !options[1].isEmpty:
            let directory = URL(fileURLWithPath: options[1], isDirectory: true)
            location = {
                var isDirectory: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: directory.path(percentEncoded: false), isDirectory: &isDirectory)
                return (directory, !(exists && isDirectory.boolValue))
            }
        default:
            writeError("Usage:\n\(usage(programName: programName))", to: errorOutput)
            return 64
        }
        let cache = StoreCache { directory in
            ItemStore(
                rootDirectory: directory,
                catalogCacheFile: StoreCatalogCache.defaultFile(for: directory)
            )
        }
        let resolveStore: @Sendable () -> (store: ItemStore, isStoreMissing: Bool) = {
            let resolved = location()
            return (cache.store(at: resolved.directory), resolved.isMissing)
        }
        if name == modelContextServerName {
            return ModelContextServer(
                resolveStore: resolveStore,
                version: version,
                capabilities: capabilities
            ).run(input: input, output: output, errorOutput: errorOutput)
        }
        let resolved = resolveStore()
        let itemStore = resolved.store
        if resolved.isStoreMissing {
            writeError("The folder the items are kept in, \(itemStore.rootDirectory.nativePath), is not there.", to: errorOutput)
            return 1
        }
        if itemStore.isBeingMoved() {
            writeError(ItemStore.StoreError.beingMoved.errorDescription ?? "The items are being moved.", to: errorOutput)
            return 1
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
