import Foundation

/// The history on disk, laid out for people as much as for this application.
///
/// The root holds one folder per reaction, named by the reaction's emoji and title, and each item
/// is one ordinary file in its reaction's folder: an image, a video or any other file as
/// it was captured, a link as a link file (see `LinkFile`) and text as a `.txt` file. The folders are
/// the source of truth. A file put into a reaction's folder by any means is an item under
/// that reaction; moving it to another reaction's folder changes its reaction; renaming
/// or deleting it in the Finder renames or deletes the item. Anything else in the root,
/// and anything hidden, is not part of the history.
///
/// How an item was captured is recorded on its file in an extended attribute, and its
/// web addresses also where the platform keeps them (see `WhereFrom`), which on a Mac
/// is what the Finder shows as "Where from". Losing either loses only that record: the
/// file is still read as an item, dated by when it was put into its folder. So an item
/// is stored even on a file system that cannot hold its record.
///
/// An item is assembled under the hidden `.incoming` folder and moved into place in one
/// step that never replaces an existing file, so a reader never sees a partial item and
/// several processes can add items at once.
public struct ItemStore: Sendable {
    public enum StoreError: Error, Equatable {
        case fileNotFound(URL)
        case unknownReaction(String)
        /// Every name tried for a new item was taken.
        case noFreeName(String)
        /// A reaction's folder would take the name of a folder already there.
        case nameTaken(String)
        /// The store's only reaction cannot be removed.
        case lastReaction
    }

    /// The extended attribute holding an item's record: how and when it was captured.
    public static let recordAttributeName = "io.github.fluffyrabbot.universal-like-button.record"
    /// The version of the record this application writes. A reader accepts any version
    /// whose fields it can decode, since later versions only add fields.
    public static let recordVersion = 1
    static let incomingDirectoryName = ".incoming"
    /// The most of a text file read as an item's text.
    static let maximumTextSize = 1024 * 1024
    /// The longest title a new item's file name carries, in characters.
    static let maximumTitleLength = 80

    public let rootDirectory: URL
    /// Moves a file to the Trash. Tests give one that keeps their files out of the person's Trash.
    let moveToTrash: @Sendable (URL) throws -> Void

    public init(
        rootDirectory: URL,
        moveToTrash: @escaping @Sendable (URL) throws -> Void = { try Trash.move($0) }
    ) {
        self.rootDirectory = rootDirectory
        self.moveToTrash = moveToTrash
    }

    var incomingDirectory: URL { rootDirectory.appending(path: Self.incomingDirectoryName, directoryHint: .isDirectory) }

    public func folder(of reaction: Reaction) -> URL {
        rootDirectory.appending(path: reaction.folderName, directoryHint: .isDirectory)
    }

    // MARK: - Saving

    /// Stores a capture under the given reaction and returns the new item, as it is read back.
    @discardableResult
    public func save(
        _ capture: Capture,
        reaction: Reaction,
        method: Provenance.Method?,
        application: SourceApplication? = nil,
        date: Date = Date()
    ) throws -> Item {
        // The reaction as its folder is now: it may have been renamed since it was read.
        guard let reaction = reactions().first(where: { $0.id == reaction.id }) else {
            throw StoreError.unknownReaction(reaction.id)
        }
        let fileManager = FileManager.default
        let staging = incomingDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        // Empty once the item has been moved into place; holding what is left otherwise.
        defer { try? fileManager.removeItem(at: staging) }

        let (file, fileExtension) = try stage(capture.content, in: staging)
        let record = Record(
            version: Self.recordVersion,
            captureDate: Self.milliseconds(of: date),
            provenance: Provenance(
                method: method,
                application: application,
                sourceURL: capture.sourceURL,
                title: capture.title,
                pageURL: capture.pageURL,
                pageTitle: capture.pageTitle
            )
        )
        // The record first: it is the one the history reads, and room may be short.
        do {
            try ExtendedAttribute.set(Self.recordAttributeName, to: Self.encoder.encode(record), on: file)
        } catch let error as POSIXError where ExtendedAttribute.isLackOfRoom(error) {
            // The content is kept without its record, as a file put in by other means is.
        }
        let whereFrom = [record.provenance.sourceURL, record.provenance.pageURL].compactMap { $0?.absoluteString }
        if !whereFrom.isEmpty { try? WhereFrom.write(whereFrom, on: file) }

        let folder = folder(of: reaction)
        let stem = "\(Self.datePrefix(of: date)) \(Self.title(of: capture))"
        let placed = try Self.place(file, in: folder, stem: stem, fileExtension: fileExtension)
        return try item(at: placed, reaction: reaction)
    }

