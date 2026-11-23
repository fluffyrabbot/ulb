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
        /// The store is being moved to another folder, and takes nothing until that is
        /// done (see `isBeingMoved(now:)`).
        case beingMoved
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
    /// Moves a file to the Trash and returns where it now is, when the Trash says (see
    /// `Trash.move`). Tests give one that keeps their files out of the person's Trash.
    let moveToTrash: @Sendable (URL) throws -> URL?

    public init(
        rootDirectory: URL,
        moveToTrash: @escaping @Sendable (URL) throws -> URL? = { try Trash.move($0) }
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
        externalReaction: ExternalReaction? = nil,
        application: SourceApplication? = nil,
        date: Date = Date()
    ) throws -> Item {
        try ensureNotBeingMoved()
        // The reaction as its folder is now: it may have been renamed since it was read.
        guard let reaction = reactions().first(where: { $0.id == reaction.id }) else {
            throw StoreError.unknownReaction(reaction.id)
        }
        return try withStagingDirectory { staging in
            let (file, fileExtension) = try stage(capture.content, in: staging)
            let record = Record(
                version: Self.recordVersion,
                captureDate: Self.milliseconds(of: date),
                provenance: Provenance(
                    method: method,
                    externalReaction: externalReaction?.rawValue,
                    application: application,
                    sourceURL: capture.sourceURL,
                    title: capture.title,
                    pageURL: capture.pageURL,
                    pageTitle: capture.pageTitle
                )
            )
            try Self.writeMetadata(record: record, on: file, allowOnlyLackOfRoom: true)

            let folder = folder(of: reaction)
            let stem = "\(Self.datePrefix(of: date)) \(Self.title(of: capture))"
            // Asked again: staging a large file takes a while, and a move may have begun.
            try ensureNotBeingMoved()
            let placed = try Self.place(file, in: folder, stem: stem, fileExtension: fileExtension)
            return try item(at: placed, reaction: reaction)
        }
    }

    /// Creates a temporary staging directory under `.incoming` and removes it once `body` finishes.
    func withStagingDirectory<T>(_ body: (URL) throws -> T) throws -> T {
        let fileManager = FileManager.default
        let staging = incomingDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        // Empty once the item has been moved into place; holding what is left otherwise.
        defer { try? fileManager.removeItem(at: staging) }
        return try body(staging)
    }

    /// Writes the store's record and `WhereFrom` extended attributes onto `file`.
    static func writeMetadata(record: Record, on file: URL, allowOnlyLackOfRoom: Bool) throws {
        // The record first: it is the one the history reads, and room may be short.
        do {
            try ExtendedAttribute.set(Self.recordAttributeName, to: Self.encoder.encode(record), on: file)
        } catch ExtendedAttribute.Failure.lackOfRoom where allowOnlyLackOfRoom {
            // The content is kept without its record, as a file put in by other means is.
        } catch {
            if allowOnlyLackOfRoom { throw error }
        }
        let whereFrom = [record.provenance.sourceURL, record.provenance.pageURL].compactMap { $0?.absoluteString }
        if !whereFrom.isEmpty { try? WhereFrom.write(whereFrom, on: file) }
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
            // The extension is the file's own, less anything another platform would refuse.
            return (file, Self.fileNameSafe(url.pathExtension))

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
            let name = PortableFileName.name(stem: number == 1 ? stem : "\(stem) \(number)", fileExtension: fileExtension)
            let destination = folder.appending(path: name)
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
        let components = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        let year = padded(components.year ?? 0, width: 4)
        let month = padded(components.month ?? 0, width: 2)
        let day = padded(components.day ?? 0, width: 2)
        let hour = padded(components.hour ?? 0, width: 2)
        let minute = padded(components.minute ?? 0, width: 2)
        return "\(year)-\(month)-\(day) \(hour).\(minute)"
    }

    static func padded(_ value: Int, width: Int) -> String {
        let text = String(max(0, value))
        if text.count >= width { return text }
        return String(repeating: "0", count: width - text.count) + text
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
            // Only the words of a post are titled: they are named for the post, as its link was.
            candidates = [capture.title, text.split(whereSeparator: \.isNewline).first.map(String.init), capture.pageTitle]
            fallback = "Text"
        }
        return candidates.lazy.compactMap { $0.map(Self.fileNameSafe) }.first { !$0.isEmpty } ?? fallback
    }

    /// A string made fit to be part of a file name on every platform (see
    /// `PortableFileName.safe`), and at most the longest title a name carries.
    static func fileNameSafe(_ string: String) -> String {
        PortableFileName.safe(string, maximumLength: maximumTitleLength)
    }

    // MARK: - Reading

    /// Every item in the reactions' folders, newest first. A file that cannot be read is skipped.
    public func items() throws -> [Item] {
        readEntries(for: reactions()).map(\.item)
    }

    func readEntries(for reactions: [Reaction]) -> [(item: Item, fileSize: Int?, modificationDate: Date?)] {
        var entries: [(item: Item, fileSize: Int?, modificationDate: Date?)] = []
        for reaction in reactions {
            entries += itemFiles(of: reaction).compactMap { try? itemEntry(at: $0, reaction: reaction) }
        }
        // Items captured in the same millisecond are ordered by path, so the order is stable.
        return entries.sorted { left, right in (left.item.captureDate, left.item.id) > (right.item.captureDate, right.item.id) }
    }

    /// The properties of a file that say whether it is a folder, its size, and when it
    /// came to be where it is. Only Apple's file systems record when a file was put into its folder.
    static var itemResourceKeys: Set<URLResourceKey> {
        #if canImport(Darwin)
        [.isDirectoryKey, .fileSizeKey, .addedToDirectoryDateKey, .creationDateKey, .contentModificationDateKey]
        #else
        [.isDirectoryKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey]
        #endif
    }

    /// The files in a reaction's folder that are items: not hidden, and not the file
    /// holding the folder's custom Finder icon.
    func itemFiles(of reaction: Reaction) -> [URL] {
        let files = FileManager.default.visibleEntries(of: folder(of: reaction), properties: Self.itemResourceKeys)
        return files.filter { !Self.isHidden($0) && $0.lastPathComponent != "Icon\r" }
    }

    /// Whether a file is hidden in the store: its name starts with a dot. That is how
    /// Apple platforms and Linux hide a file, and it goes wherever the file does;
    /// Windows hides by a mark on the file instead, and what it hides is left out too.
    static func isHidden(_ file: URL) -> Bool {
        file.lastPathComponent.hasPrefix(".")
    }

    /// The item a file in a reaction's folder is.
    func item(at file: URL, reaction: Reaction) throws -> Item {
        try itemEntry(at: file, reaction: reaction).item
    }

    /// Reads an item together with the file size and modification date obtained from the
    /// same resource-values lookup.
    func itemEntry(at file: URL, reaction: Reaction) throws -> (item: Item, fileSize: Int?, modificationDate: Date?) {
        let name = file.lastPathComponent
        let values = try file.resourceValues(forKeys: Self.itemResourceKeys)
        let record = ExtendedAttribute.value(Self.recordAttributeName, of: file)
            .flatMap { try? Self.decoder.decode(Record.self, from: $0) }
        let provenance = record?.provenance ?? Self.provenanceFromWhereFrom(of: file)
        let captureDate = record.map { Self.date(milliseconds: $0.captureDate) } ?? Self.dateWithoutRecord(values)
        let isDirectory = values.isDirectory ?? false
        let item = Item(
            id: "\(reaction.folderName)/\(name)",
            reactionIdentifier: reaction.id,
            payload: Self.payload(of: file, isDirectory: isDirectory),
            provenance: provenance,
            captureDate: captureDate
        )
        return (item, isDirectory ? nil : values.fileSize, values.contentModificationDate)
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

    // MARK: - Moving

    /// Moves an item's file into another reaction's folder, under its own name or the
    /// first free one after it, never replacing a file. Returns the item as it is read
    /// from its new place; an item already under that reaction is returned as it is.
    @discardableResult
    public func move(_ item: Item, to reactionIdentifier: String) throws -> Item {
        try ensureNotBeingMoved()
        let destination = try currentReaction(reactionIdentifier, among: reactions())
        guard item.reactionIdentifier != destination.id else { return item }
        let file = fileURL(of: item)
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
            throw StoreError.fileNotFound(file)
        }
        return try self.item(at: try move(file, of: item, into: destination), reaction: destination)
    }

    /// Moves an item's file into a reaction's folder, under the file's own name or the
    /// one given, and returns where it was put.
    ///
    /// A file with no record is dated by when it was put into its folder, which this
    /// move would make now. So such a file is first given a record of the date and
    /// provenance it was read with, and the item stays on the day it was saved.
    func move(_ file: URL, of item: Item, into destination: Reaction, named fileName: String? = nil) throws -> URL {
        if ExtendedAttribute.value(Self.recordAttributeName, of: file) == nil {
            let record = Record(
                version: Self.recordVersion, captureDate: Self.milliseconds(of: item.captureDate), provenance: item.provenance
            )
            // Without room for the record the file moves all the same, and takes today's date.
            try? ExtendedAttribute.set(Self.recordAttributeName, to: Self.encoder.encode(record), on: file)
        }
        let name = (fileName ?? file.lastPathComponent) as NSString
        return try Self.place(file, in: folder(of: destination), stem: name.deletingPathExtension, fileExtension: name.pathExtension)
    }

    /// Copies an item's file into another reaction's folder, under its own name or the
    /// first free one after it, never replacing a file, and returns the copy as it is
    /// read from there. The copy keeps the date and provenance the item was read with,
    /// so it stays on the item's day and says where the item came from.
    ///
    /// The copy is made whole under `.incoming` and moved into place in one step, as a
    /// save is, so no reader takes a half-written file for an item.
    @discardableResult
    public func copy(_ item: Item, to reactionIdentifier: String) throws -> Item {
        try ensureNotBeingMoved()
        let destination = try currentReaction(reactionIdentifier, among: reactions())
        let file = fileURL(of: item)
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: file.path(percentEncoded: false)) else { throw StoreError.fileNotFound(file) }
        return try withStagingDirectory { staging in
            let copied = staging.appending(path: file.lastPathComponent)
            try fileManager.copyItem(at: file, to: copied)
            // Written whether or not the platform's copy carried the attributes along.
            let record = Record(version: Self.recordVersion, captureDate: Self.milliseconds(of: item.captureDate), provenance: item.provenance)
            try Self.writeMetadata(record: record, on: copied, allowOnlyLackOfRoom: false)
            let name = file.lastPathComponent as NSString
            try ensureNotBeingMoved()
            let placed = try Self.place(copied, in: folder(of: destination), stem: name.deletingPathExtension, fileExtension: name.pathExtension)
            return try self.item(at: placed, reaction: destination)
        }
    }

    // MARK: - Removing

    /// Moves an item's file to the Trash, from where it can be put back. Returns where
    /// the Trash keeps it, when the Trash says (see `Trash.move`).
    @discardableResult
    public func remove(_ item: Item) throws -> URL? {
        try ensureNotBeingMoved()
        return try moveToTrash(fileURL(of: item))
    }

    /// Puts a removed item back: moves its file from where the Trash kept it into its
    /// reaction's folder as that is now, under the name it had or the first free one
    /// after it, never replacing a file. Returns the item as it is read from there,
    /// with the date and provenance it had.
    @discardableResult
    public func restore(_ item: Item, from trashed: URL) throws -> Item {
        try ensureNotBeingMoved()
        let reaction = try currentReaction(item.reactionIdentifier, among: reactions())
        guard FileManager.default.fileExists(atPath: trashed.path(percentEncoded: false)) else {
            throw StoreError.fileNotFound(trashed)
        }
        let name = (item.id as NSString).lastPathComponent
        let placed = try move(trashed, of: item, into: reaction, named: name)
        Trash.discardRecord(of: trashed)
        return try self.item(at: placed, reaction: reaction)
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

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static let decoder = JSONDecoder()
}

extension ItemStore.StoreError: LocalizedError {
    /// What a person is told when the store refuses something.
    public var errorDescription: String? {
        switch self {
        case .fileNotFound(let file): "“\(file.lastPathComponent)” is no longer there."
        case .unknownReaction: "That reaction is no longer there."
        case .noFreeName(let stem): "No name is free for “\(stem)” in its folder."
        case .nameTaken(let name): "A folder named \(name) is already in the store."
        case .lastReaction: "The button needs at least one reaction."
        case .beingMoved: "Your items are being moved to another folder. Try again when that is done."
        }
    }
}
