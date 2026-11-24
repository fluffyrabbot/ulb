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

    package static let usage = """
          like-button-host export [--store <folder>]
            Writes every saved item as JSON Lines on standard output: one item to a
            line, with its reaction, kind, date, origin, a link's address and a text's
            words, for a language model or any other program to read.
          like-button-host serve-mcp [--store <folder>]
            Serves the saved items over the Model Context Protocol on standard input and
            output, for an assistant such as Claude or ChatGPT to search. It only reads.
        """

    /// Whether the arguments name one of these commands.
    package static func isNamed(in arguments: [String]) -> Bool {
        guard let name = arguments.dropFirst().first else { return false }
        return name == exportName || name == modelContextServerName
    }

    /// Runs the command the arguments name, and returns the program's exit status.
    ///
    /// - Parameter storeDirectory: the store the application uses, and whether it is a
    ///   folder the person chose that is not there; asked only when no store is given.
    package static func run(arguments: [String], storeDirectory: () -> (directory: URL, isMissing: Bool)) -> Int32 {
        let words = Array(arguments.dropFirst())
        guard let name = words.first, name == exportName || name == modelContextServerName else { return 64 }
        let options = Array(words.dropFirst())
        let store: (directory: URL, isMissing: Bool)
        switch options.count {
        case 0:
            store = storeDirectory()
        case 2 where options[0] == storeOption:
            let directory = URL(fileURLWithPath: options[1], isDirectory: true)
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: directory.path(percentEncoded: false), isDirectory: &isDirectory)
            store = (directory, !(exists && isDirectory.boolValue))
        default:
            writeError("Usage:\n\(usage)")
            return 64
        }
        let itemStore = ItemStore(rootDirectory: store.directory)
        if name == modelContextServerName {
            return ModelContextServer(store: itemStore, isStoreMissing: store.isMissing, version: version).run()
        }
        if store.isMissing {
            writeError("The folder the items are kept in, \(store.directory.nativePath), is not there.")
            return 1
        }
        if itemStore.isBeingMoved() {
            writeError(ItemStore.StoreError.beingMoved.errorDescription ?? "The items are being moved.")
            return 1
        }
        do {
            let count = try ItemExport.write(itemStore, to: .standardOutput)
            writeError("Exported \(count) \(count == 1 ? "item" : "items") from \(store.directory.nativePath).")
            return 0
        } catch {
            writeError("The items could not be exported: \(error.localizedDescription)")
            return 1
        }
    }

    /// The version of the program, as its bundle names it, where it has one.
    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development"
    }

    static func writeError(_ message: String) {
        try? FileHandle.standardError.write(contentsOf: Data("\(message)\n".utf8))
    }
}