    /// Writes the content as one file under the staging directory. Returns the file and
    /// the extension its final name takes.
    private func stage(_ content: Capture.Content, in staging: URL) throws -> (URL, String) {
        switch content {
        case .image(let data, let typeIdentifier):
            let fileExtension = ImageFormat.filenameExtension(ofTypeIdentifier: typeIdentifier) ?? "image"
            let file = staging.appending(path: "item.\(fileExtension)")
            try data.write(to: file)
            return (file, fileExtension)

        case .file(let url):
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
            else { throw StoreError.fileNotFound(url) }
            // A directory is recorded by reference; copying a whole tree is not a reaction.
            if isDirectory.boolValue { return try stage(.link(url), in: staging) }
            let file = staging.appending(path: url.lastPathComponent)
            try FileManager.default.copyItem(at: url, to: file)
            return (file, url.pathExtension)

        case .link(let url):
            let file = staging.appending(path: "item.\(LinkFile.filenameExtension)")
            try LinkFile.contents(linkingTo: url).write(to: file)
            return (file, LinkFile.filenameExtension)

        case .text(let text):
            let file = staging.appending(path: "item.txt")
            try Data(text.utf8).write(to: file)
            return (file, "txt")
        }
    }

    /// Moves a staged file into a folder under the first free name of the form
    /// `stem.extension`, `stem 2.extension`, `stem 3.extension` and so on. The move
    /// never replaces a file, even one another process places at the same moment.
    static func place(_ file: URL, in folder: URL, stem: String, fileExtension: String) throws -> URL {
        for number in 1...1000 {
            let name = number == 1 ? stem : "\(stem) \(number)"
            let destination = folder.appending(path: fileExtension.isEmpty ? name : "\(name).\(fileExtension)")
            do {
                try FileManager.default.renameWithoutReplacing(file, to: destination)
                return destination
            } catch let error as POSIXError where error.code == .EEXIST {
                continue
            }
        }
        throw StoreError.noFreeName(stem)
    }

    /// The start of a new item's file name: the minute it was captured, in local time,
    /// so the Finder lists a folder in the order of capture.
    static func datePrefix(of date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH.mm"
        return formatter.string(from: date)
    }

    /// The title a new item's file name carries: what the capture is called, or what it is.
    static func title(of capture: Capture) -> String {
        let candidates: [String?]
        let fallback: String
        switch capture.content {
        case .image:
            candidates = [capture.pageTitle, capture.title, capture.sourceURL?.deletingPathExtension().lastPathComponent]
            fallback = "Image"
        case .file(let url):
            candidates = [capture.pageTitle, capture.title, url.deletingPathExtension().lastPathComponent]
            fallback = "File"
        case .link(let url):
            candidates = [capture.title, capture.pageTitle, url.host(), url.lastPathComponent]
            fallback = "Link"
        case .text(let text):
            candidates = [text.split(whereSeparator: \.isNewline).first.map(String.init), capture.pageTitle]
            fallback = "Text"
        }
        return candidates.lazy.compactMap { $0.map(Self.fileNameSafe) }.first { !$0.isEmpty } ?? fallback
    }

    /// A string made fit to be part of a file name: no path separators, colons or
    /// control characters, single spaces, no leading dot, and at most the longest
    /// title a name carries.
    static func fileNameSafe(_ string: String) -> String {
        var result = ""
        var lastWasSpace = true
        for character in string {
            if character == "/" || character == ":" {
                result.append("-")
                lastWasSpace = false
            } else if character.isWhitespace || character.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
                if !lastWasSpace { result.append(" ") }
                lastWasSpace = true
            } else {
                result.append(character)
                lastWasSpace = false
            }
        }
        while result.hasPrefix(".") { result.removeFirst() }
        result = String(result.prefix(maximumTitleLength))
        return result.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Reading

    /// Every item in the reactions' folders, newest first. A file that cannot be read is skipped.
    public func items() throws -> [Item] {
        var items: [Item] = []
        for reaction in reactions() {
            items += itemFiles(of: reaction).compactMap { try? item(at: $0, reaction: reaction) }
        }
        // Items captured in the same millisecond are ordered by path, so the order is stable.
        return items.sorted { left, right in (left.captureDate, left.id) > (right.captureDate, right.id) }
    }

    /// The properties of a file that say whether it is a folder and when it came to be
    /// where it is. Only Apple's file systems record when a file was put into its folder.
    static var itemResourceKeys: Set<URLResourceKey> {
        #if canImport(Darwin)
        [.isDirectoryKey, .addedToDirectoryDateKey, .creationDateKey, .contentModificationDateKey]
        #else
        [.isDirectoryKey, .creationDateKey, .contentModificationDateKey]
        #endif
    }

