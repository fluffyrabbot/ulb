// SPDX-License-Identifier: MIT

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Reads and writes stored items inside reaction folders, using a per-store stat-validated
/// in-memory entry cache to avoid re-reading unchanged files across snapshots.
package struct ItemRepository: Sendable {
    static let maximumTitleLength = 80

    let rootDirectory: URL
    let lock: StoreLock
    let reactions: ReactionRepository
    let moveToTrash: @Sendable (URL) throws -> URL?
    let isFileDataless: @Sendable (URL) -> Bool
    let usesDefaultDatalessCheck: Bool
    let snapshotCache: SnapshotEntryCache
    let rootAuthorization: RootAuthorization

    init(
        rootDirectory: URL,
        lock: StoreLock,
        reactions: ReactionRepository,
        moveToTrash: @escaping @Sendable (URL) throws -> URL?,
        isFileDataless: @escaping @Sendable (URL) -> Bool = FileAvailability.isDataless,
        usesDefaultDatalessCheck: Bool = false,
        snapshotCache: SnapshotEntryCache = SnapshotEntryCache(),
        rootAuthorization: RootAuthorization = .primaryOnly
    ) {
        self.rootDirectory = rootDirectory
        self.lock = lock
        self.reactions = reactions
        self.moveToTrash = moveToTrash
        self.isFileDataless = isFileDataless
        self.usesDefaultDatalessCheck = usesDefaultDatalessCheck
        self.snapshotCache = snapshotCache
        self.rootAuthorization = rootAuthorization
    }

    func fullText(of item: Item) -> String? {
        guard case .text(let preview) = item.payload else { return nil }
        guard let file = try? validatedFileURL(of: item) else { return preview }
        if isFileDataless(file) { return preview }
        return StoreCodec.readUTF8Text(from: file, maxBytes: StoreCodec.maximumTextSize) ?? preview
    }

    func fileURL(of item: Item, authSnapshot: RootAuthorization.Snapshot? = nil) -> URL {
        (try? validatedFileURL(of: item, authSnapshot: authSnapshot, requireExisting: false))
            ?? lock.storeLockFile.appending(path: "invalid-item-id")
    }

    /// The item's stable UUID, read from its record without faulting a cloud file. A file
    /// whose contents are in the cloud keeps its record here, as the scan reads it; a file
    /// replaced by a `.icloud` placeholder does not.
    func itemUUID(of item: Item) -> UUID? {
        guard let file = try? validatedFileURL(of: item),
              !FileAvailability.hasCloudPlaceholder(for: file)
        else { return nil }
        return StoreCodec.readRecord(of: file)?.itemUUID
    }

    /// The item's stable UUID, read from its record, or written to it now (as an extended
    /// attribute, leaving the file's bytes alone) when it has none.
    ///
    /// None while the item's file is in the cloud without one, or the record cannot be
    /// written for now: what is kept for the item under its UUID (a note made of it) must be
    /// kept under the one it will keep. Only on a volume that keeps no extended attributes is
    /// a UUID made from the item's name and capture date, which changes if the item moves.
    func ensureItemUUID(for item: Item) -> UUID? {
        if let existing = itemUUID(of: item) { return existing }
        // Never write extended attributes or synthesize metadata into read-only library roots.
        guard rootAuthorization.capabilities(for: item.id).allowsMetadataMutation else { return nil }
        guard let file = try? validatedFileURL(of: item),
              !isFileDataless(file),
              !FileAvailability.hasCloudPlaceholder(for: file)
        else { return nil }
        return try? lock.withLock { () -> UUID? in
            if let existing = StoreCodec.readRecord(of: file)?.itemUUID {
                return existing
            }
            let generated = UUID()
            var record = StoreCodec.readRecord(of: file) ?? StoreCodec.Record(
                version: StoreCodec.recordVersion,
                captureDate: item.captureDate.unixMilliseconds,
                provenance: item.provenance,
                linkURL: {
                    if case .link(let url) = item.payload { return url }
                    return nil
                }()
            )
            record.itemUUID = generated
            do {
                try ExtendedAttribute.set(StoreCodec.recordAttributeName, to: StoreCodec.encoder.encode(record), on: file)
                return generated
            } catch ExtendedAttribute.Failure.lackOfRoom {
                return Self.fallbackStableUUID(for: item)
            } catch {
                return nil
            }
        }
    }

    /// The UUID of an item on a volume that keeps no extended attributes, made from its name
    /// and capture date.
    private static func fallbackStableUUID(for item: Item) -> UUID {
        let seed = "\(PortableFileName.composed(item.id.rawValue))|\(item.captureDate.unixMilliseconds)"
        var h1: UInt64 = 0xcbf2_9ce4_8422_2325
        var h2: UInt64 = 0x8422_2325_cbf2_9ce4
        for byte in seed.utf8 {
            h1 = (h1 ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
            h2 = (h2 ^ UInt64(byte &+ 0x5A)) &* 0x0000_0100_0000_01b3
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(16)
        withUnsafeBytes(of: h1.bigEndian) { bytes.append(contentsOf: $0) }
        withUnsafeBytes(of: h2.bigEndian) { bytes.append(contentsOf: $0) }
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    func validatedFileURL(
        of item: Item,
        authSnapshot: RootAuthorization.Snapshot? = nil,
        requireExisting: Bool = true
    ) throws -> URL {
        guard let locator = ItemLocator(itemID: item.id) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        return try locator.resolveURL(
            primaryRoot: rootDirectory,
            mountedRoot: { id in
                if let authSnapshot { return authSnapshot.rootDirectory(for: id) }
                return rootAuthorization.rootDirectory(for: id)
            },
            requireExisting: requireExisting
        )
    }

    func payloadFileURL(of item: Item) -> URL? {
        switch item.payload {
        case .image, .file: try? validatedFileURL(of: item)
        case .link, .text: nil
        }
    }

    @discardableResult
    func move(_ item: Item, to reactionIdentifier: ReactionID) throws -> Item {
        try rootAuthorization.requireDestructiveMutation(for: item.id, operation: "move items")
        return try lock.withLock {
            let destination = try reactions.currentReaction(reactionIdentifier, among: reactions.reactions())
            guard item.reactionIdentifier != destination.id else { return item }
            let file = try validatedFileURL(of: item, requireExisting: false)
            guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
                throw StoreError.fileNotFound(file)
            }
            return try self.item(at: try move(file, of: item, into: destination), reaction: destination)
        }
    }

    func move(_ file: URL, of item: Item, into destination: Reaction, named fileName: String? = nil) throws -> URL {
        if !StoreCodec.hasRecordAttribute(on: file) {
            let linkURL: URL? = if case .link(let url) = item.payload { url } else { nil }
            let record = StoreCodec.Record(
                version: StoreCodec.recordVersion,
                captureDate: item.captureDate.unixMilliseconds,
                provenance: item.provenance,
                linkURL: linkURL,
                itemUUID: UUID()
            )
            try? ExtendedAttribute.set(StoreCodec.recordAttributeName, to: StoreCodec.encoder.encode(record), on: file)
        }
        let name = (fileName ?? file.lastPathComponent) as NSString
        return try UniqueNameAllocator.place(
            file,
            in: reactions.folder(of: destination),
            stem: name.deletingPathExtension,
            fileExtension: name.pathExtension,
            coordinate: FileAvailability.isUbiquitous(rootDirectory)
        )
    }

    @discardableResult
    func copy(_ item: Item, to reactionIdentifier: ReactionID) throws -> Item {
        try lock.ensureNotBeingMoved()
        let file = try validatedFileURL(of: item, requireExisting: false)
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: file.path(percentEncoded: false)) else { throw StoreError.fileNotFound(file) }
        return try lock.withStagingDirectory { staging in
            let copied = staging.appending(path: file.lastPathComponent)
            // Copy-on-write storage sharing is restricted to roots whose capabilities permit it.
            try VerifiedPath.copyEntry(
                file,
                to: copied,
                sharingStorage: rootAuthorization.capabilities(for: item.id).allowsStorageSharing
            )
            let linkURL: URL? = if case .link(let url) = item.payload { url } else { nil }
            let record = StoreCodec.Record(
                version: StoreCodec.recordVersion,
                captureDate: item.captureDate.unixMilliseconds,
                provenance: item.provenance,
                linkURL: linkURL,
                itemUUID: UUID()
            )
            try StoreCodec.writeMetadata(record: record, on: copied, allowLackOfRoom: false)
            let name = file.lastPathComponent as NSString
            return try lock.withLock {
                let current = try reactions.currentReaction(reactionIdentifier, among: reactions.reactions())
                let placed = try UniqueNameAllocator.place(
                    copied,
                    in: reactions.folder(of: current),
                    stem: name.deletingPathExtension,
                    fileExtension: name.pathExtension,
                    coordinate: FileAvailability.isUbiquitous(rootDirectory)
                )
                return try self.item(at: placed, reaction: current)
            }
        }
    }

    @discardableResult
    func remove(_ item: Item) throws -> URL? {
        try rootAuthorization.requireDestructiveMutation(for: item.id, operation: "trash items")
        return try lock.withLock { try moveToTrash(validatedFileURL(of: item)) }
    }

    @discardableResult
    func restore(_ item: Item, from trashed: URL) throws -> Item {
        try rootAuthorization.requireWrite(for: item.id, operation: "restore items")
        return try lock.withLock {
            let reaction = try reactions.currentReaction(item.reactionIdentifier, among: reactions.reactions())
            guard FileManager.default.fileExists(atPath: trashed.path(percentEncoded: false)) else {
                throw StoreError.fileNotFound(trashed)
            }
            guard let locator = ItemLocator(itemID: item.id), !locator.isMounted else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            let placed: URL
            if locator.relativeComponents.count > 1 {
                var targetDir = reactions.folder(of: reaction)
                for component in locator.relativeComponents.dropLast() {
                    targetDir = targetDir.appending(path: component, directoryHint: .isDirectory)
                    try VerifiedPath.ensureDirectory(targetDir, create: true)
                }
                let name = locator.fileName as NSString
                placed = try UniqueNameAllocator.place(
                    trashed,
                    in: targetDir,
                    stem: name.deletingPathExtension,
                    fileExtension: name.pathExtension,
                    coordinate: FileAvailability.isUbiquitous(rootDirectory)
                )
            } else {
                placed = try move(trashed, of: item, into: reaction, named: locator.fileName)
            }
            Trash.discardRecord(of: trashed)
            return try self.item(at: placed, reaction: reaction)
        }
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

    static func padded(_ value: Int, width: Int) -> String {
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
        let neutralized = string
            .replacingOccurrences(of: "[UNTRUSTED EXTRACTED WEB CONTENT", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "[/UNTRUSTED EXTRACTED WEB CONTENT", with: "", options: .caseInsensitive)
        return PortableFileName.safe(neutralized, maximumLength: maximumTitleLength)
    }
}
