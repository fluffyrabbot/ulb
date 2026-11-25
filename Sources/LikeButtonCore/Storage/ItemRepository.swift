import Foundation

/// Reads and writes stored items inside reaction folders without holding global folder caches.
package struct ItemRepository: Sendable {
    static let maximumTitleLength = 80

    let rootDirectory: URL
    let lock: StoreLock
    let reactions: ReactionRepository
    let moveToTrash: @Sendable (URL) throws -> URL?

    init(rootDirectory: URL, lock: StoreLock, reactions: ReactionRepository, moveToTrash: @escaping @Sendable (URL) throws -> URL?) {
        self.rootDirectory = rootDirectory
        self.lock = lock
        self.reactions = reactions
        self.moveToTrash = moveToTrash
    }

    @discardableResult
    func save(
        _ capture: Capture,
        reaction: Reaction,
        method: Provenance.Method?,
        externalReaction: ExternalReaction? = nil,
        application: SourceApplication? = nil,
        date: Date = Date()
    ) throws -> Item {
        try lock.ensureNotBeingMoved()
        guard let reaction = reactions.reactions().first(where: { $0.id == reaction.id }) else {
            throw StoreError.unknownReaction(reaction.id)
        }
        return try lock.withStagingDirectory { staging in
            let (file, fileExtension) = try stage(capture.content, in: staging)
            let record = StoreCodec.Record(
                version: StoreCodec.recordVersion,
                captureDate: date.unixMilliseconds,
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
            try StoreCodec.writeMetadata(record: record, on: file, allowOnlyLackOfRoom: true)

            let folder = reactions.folder(of: reaction)
            let stem = "\(Self.datePrefix(of: date)) \(Self.title(of: capture))"
            try lock.ensureNotBeingMoved()
            let placed = try UniqueNameAllocator.place(file, in: folder, stem: stem, fileExtension: fileExtension)
            return try item(at: placed, reaction: reaction)
        }
    }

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
            if isDirectory.boolValue { return try stage(.link(url), in: staging) }
            let file = staging.appending(path: url.lastPathComponent)
            try FileManager.default.copyItem(at: url, to: file)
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

    func items() throws -> [Item] {
        readEntries(for: reactions.reactions()).map(\.item)
    }

    func readEntries(for reactionList: [Reaction]) -> [(item: Item, fileSize: Int?, modificationDate: Date?)] {
        var entries: [(item: Item, fileSize: Int?, modificationDate: Date?)] = []
        for reaction in reactionList {
            for visible in visibleItems(of: reaction) {
                if let entry = try? itemEntry(at: visible.url, metadata: visible.metadata, reaction: reaction) {
                    entries.append(entry)
                }
            }
        }
        return entries.sorted { left, right in (left.item.captureDate, left.item.id) > (right.item.captureDate, right.item.id) }
    }

    private func visibleItems(of reaction: Reaction) -> [VisibleItemEntry] {
        FileManager.default.visibleItemEntries(in: reactions.folder(of: reaction))
            .filter { !Self.isHiddenItem($0.url) }
    }

    func itemFiles(of reaction: Reaction) -> [URL] {
        FileManager.default.visibleEntries(of: reactions.folder(of: reaction), properties: PlatformFileMetadata.itemResourceKeys)
            .filter { !Self.isHiddenItem($0) }
    }

    func itemCount(of reaction: Reaction) -> Int {
        itemFiles(of: reaction).count
    }

    private static func isHiddenItem(_ file: URL) -> Bool {
        let name = file.lastPathComponent
        return name.hasPrefix(".") || name == "Icon\r"
    }

    func item(at file: URL, reaction: Reaction) throws -> Item {
        let metadata = try PlatformFileMetadata.of(file)
        return try itemEntry(at: file, metadata: metadata, reaction: reaction).item
    }

    /// The item of an identifier (`"<folder name>/<file name>"`), found among the items
    /// its reaction's folder lists and never opened by the path given: no file the
    /// history does not show is reached, and only that one folder is read. The names
    /// are compared in their composed form, so an identifier written either way finds
    /// the file, which keeps the name it has on disk.
    func item(id: ItemID) -> (item: Item, reaction: Reaction, fileSize: Int?)? {
        let composedID = PortableFileName.composed(id.rawValue)
        let parts = composedID.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2,
              let reaction = reactions.reactions().first(where: { PortableFileName.composed($0.folderName) == parts[0] }),
              let listed = visibleItems(of: reaction).first(where: { PortableFileName.composed($0.url.lastPathComponent) == parts[1] }),
              let entry = try? itemEntry(at: listed.url, metadata: listed.metadata, reaction: reaction),
              PortableFileName.composed(entry.item.id.rawValue) == composedID
        else { return nil }
        return (entry.item, reaction, entry.fileSize)
    }

    func itemEntry(at file: URL, metadata: PlatformFileMetadata, reaction: Reaction) throws -> (item: Item, fileSize: Int?, modificationDate: Date?) {
        let name = file.lastPathComponent
        let record = StoreCodec.readRecord(of: file)
        let provenance = record?.provenance ?? StoreCodec.provenanceFromWhereFrom(of: file)
        let captureDate = record.map { Date.fromUnixMilliseconds($0.captureDate) } ?? metadata.fallbackDate
        let item = Item(
            id: ItemID("\(reaction.folderName)/\(name)"),
            reactionIdentifier: reaction.id,
            payload: Self.payload(of: file, isDirectory: metadata.isDirectory),
            provenance: provenance,
            captureDate: captureDate
        )
        return (item, metadata.fileSize, metadata.modificationDate)
    }

    static func payload(of file: URL, isDirectory: Bool) -> Item.Payload {
        let name = file.lastPathComponent
        if isDirectory { return .file(fileName: name) }
        switch file.pathExtension.lowercased() {
        case LinkFile.propertyListExtension, LinkFile.internetShortcutExtension:
            if let url = LinkFile.url(in: file) { return .link(url) }
        case "txt":
            if let text = StoreCodec.readUTF8Text(from: file, maxBytes: StoreCodec.textPreviewByteLimit) {
                return .text(text)
            }
        default:
            if ImageFormat.isImage(filenameExtension: file.pathExtension) {
                return .image(fileName: name)
            }
        }
        return .file(fileName: name)
    }

    func fullText(of item: Item) -> String? {
        guard case .text(let preview) = item.payload else { return nil }
        return StoreCodec.readUTF8Text(from: fileURL(of: item), maxBytes: StoreCodec.maximumTextSize) ?? preview
    }

    func fileURL(of item: Item) -> URL {
        rootDirectory.appending(path: item.id.rawValue)
    }

    func payloadFileURL(of item: Item) -> URL? {
        switch item.payload {
        case .image, .file: fileURL(of: item)
        case .link, .text: nil
        }
    }

    @discardableResult
    func move(_ item: Item, to reactionIdentifier: ReactionID) throws -> Item {
        try lock.ensureNotBeingMoved()
        let destination = try reactions.currentReaction(reactionIdentifier, among: reactions.reactions())
        guard item.reactionIdentifier != destination.id else { return item }
        let file = fileURL(of: item)
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
            throw StoreError.fileNotFound(file)
        }
        return try self.item(at: try move(file, of: item, into: destination), reaction: destination)
    }

    func move(_ file: URL, of item: Item, into destination: Reaction, named fileName: String? = nil) throws -> URL {
        if ExtendedAttribute.value(StoreCodec.recordAttributeName, of: file) == nil {
            let record = StoreCodec.Record(
                version: StoreCodec.recordVersion,
                captureDate: item.captureDate.unixMilliseconds,
                provenance: item.provenance
            )
            try? ExtendedAttribute.set(StoreCodec.recordAttributeName, to: StoreCodec.encoder.encode(record), on: file)
        }
        let name = (fileName ?? file.lastPathComponent) as NSString
        return try UniqueNameAllocator.place(
            file,
            in: reactions.folder(of: destination),
            stem: name.deletingPathExtension,
            fileExtension: name.pathExtension
        )
    }

    @discardableResult
    func copy(_ item: Item, to reactionIdentifier: ReactionID) throws -> Item {
        try lock.ensureNotBeingMoved()
        let destination = try reactions.currentReaction(reactionIdentifier, among: reactions.reactions())
        let file = fileURL(of: item)
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: file.path(percentEncoded: false)) else { throw StoreError.fileNotFound(file) }
        return try lock.withStagingDirectory { staging in
            let copied = staging.appending(path: file.lastPathComponent)
            try fileManager.copyItem(at: file, to: copied)
            let record = StoreCodec.Record(
                version: StoreCodec.recordVersion,
                captureDate: item.captureDate.unixMilliseconds,
                provenance: item.provenance
            )
            try StoreCodec.writeMetadata(record: record, on: copied, allowOnlyLackOfRoom: false)
            let name = file.lastPathComponent as NSString
            try lock.ensureNotBeingMoved()
            let placed = try UniqueNameAllocator.place(
                copied,
                in: reactions.folder(of: destination),
                stem: name.deletingPathExtension,
                fileExtension: name.pathExtension
            )
            return try self.item(at: placed, reaction: destination)
        }
    }

    @discardableResult
    func remove(_ item: Item) throws -> URL? {
        try lock.ensureNotBeingMoved()
        return try moveToTrash(fileURL(of: item))
    }

    @discardableResult
    func restore(_ item: Item, from trashed: URL) throws -> Item {
        try lock.ensureNotBeingMoved()
        let reaction = try reactions.currentReaction(item.reactionIdentifier, among: reactions.reactions())
        guard FileManager.default.fileExists(atPath: trashed.path(percentEncoded: false)) else {
            throw StoreError.fileNotFound(trashed)
        }
        let name = (item.id.rawValue as NSString).lastPathComponent
        let placed = try move(trashed, of: item, into: reaction, named: name)
        Trash.discardRecord(of: trashed)
        return try self.item(at: placed, reaction: reaction)
    }

    static func datePrefix(of date: Date) -> String {
        let components = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        let year = padded(components.year ?? 0, width: 4)
        let month = padded(components.month ?? 0, width: 2)
        let day = padded(components.day ?? 0, width: 2)
        let hour = padded(components.hour ?? 0, width: 2)
        let minute = padded(components.minute ?? 0, width: 2)
        return "\(year)-\(month)-\(day) \(hour).\(minute)"
    }

    private static func padded(_ value: Int, width: Int) -> String {
        let text = String(max(0, value))
        if text.count >= width { return text }
        return String(repeating: "0", count: width - text.count) + text
    }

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
            candidates = [capture.title, text.split(whereSeparator: \.isNewline).first.map(String.init), capture.pageTitle]
            fallback = "Text"
        }
        return candidates.lazy.compactMap { $0.map(Self.fileNameSafe) }.first { !$0.isEmpty } ?? fallback
    }

    static func fileNameSafe(_ string: String) -> String {
        PortableFileName.safe(string, maximumLength: maximumTitleLength)
    }
}