    /// The files in a reaction's folder that are items: not hidden, and not the file
    /// holding the folder's custom Finder icon.
    func itemFiles(of reaction: Reaction) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder(of: reaction),
            includingPropertiesForKeys: Array(Self.itemResourceKeys),
            options: [.skipsHiddenFiles]
        )) ?? []
        return files.filter { $0.lastPathComponent != "Icon\r" }
    }

    /// The item a file in a reaction's folder is.
    func item(at file: URL, reaction: Reaction) throws -> Item {
        let name = file.lastPathComponent
        let values = try file.resourceValues(forKeys: Self.itemResourceKeys)
        let record = ExtendedAttribute.value(Self.recordAttributeName, of: file)
            .flatMap { try? Self.decoder.decode(Record.self, from: $0) }
        let provenance = record?.provenance ?? Self.provenanceFromWhereFrom(of: file)
        let captureDate = record.map { Self.date(milliseconds: $0.captureDate) } ?? Self.dateWithoutRecord(values)
        return Item(
            id: "\(reaction.folderName)/\(name)",
            reactionIdentifier: reaction.id,
            payload: Self.payload(of: file, isDirectory: values.isDirectory ?? false),
            provenance: provenance,
            captureDate: captureDate
        )
    }

    /// The date of a file with no record: when it was put into its folder, where the
    /// file system records that, else when it was made, else when it last changed.
    static func dateWithoutRecord(_ values: URLResourceValues) -> Date {
        #if canImport(Darwin)
        if let added = values.addedToDirectoryDate { return added }
        #endif
        return values.creationDate ?? values.contentModificationDate ?? Date(timeIntervalSince1970: 0)
    }

    /// What a file holds: a link for a link file, text for a `.txt` file, and
    /// otherwise an image or a file by its extension. A link or text file that cannot be
    /// read as one is a file.
    static func payload(of file: URL, isDirectory: Bool) -> Item.Payload {
        let name = file.lastPathComponent
        if isDirectory { return .file(fileName: name) }
        switch file.pathExtension.lowercased() {
        case LinkFile.propertyListExtension, LinkFile.internetShortcutExtension:
            if let url = LinkFile.url(in: file) { return .link(url) }
        case "txt":
            if let handle = try? FileHandle(forReadingFrom: file) {
                defer { try? handle.close() }
                if let data = try? handle.read(upToCount: maximumTextSize), let text = String(data: data, encoding: .utf8) {
                    return .text(text)
                }
                // An empty file reads as no data.
                return .text("")
            }
        default:
            if ImageFormat.isImage(filenameExtension: file.pathExtension) {
                return .image(fileName: name)
            }
        }
        return .file(fileName: name)
    }

    /// The provenance of a file with no record: the addresses the platform keeps on it
    /// (see `WhereFrom`), which browsers write on what they download.
    static func provenanceFromWhereFrom(of file: URL) -> Provenance {
        let urls = WhereFrom.addresses(of: file).compactMap { URL(string: $0) }
        return Provenance(method: nil, sourceURL: urls.first, pageURL: urls.dropFirst().first)
    }

    /// The location of an item's file.
    public func fileURL(of item: Item) -> URL {
        rootDirectory.appending(path: item.id)
    }

    /// The location of the file to open for image and file items; nil for links and
    /// text, whose content is not their file.
    public func payloadFileURL(of item: Item) -> URL? {
        switch item.payload {
        case .image, .file: fileURL(of: item)
        case .link, .text: nil
        }
    }

    // MARK: - Removing

    /// Moves an item's file to the Trash, from where it can be put back.
    public func remove(_ item: Item) throws {
        try moveToTrash(fileURL(of: item))
    }

    /// Removes what saves left under `.incoming` when they were cut short, for example
    /// by a crash, and that is older than `age` seconds. Returns how many were removed.
    @discardableResult
    public func removeAbandonedStaging(olderThan age: TimeInterval, now: Date = Date()) -> Int {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: incomingDirectory, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        var removed = 0
        for entry in entries {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard let modified, now.timeIntervalSince(modified) > age else { continue }
            if (try? FileManager.default.removeItem(at: entry)) != nil { removed += 1 }
        }
        return removed
    }

    // MARK: - Records

    /// What the record attribute holds.
    struct Record: Codable, Equatable {
        var version: Int
        /// Whole milliseconds since 1970.
        var captureDate: Int64
        var provenance: Provenance
    }

    /// Dates are recorded as whole milliseconds since 1970: exact to read back,
    /// and fine enough that items captured within the same second keep their order.
    static func milliseconds(of date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    static func date(milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static var decoder: JSONDecoder { JSONDecoder() }
}
