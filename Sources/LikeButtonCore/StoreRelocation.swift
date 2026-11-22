import Foundation

/// What a folder holds, as a place to keep the store in.
public enum StoreFolderContents: Equatable, Sendable {
    /// Nothing that is not hidden: a store can be made in it, or moved into it.
    case empty
    /// A store: its order of reactions, or a folder holding a reaction's record.
    case store
    /// Other files or folders, every one of which the store would read as an item or a
    /// reaction, so a store is not made in it.
    case other

    /// What `folder` holds.
    public static func of(_ folder: URL) -> StoreFolderContents {
        let fileManager = FileManager.default
        let entries = fileManager.visibleEntries(of: folder, properties: ItemStore.folderResourceKeys)
            .filter { !ItemStore.isHidden($0) }
        let store = ItemStore(rootDirectory: folder)
        if fileManager.fileExists(atPath: store.reactionOrderFile.path(percentEncoded: false)) { return .store }
        if entries.isEmpty { return .empty }
        let holdsRecord = entries.contains { entry in
            fileManager.fileExists(
                atPath: entry.appending(path: ItemStore.reactionRecordFileName).path(percentEncoded: false)
            )
        }
        return holdsRecord ? .store : .other
    }
}

extension ItemStore {
    /// The entries of the root left behind when the store moves: a preparation lock and
    /// the staging of saves are a process's own, and the Finder's record of a window is
    /// the folder's.
    static let entriesNotMoved: Set<String> = [preparationLockName, incomingDirectoryName, ".DS_Store"]

    /// Moves everything the store holds into `destination`, which must hold nothing
    /// that is not hidden, and removes the store's folder once nothing is left in it.
    ///
    /// Either everything is moved or nothing is. On one volume each entry is renamed,
    /// and those renamed are put back if one cannot be. Onto another volume every
    /// entry is copied first, with the attributes that record where its items came
    /// from, and the originals are removed only once every copy is made; a copy that
    /// fails removes those made.
    ///
    /// - Parameter isOnSameVolume: whether `destination` is on the store's volume;
    ///   nil to ask the file system, which, where it cannot say, is taken as no.
    public func move(to destination: URL, isOnSameVolume: Bool? = nil) throws {
        guard StoreFolderContents.of(destination) == .empty else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: destination])
        }
        try moveEntries(to: destination, isOnSameVolume: isOnSameVolume ?? Self.isOnSameVolume(rootDirectory, destination))
        removeRootIfLeftEmpty()
    }

    /// Moves every entry of the root into `destination`, all or none (see `move(to:)`).
    func moveEntries(to destination: URL, isOnSameVolume sameVolume: Bool) throws {
        let fileManager = FileManager.default
        let entries = ((try? fileManager.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil)) ?? [])
            .filter { !Self.entriesNotMoved.contains($0.lastPathComponent) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        if sameVolume {
            var moved: [(from: URL, to: URL)] = []
            do {
                for entry in entries {
                    let target = destination.appending(path: entry.lastPathComponent)
                    try fileManager.moveItem(at: entry, to: target)
                    moved.append((entry, target))
                }
            } catch {
                for (from, to) in moved.reversed() { try? fileManager.moveItem(at: to, to: from) }
                throw error
            }
        } else {
            var copied: [URL] = []
            do {
                for entry in entries {
                    let target = destination.appending(path: entry.lastPathComponent)
                    // Outside Apple's platforms a copy onto a folder there merges into it.
                    guard !fileManager.fileExists(atPath: target.path(percentEncoded: false)) else {
                        throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: target])
                    }
                    try fileManager.copyItem(at: entry, to: target)
                    copied.append(target)
                    try Self.copyRecords(from: entry, to: target)
                }
            } catch {
                for copy in copied { try? fileManager.removeItem(at: copy) }
                throw error
            }
            for entry in entries { try? fileManager.removeItem(at: entry) }
        }
    }

    /// The attributes a copy must carry: the record of each item and where it came from.
    static var carriedAttributeNames: [String] { [recordAttributeName] + WhereFrom.attributeNames }

    /// Copies the attributes of `source`, and of everything in it, onto its copy.
    /// Apple's platforms copy every attribute with the file; elsewhere the copy keeps
    /// none of them, so those the store reads are set again on it.
    static func copyRecords(from source: URL, to copy: URL) throws {
        #if !canImport(Darwin)
        var pairs = [(source, copy)]
        if let enumerator = FileManager.default.enumerator(atPath: source.path(percentEncoded: false)) {
            while let relative = enumerator.nextObject() as? String {
                pairs.append((source.appending(path: relative), copy.appending(path: relative)))
            }
        }
        for (from, to) in pairs {
            for name in carriedAttributeNames {
                guard let value = ExtendedAttribute.value(name, of: from) else { continue }
                try ExtendedAttribute.set(name, to: value, on: to)
            }
        }
        #endif
    }

    /// Removes the store's folder when nothing but what the move leaves behind is in it,
    /// and that only once no save is being staged.
    func removeRootIfLeftEmpty() {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: rootDirectory.appending(path: ".DS_Store"))
        let incoming = (try? fileManager.contentsOfDirectory(atPath: incomingDirectory.path(percentEncoded: false))) ?? []
        if incoming.isEmpty { try? fileManager.removeItem(at: incomingDirectory) }
        let left = (try? fileManager.contentsOfDirectory(atPath: rootDirectory.path(percentEncoded: false))) ?? ["?"]
        if left.isEmpty { try? fileManager.removeItem(at: rootDirectory) }
    }

    /// Whether two folders are on one volume, as far as the file system says.
    static func isOnSameVolume(_ one: URL, _ other: URL) -> Bool {
        #if canImport(Darwin)
        let keys: Set<URLResourceKey> = [.volumeIdentifierKey]
        guard let first = try? one.resourceValues(forKeys: keys).volumeIdentifier,
              let second = try? other.resourceValues(forKeys: keys).volumeIdentifier
        else { return false }
        return first.isEqual(second)
        #else
        guard let first = (try? FileManager.default.attributesOfItem(atPath: one.path(percentEncoded: false)))?[.systemNumber],
              let second = (try? FileManager.default.attributesOfItem(atPath: other.path(percentEncoded: false)))?[.systemNumber]
        else { return false }
        return "\(first)" == "\(second)"
        #endif
    }
}
