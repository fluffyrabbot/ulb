import Foundation
import UniformTypeIdentifiers

/// The history on disk: one directory per item under `items/`, holding `item.json`
/// and, for image and file payloads, the payload file under `payload/`.
///
/// An item is assembled under `incoming/` and moved into place in one step, so a
/// reader never sees a partial item and several processes can add items at once.
public struct ItemStore: Sendable {
    public enum StoreError: Error, Equatable {
        case fileNotFound(URL)
    }

    static let recordFileName = "item.json"
    /// Payload files are kept apart from the record, so a file of any name can be stored.
    static let payloadDirectoryName = "payload"

    public let rootDirectory: URL

    public init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory
    }

    var itemsDirectory: URL { rootDirectory.appending(path: "items", directoryHint: .isDirectory) }
    var incomingDirectory: URL { rootDirectory.appending(path: "incoming", directoryHint: .isDirectory) }

    func directory(of id: UUID) -> URL {
        itemsDirectory.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    /// Stores a capture under the given reaction and returns the new item.
    @discardableResult
    public func save(
        _ capture: Capture,
        reaction: Reaction,
        method: Provenance.Method,
        application: SourceApplication? = nil,
        date: Date = Date()
    ) throws -> Item {
        let fileManager = FileManager.default
        let id = UUID()
        let staging = incomingDirectory.appending(path: id.uuidString, directoryHint: .isDirectory)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        var succeeded = false
        defer { if !succeeded { try? fileManager.removeItem(at: staging) } }

        let payload = try storePayload(of: capture.content, in: staging)
        let item = Item(
            id: id,
            reactionIdentifier: reaction.id,
            payload: payload,
            provenance: Provenance(
                method: method,
                application: application,
                sourceURL: capture.sourceURL,
                title: capture.title,
                pageURL: capture.pageURL,
                pageTitle: capture.pageTitle
            ),
            // The date is reduced to the precision the record keeps, so the returned
            // item equals the one read back later.
            captureDate: Self.date(milliseconds: Self.milliseconds(of: date))
        )
        try Self.encoder.encode(item).write(to: staging.appending(path: Self.recordFileName))

        try fileManager.createDirectory(at: itemsDirectory, withIntermediateDirectories: true)
        try fileManager.moveItem(at: staging, to: directory(of: id))
        succeeded = true
        return item
    }

    /// Every stored item, newest first. A directory without a readable record is skipped.
    public func items() throws -> [Item] {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: itemsDirectory.path(percentEncoded: false)) else { return [] }
        let directories = try fileManager.contentsOfDirectory(
            at: itemsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        let items = directories.compactMap { directory -> Item? in
            guard let data = try? Data(contentsOf: directory.appending(path: Self.recordFileName)) else { return nil }
            return try? Self.decoder.decode(Item.self, from: data)
        }
        // Items captured in the same millisecond are ordered by identifier, so the order is stable.
        return items.sorted { left, right in
            (left.captureDate, left.id.uuidString) > (right.captureDate, right.id.uuidString)
        }
    }

    /// Deletes an item and its payload file.
    public func remove(_ item: Item) throws {
        try FileManager.default.removeItem(at: directory(of: item.id))
    }

    /// The location of the payload file, for image and file payloads.
    public func payloadFileURL(of item: Item) -> URL? {
        switch item.payload {
        case .image(let fileName), .file(let fileName):
            directory(of: item.id)
                .appending(path: Self.payloadDirectoryName, directoryHint: .isDirectory)
                .appending(path: fileName)
        case .link, .text:
            nil
        }
    }

    private func storePayload(of content: Capture.Content, in itemDirectory: URL) throws -> Item.Payload {
        let directory = itemDirectory.appending(path: Self.payloadDirectoryName, directoryHint: .isDirectory)
        switch content {
        case .image(let data, let typeIdentifier):
            let fileExtension = UTType(typeIdentifier)?.preferredFilenameExtension ?? "image"
            let fileName = "image.\(fileExtension)"
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appending(path: fileName))
            return .image(fileName: fileName)

        case .file(let url):
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
            else { throw StoreError.fileNotFound(url) }
            // A directory is recorded by reference; copying a whole tree is not a reaction.
            if isDirectory.boolValue { return .link(url) }
            let fileName = url.lastPathComponent
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: directory.appending(path: fileName))
            let isImage = UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
            return isImage ? .image(fileName: fileName) : .file(fileName: fileName)

        case .link(let url):
            return .link(url)

        case .text(let text):
            return .text(text)
        }
    }

    /// Dates are recorded as whole milliseconds since 1970: exact to read back,
    /// and fine enough that items captured within the same second keep their order.
    static func milliseconds(of date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    static func date(milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(milliseconds(of: date))
        }
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            date(milliseconds: try decoder.singleValueContainer().decode(Int64.self))
        }
        return decoder
    }
}
