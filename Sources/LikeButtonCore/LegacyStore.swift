import Foundation

/// The store as the first versions of this application kept it: one directory per item
/// under `items/`, holding the record `item.json` and, for an image or file, the file
/// under `payload/`. Its items are moved into the current store once, at launch.
public enum LegacyStore {
    public struct Outcome: Equatable, Sendable {
        /// Items now in the current store and gone from the old one.
        public var moved: Int
        /// Items left where they were, because they could not be read or stored.
        public var kept: Int

        public init(moved: Int, kept: Int) {
            self.moved = moved
            self.kept = kept
        }
    }

    /// One `item.json`.
    struct Record: Decodable {
        var reactionIdentifier: String
        var payload: Item.Payload
        var provenance: Provenance
        /// Whole milliseconds since 1970.
        var captureDate: Int64
    }

    /// Whether a directory holds an old store with any item in it.
    public static func hasItems(at root: URL) -> Bool {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: itemsDirectory(of: root).path(percentEncoded: false))) ?? []
        return items.contains { !$0.hasPrefix(".") }
    }

    static func itemsDirectory(of root: URL) -> URL {
        root.appending(path: "items", directoryHint: .isDirectory)
    }

    /// Moves every readable item of the old store at `root` into `store`, keeping its
    /// reaction, provenance and date. An item is removed from the old store only once
    /// it is stored in the new one. The old store's directories are removed when
    /// nothing is left in them.
    @discardableResult
    public static func migrate(from root: URL, into store: ItemStore) -> Outcome {
        let fileManager = FileManager.default
        let itemsDirectory = itemsDirectory(of: root)
        let directories = (try? fileManager.contentsOfDirectory(
            at: itemsDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        var outcome = Outcome(moved: 0, kept: 0)
        let reactions = store.reactions()
        for directory in directories {
            do {
                let data = try Data(contentsOf: directory.appending(path: "item.json"))
                let record = try JSONDecoder().decode(Record.self, from: data)
                guard let reaction = reactions.first(where: { $0.id == record.reactionIdentifier }) else {
                    throw ItemStore.StoreError.unknownReaction(record.reactionIdentifier)
                }
                let content: Capture.Content
                switch record.payload {
                case .image(let fileName), .file(let fileName):
                    content = .file(directory.appending(path: "payload").appending(path: fileName))
                case .link(let url):
                    content = .link(url)
                case .text(let text):
                    content = .text(text)
                }
                let provenance = record.provenance
                try store.save(
                    Capture(
                        content: content,
                        sourceURL: provenance.sourceURL,
                        title: provenance.title,
                        pageURL: provenance.pageURL,
                        pageTitle: provenance.pageTitle
                    ),
                    reaction: reaction,
                    method: provenance.method,
                    application: provenance.application,
                    date: ItemStore.date(milliseconds: record.captureDate)
                )
                try fileManager.removeItem(at: directory)
                outcome.moved += 1
            } catch {
                outcome.kept += 1
            }
        }
        // `rmdir` removes a directory only when it is empty, which is the point.
        for directory in [itemsDirectory, root.appending(path: "incoming", directoryHint: .isDirectory), root] {
            _ = directory.withUnsafeFileSystemRepresentation { rmdir($0!) }
        }
        return outcome
    }
}
