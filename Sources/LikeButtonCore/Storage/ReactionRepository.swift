// SPDX-License-Identifier: MIT

import Foundation

/// Manages reaction folders, `.reaction.json` records, `.reaction-order`, and `.reaction.png` artwork.
package struct ReactionRepository: Sendable {
    static let reactionRecordFileName = ".reaction.json"
    static let reactionDisplayFileName = ".reaction-display.json"
    static let reactionOrderFileName = ".reaction-order"
    static let reactionImageFileName = ".reaction.png"
    static let reactionRecordVersion = 1
    static let reactionDisplayRecordVersion = 1

    enum ReactionRecordStatus {
        case loaded(StoreCodec.ReactionRecord)
        case missing
        case unavailable
        case damaged
    }

    enum ReactionDisplayStatus {
        case loaded(StoreCodec.ReactionDisplayRecord)
        case missing
        case unavailable
        case damaged
    }

    let rootDirectory: URL
    let lock: StoreLock
    let moveToTrash: @Sendable (URL) throws -> URL?
    let isFileDataless: @Sendable (URL) -> Bool

    var reactionOrderFile: URL { rootDirectory.appending(path: Self.reactionOrderFileName) }

    init(
        rootDirectory: URL,
        lock: StoreLock,
        moveToTrash: @escaping @Sendable (URL) throws -> URL?,
        isFileDataless: @escaping @Sendable (URL) -> Bool = FileAvailability.isDataless
    ) {
        self.rootDirectory = rootDirectory
        self.lock = lock
        self.moveToTrash = moveToTrash
        self.isFileDataless = isFileDataless
    }

    func folder(of reaction: Reaction) -> URL {
        (try? checkedFolder(of: reaction)) ?? lock.storeLockFile.appending(path: "invalid-reaction")
    }

    /// `reaction`'s folder, which may not be there yet; throws why it is no folder to read or
    /// write in when it is there and is not: a name no folder may have, a link, or a folder
    /// the application may not enter.
    func checkedFolder(of reaction: Reaction) throws -> URL {
        guard VerifiedPath.isComponent(reaction.folderName), !reaction.folderName.hasPrefix(".") else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let folder = rootDirectory.appending(path: reaction.folderName, directoryHint: .isDirectory)
        do {
            try VerifiedPath.ensureDirectory(folder)
        } catch let error as POSIXError where error.code == .ENOENT {
            return folder
        } catch {
            #if os(Windows)
            if !FileManager.default.fileExists(atPath: folder.nativePath) { return folder }
            #endif
            throw error
        }
        return folder
    }

    func imageFile(of reaction: Reaction) -> URL {
        let file = folder(of: reaction).appending(path: Self.reactionImageFileName)
        if let attributes = try? FileManager.default.attributesOfItem(atPath: file.nativePath),
           attributes[.type] as? FileAttributeType != .typeRegular {
            return lock.storeLockFile.appending(path: "invalid-image")
        }
        return file
    }

    func reactionRecordFile(in folder: URL) -> URL {
        folder.appending(path: Self.reactionRecordFileName)
    }

    func reactionDisplayFile(in folder: URL) -> URL {
        folder.appending(path: Self.reactionDisplayFileName)
    }

    func loadDisplayRecord(of folder: URL) -> ReactionDisplayStatus {
        let file = reactionDisplayFile(in: folder)
        switch StoreMetadataRead<StoreCodec.ReactionDisplayRecord>.read(file, isDataless: isFileDataless, decode: { data in
            guard let record = try? StoreCodec.decoder.decode(StoreCodec.ReactionDisplayRecord.self, from: data) else {
                return .damaged
            }
            return .loaded(record)
        }) {
        case .loaded(let record): return .loaded(record)
        case .confirmedAbsent: return .missing
        case .unavailable, .unsupported: return .unavailable
        case .damaged: return .damaged
        }
    }

    /// Fails closed whenever a folder's `.reaction-display.json` protection state cannot be read:
    /// cloud-evicted display records trigger download and throw `StoreError.notDownloaded`, and
    /// damaged display records refuse destructive mutations rather than defaulting unprotected.
    func verifyDisplayRecordForMutation(of folder: URL) throws -> StoreCodec.ReactionDisplayRecord? {
        switch loadDisplayRecord(of: folder) {
        case .loaded(let record):
            return record
        case .missing:
            return nil
        case .unavailable:
            let file = reactionDisplayFile(in: folder)
            FileAvailability.requestDownloadIfUbiquitous(file)
            throw StoreError.notDownloaded(file)
        case .damaged:
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: reactionDisplayFile(in: folder)])
        }
    }

    func loadReactionRecord(of folder: URL) -> ReactionRecordStatus {
        let file = reactionRecordFile(in: folder)
        switch StoreMetadataRead<StoreCodec.ReactionRecord>.read(file, isDataless: isFileDataless, decode: { data in
            guard let record = try? StoreCodec.decoder.decode(StoreCodec.ReactionRecord.self, from: data),
                  !record.id.isEmpty else { return StoreMetadataRead.damaged }
            return .loaded(record)
        }) {
        case .loaded(let record): return .loaded(record)
        case .confirmedAbsent: return .missing
        case .unavailable, .unsupported: return .unavailable
        case .damaged: return .damaged
        }
    }

    func reactionRecord(of folder: URL) -> StoreCodec.ReactionRecord? {
        guard case .loaded(let record) = loadReactionRecord(of: folder) else { return nil }
        return record
    }

    func reactionFolders() -> [URL] {
        reactionFoldersWithDisplay().map(\.folder)
    }

    private func reactionFoldersWithDisplay() -> [(folder: URL, display: ReactionDisplayStatus)] {
        FileManager.default.visibleDirectoryEntries(of: rootDirectory)
            .filter { !$0.url.lastPathComponent.hasPrefix(".") && $0.isDirectory && !$0.isPackage }
            .map(\.url)
            .compactMap { folder -> (folder: URL, display: ReactionDisplayStatus)? in
                let display = loadDisplayRecord(of: folder)
                if case .loaded(let record) = display, record.detached == true {
                    return nil
                }
                return (folder, display)
            }
            .sorted { Self.isOrderedBefore($0.folder.lastPathComponent, $1.folder.lastPathComponent) }
    }

    static func isOrderedBefore(_ one: String, _ other: String) -> Bool {
        let byForm = PortableFileName.composed(one).compare(PortableFileName.composed(other), options: [.literal])
        if byForm != .orderedSame { return byForm == .orderedAscending }
        return Array(one.unicodeScalars).lexicographicallyPrecedes(Array(other.unicodeScalars)) { $0.value < $1.value }
    }

    func reactions() -> [Reaction] {
        reactionsWithRecordStatus().reactions
    }

    private func reactionsWithRecordStatus() -> (reactions: [Reaction], needsRecordWrite: Bool) {
        let folders = reactionFoldersWithDisplay()
        var used = Set<ReactionID>()
        var needsRecordWrite = false
        var records: [StoreCodec.ReactionRecord?] = []
        records.reserveCapacity(folders.count)
        for entry in folders {
            switch loadReactionRecord(of: entry.folder) {
            case .loaded(let record):
                if used.contains(record.id) {
                    needsRecordWrite = true
                    records.append(nil)
                } else {
                    used.insert(record.id)
                    records.append(record)
                }
            case .missing, .damaged:
                needsRecordWrite = true
                records.append(nil)
            case .unavailable:
                records.append(nil)
            }
        }
        var reactions: [Reaction] = []
        reactions.reserveCapacity(folders.count)
        for (entry, record) in zip(folders, records) {
            let name = entry.folder.lastPathComponent
            let (emoji, title) = Reaction.parse(folderName: name)
            let identifier = record?.id ?? UniqueNameAllocator.reactionIdentifier(title: title, used: &used)
            let isDetachOnly: Bool
            let isArchiveOnly: Bool
            let writeLayout: BucketWriteLayout
            let readsRecursively: Bool
            let namingPreset: BucketNamingPreset
            switch entry.display {
            case .loaded(let display):
                isDetachOnly = display.detachOnly == true
                isArchiveOnly = display.archiveOnly == true
                writeLayout = display.writeLayout ?? .flat
                readsRecursively = (display.readsRecursively == true) || writeLayout.requiresRecursiveRead
                namingPreset = display.namingPreset ?? .standard
            case .missing:
                isDetachOnly = false
                isArchiveOnly = false
                writeLayout = .flat
                readsRecursively = false
                namingPreset = .standard
            case .unavailable, .damaged:
                // Fail closed: an unreadable or cloud-evicted display record never drops protection.
                isDetachOnly = true
                isArchiveOnly = false
                writeLayout = .flat
                readsRecursively = false
                namingPreset = .standard
            }
            reactions.append(Reaction(
                id: identifier,
                emoji: emoji,
                title: title,
                icon: record?.icon ?? ReactionIcon.suggestion(emoji: emoji, title: title),
                hasImage: (try? FileManager.default.attributesOfItem(atPath: entry.folder.appending(path: Self.reactionImageFileName).nativePath)[.type] as? FileAttributeType) == .typeRegular,
                folderName: name,
                externalIdentifier: record?.external,
                isDetachOnly: isDetachOnly,
                isArchiveOnly: isArchiveOnly,
                writeLayout: writeLayout,
                readsRecursively: readsRecursively,
                namingPreset: namingPreset
            ))
        }
        return (Self.ordered(reactions, by: reactionOrder()), needsRecordWrite)
    }

    func reactionOrder() -> [ReactionID] {
        loadReactionOrder().value ?? []
    }

    private func loadReactionOrder() -> StoreMetadataRead<[ReactionID]> {
        StoreMetadataRead.read(reactionOrderFile, isDataless: isFileDataless) { data in
            guard let text = String(data: data, encoding: .utf8),
                  !text.unicodeScalars.contains(where: {
                      CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\r" && $0 != "\t"
                  })
            else { return .damaged }
            let identifiers = text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard identifiers.allSatisfy({ VerifiedPath.isComponent($0) }) else { return .damaged }
            return .loaded(identifiers.map(ReactionID.init(rawValue:)))
        }
    }

    private func verifyReactionOrderForMutation() throws {
        _ = try loadReactionOrder().valueForMutation(at: reactionOrderFile)
    }

    /// For a change that writes every reaction's identifier, as the order of reactions does:
    /// the order and every reaction's record must be here.
    func verifyReactionSetForMutation() throws {
        try verifyReactionOrderForMutation()
        try verifyRecordsForMutation()
    }

    /// For a change that writes reactions' identifiers or tells them by their site: every
    /// reaction's record must be here. A reaction whose record is in the cloud is shown with
    /// an identifier made from its folder's title and no site, which is a guess; writing it
    /// would lose the reaction's own identifier and its link to a site, and a reaction for a
    /// site made beside it would be a second one. So the record is asked for and the change
    /// refused until it is here.
    func verifyRecordsForMutation() throws {
        let inTheCloud = reactionFolders().map(reactionRecordFile(in:)).filter { file in
            guard case .unavailable = loadReactionRecord(of: file.deletingLastPathComponent()) else { return false }
            return true
        }
        guard let first = inTheCloud.first else { return }
        inTheCloud.forEach(FileAvailability.requestDownloadIfUbiquitous)
        throw StoreError.notDownloaded(first)
    }

    /// For a change that writes the record in `folder`: that record must be here.
    func verifyRecordForMutation(of folder: URL) throws {
        guard case .unavailable = loadReactionRecord(of: folder) else { return }
        let file = reactionRecordFile(in: folder)
        FileAvailability.requestDownloadIfUbiquitous(file)
        throw StoreError.notDownloaded(file)
    }

    static func ordered(_ reactions: [Reaction], by order: [ReactionID]) -> [Reaction] {
        let position = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return reactions.enumerated().sorted { left, right in
            let leftPosition = position[left.element.id] ?? Int.max
            let rightPosition = position[right.element.id] ?? Int.max
            return leftPosition != rightPosition ? leftPosition < rightPosition : left.offset < right.offset
        }.map(\.element)
    }

    func writeRecord(of reaction: Reaction) throws {
        try writeRecord(of: reaction, in: folder(of: reaction))
    }

    func writeRecord(of reaction: Reaction, in folder: URL) throws {
        let record = StoreCodec.ReactionRecord(
            version: Self.reactionRecordVersion,
            id: reaction.id,
            icon: reaction.icon,
            external: reaction.externalIdentifier
        )
        try FileCoordination.write(
            try StoreCodec.encoder.encode(record),
            to: reactionRecordFile(in: folder),
            coordinate: FileAvailability.isUbiquitous(rootDirectory)
        )
    }

    func writeReactionOrder(_ identifiers: [ReactionID]) throws {
        try FileCoordination.write(
            Data(identifiers.map { "\($0.rawValue)\n" }.joined().utf8),
            to: reactionOrderFile,
            coordinate: FileAvailability.isUbiquitous(rootDirectory)
        )
    }

    @discardableResult
    func prepareReactions() throws -> [Reaction] {
        if let reactions = reactionsIfPrepared() { return reactions }
        try lock.ensureNotBeingMoved()
        try VerifiedPath.ensureDirectory(rootDirectory, create: true)
        return try lock.withLock {
            try reactionsIfPrepared() ?? makeReactionsReady()
        }
    }

    func reactionsIfPrepared() -> [Reaction]? {
        let orderPresent = FileManager.default.fileExists(atPath: reactionOrderFile.path(percentEncoded: false))
            || FileAvailability.hasCloudPlaceholder(for: reactionOrderFile)
        guard orderPresent else { return nil }
        let (reactions, needsRecordWrite) = reactionsWithRecordStatus()
        guard !reactions.isEmpty, !needsRecordWrite else { return nil }
        return reactions
    }

    func makeReactionsReady() throws -> [Reaction] {
        let folders = reactionFolders()
        let order = loadReactionOrder()
        if folders.isEmpty {
            _ = try order.valueForMutation(at: reactionOrderFile)
            for reaction in Reaction.standard {
                try VerifiedPath.ensureDirectory(folder(of: reaction), create: true)
                try writeRecord(of: reaction)
            }
            try writeReactionOrder(Reaction.standard.map(\.id))
        }
        var reactions = reactions()
        var someInTheCloud = false
        for reaction in reactions {
            let folder = folder(of: reaction)
            switch loadReactionRecord(of: folder) {
            case .unavailable:
                someInTheCloud = true
            case .loaded(let existing) where existing.id == reaction.id:
                continue
            case .missing, .damaged, .loaded:
                try writeRecord(of: reaction)
            }
        }
        // The order lists every reaction's identifier, and one whose record is in the cloud
        // has only a guessed one; the order is written once that record is here.
        if case .confirmedAbsent = order, !folders.isEmpty, !someInTheCloud {
            let standard = Reaction.standard.map(\.id).filter { identifier in reactions.contains { $0.id == identifier } }
            try writeReactionOrder(standard + reactions.map(\.id).filter { !standard.contains($0) })
            reactions = self.reactions()
        }
        return reactions
    }

    static func renameFolder(_ folder: URL, to name: String) throws {
        let fileManager = FileManager.default
        guard VerifiedPath.isComponent(name) else { throw CocoaError(.fileWriteInvalidFileName) }
        let destination = folder.deletingLastPathComponent().appending(path: name, directoryHint: .isDirectory)
        do {
            try fileManager.renameWithoutReplacing(folder, to: destination)
        } catch let error as POSIXError where error.code == .EEXIST {
            guard fileManager.isSameFile(folder, destination) else { throw StoreError.nameTaken(name) }
            try fileManager.moveItem(at: folder, to: destination)
        }
    }

    func currentReaction(_ identifier: ReactionID, among reactions: [Reaction]) throws -> Reaction {
        guard let reaction = reactions.first(where: { $0.id == identifier }) else { throw StoreError.unknownReaction(identifier) }
        return reaction
    }

    @discardableResult
    func addReaction(
        emoji: String?, title: String, icon: ReactionIcon, archiveOnly: Bool = false
    ) throws -> Reaction {
        try lock.ensureNotBeingMoved()
        return try lock.withLock {
            try verifyReactionSetForMutation()
            let current = reactions()
            if let problem = ReactionProblem.of(emoji: emoji, title: title, among: current, archiveOnly: archiveOnly) {
                throw problem
            }
            var used = Set(current.map(\.id))
            let trimmed = title.trimmingCharacters(in: .whitespaces)
            let reaction = Reaction(
                id: UniqueNameAllocator.addedReactionIdentifier(used: &used),
                emoji: emoji,
                title: trimmed,
                icon: icon,
                isArchiveOnly: archiveOnly
            )
            let createdFolder = folder(of: reaction)
            do {
                try VerifiedPath.createDirectory(createdFolder)
            } catch CocoaError.fileWriteFileExists {
                throw StoreError.nameTaken(reaction.folderName)
            }
            do {
                try writeRecord(of: reaction)
                if archiveOnly {
                    let display = StoreCodec.ReactionDisplayRecord(
                        version: Self.reactionDisplayRecordVersion,
                        archiveOnly: true
                    )
                    try FileCoordination.write(
                        try StoreCodec.encoder.encode(display),
                        to: reactionDisplayFile(in: createdFolder),
                        coordinate: FileAvailability.isUbiquitous(rootDirectory)
                    )
                }
                try writeReactionOrder(current.map(\.id) + [reaction.id])
            } catch {
                try? FileManager.default.removeItem(at: createdFolder)
                throw error
            }
            return reaction
        }
    }

    @discardableResult
    func updateReaction(_ edited: Reaction) throws -> Reaction {
        try lock.ensureNotBeingMoved()
        return try lock.withLock {
            let current = reactions()
            let existing = try currentReaction(edited.id, among: current)
            try verifyRecordForMutation(of: folder(of: existing))
            if let problem = ReactionProblem.of(
                emoji: edited.emoji, title: edited.title, among: current, excluding: edited.id,
                archiveOnly: existing.isArchiveOnly
            ) {
                throw problem
            }
            let title = edited.title.trimmingCharacters(in: .whitespaces)
            var updated = Reaction(
                id: existing.id, emoji: edited.emoji, title: title, icon: edited.icon,
                hasImage: existing.hasImage, folderName: existing.folderName, externalIdentifier: existing.externalIdentifier,
                isDetachOnly: existing.isDetachOnly, isArchiveOnly: existing.isArchiveOnly,
                writeLayout: existing.writeLayout, readsRecursively: existing.readsRecursively,
                namingPreset: existing.namingPreset
            )
            let name = Reaction.folderName(emoji: edited.emoji, title: title)
            if name != existing.folderName {
                try Self.renameFolder(folder(of: existing), to: name)
                updated.folderName = name
            }
            try writeRecord(of: updated)
            return updated
        }
    }

    func setImage(_ data: Data?, of identifier: ReactionID) throws {
        try lock.ensureNotBeingMoved()
        try lock.withLock {
            let reaction = try currentReaction(identifier, among: reactions())
            let file = imageFile(of: reaction)
            if let data {
                try FileCoordination.write(data, to: file, coordinate: FileAvailability.isUbiquitous(rootDirectory))
            } else if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: file)
            }
        }
    }

    func reorderReactions(_ identifiers: [ReactionID]) throws {
        try lock.ensureNotBeingMoved()
        try lock.withLock {
            try verifyReactionSetForMutation()
            let current = reactions().map(\.id)
            let listed = identifiers.filter(current.contains)
            try writeReactionOrder(listed + current.filter { !listed.contains($0) })
        }
    }

    func setDetachOnly(_ detachOnly: Bool, of identifier: ReactionID) throws {
        try lock.ensureNotBeingMoved()
        try lock.withLock {
            let reaction = try currentReaction(identifier, among: reactions())
            let folder = folder(of: reaction)
            try verifyRecordForMutation(of: folder)
            var record = try verifyDisplayRecordForMutation(of: folder)
                ?? StoreCodec.ReactionDisplayRecord(version: Self.reactionDisplayRecordVersion)
            record.detachOnly = detachOnly ? true : nil
            try writeOrRemoveDisplayRecord(record, in: folder)
        }
    }

    func setArchiveOnly(_ archiveOnly: Bool, of identifier: ReactionID) throws {
        try lock.ensureNotBeingMoved()
        try lock.withLock {
            let current = reactions()
            let reaction = try currentReaction(identifier, among: current)
            guard !reaction.isExternal else { return }
            if archiveOnly {
                if reaction.isPinnedToButton, current.filter(\.isPinnedToButton).count <= 1 {
                    throw StoreError.lastReaction
                }
            } else if reaction.isArchiveOnly, current.filter(\.isPinnedToButton).count >= Reaction.maximumCount {
                throw ReactionProblem.tooMany
            }
            let folder = folder(of: reaction)
            try verifyRecordForMutation(of: folder)
            var record = try verifyDisplayRecordForMutation(of: folder)
                ?? StoreCodec.ReactionDisplayRecord(version: Self.reactionDisplayRecordVersion)
            record.archiveOnly = archiveOnly ? true : nil
            try writeOrRemoveDisplayRecord(record, in: folder)
        }
    }

    func setWriteLayout(_ layout: BucketWriteLayout, of identifier: ReactionID) throws {
        try lock.ensureNotBeingMoved()
        try lock.withLock {
            let reaction = try currentReaction(identifier, among: reactions())
            let folder = folder(of: reaction)
            try verifyRecordForMutation(of: folder)
            var record = try verifyDisplayRecordForMutation(of: folder)
                ?? StoreCodec.ReactionDisplayRecord(version: Self.reactionDisplayRecordVersion)
            if layout == .flat {
                record.writeLayout = nil
                // Preserve recursive reading whenever nested non-package subdirectories already exist
                // inside this folder so switching back to Flat never hides previously nested saves.
                let hasNestedSubdirectories = Self.folderContainsNestedSubdirectories(folder)
                record.readsRecursively = hasNestedSubdirectories ? true : nil
            } else {
                record.writeLayout = layout
                record.readsRecursively = true
            }
            try writeOrRemoveDisplayRecord(record, in: folder)
        }
    }

    private static func folderContainsNestedSubdirectories(_ folder: URL) -> Bool {
        let entries = FileManager.default.visibleDirectoryEntries(of: folder)
        return entries.contains { !$0.url.lastPathComponent.hasPrefix(".") && $0.isDirectory && !$0.isPackage }
    }

    func setNamingPreset(_ preset: BucketNamingPreset, of identifier: ReactionID) throws {
        try lock.ensureNotBeingMoved()
        try lock.withLock {
            let reaction = try currentReaction(identifier, among: reactions())
            let folder = folder(of: reaction)
            try verifyRecordForMutation(of: folder)
            var record = try verifyDisplayRecordForMutation(of: folder)
                ?? StoreCodec.ReactionDisplayRecord(version: Self.reactionDisplayRecordVersion)
            record.namingPreset = preset == .standard ? nil : preset
            try writeOrRemoveDisplayRecord(record, in: folder)
        }
    }

    private func writeOrRemoveDisplayRecord(_ record: StoreCodec.ReactionDisplayRecord, in folder: URL) throws {
        let file = reactionDisplayFile(in: folder)
        if record.detachOnly == nil
            && record.detached == nil
            && record.archiveOnly == nil
            && record.writeLayout == nil
            && record.readsRecursively == nil
            && record.namingPreset == nil
            && record.unknownFields.isEmpty
        {
            if FileManager.default.fileExists(atPath: file.nativePath) {
                try FileManager.default.removeItem(at: file)
            }
        } else {
            try FileCoordination.write(
                try StoreCodec.encoder.encode(record),
                to: file,
                coordinate: FileAvailability.isUbiquitous(rootDirectory)
            )
        }
    }

    func removeReaction(
        _ identifier: ReactionID,
        movingItemsTo destination: ReactionID? = nil,
        isPhysicallyEmpty: ((Reaction) throws -> Bool)? = nil,
        relocateItems: (_ from: Reaction, _ to: Reaction) throws -> Void
    ) throws {
        try lock.ensureNotBeingMoved()
        try lock.withLock {
            try verifyReactionSetForMutation()
            let current = reactions()
            let reaction = try currentReaction(identifier, among: current)
            guard reaction.isExternal || reaction.isArchiveOnly || current.filter(\.isPinnedToButton).count > 1 else {
                throw StoreError.lastReaction
            }
            let targetFolder = folder(of: reaction)
            let existingDisplay = try verifyDisplayRecordForMutation(of: targetFolder)
            let isDetachOnly = reaction.isDetachOnly || existingDisplay?.detachOnly == true
            if isDetachOnly {
                guard destination == nil else {
                    throw CocoaError(.fileWriteNoPermission, userInfo: [NSURLErrorKey: targetFolder])
                }
                for file in [reactionRecordFile(in: targetFolder), imageFile(of: reaction)] {
                    if FileManager.default.fileExists(atPath: file.nativePath) {
                        try FileManager.default.removeItem(at: file)
                    }
                }
                var detachedRecord = existingDisplay
                    ?? StoreCodec.ReactionDisplayRecord(version: Self.reactionDisplayRecordVersion)
                detachedRecord.detachOnly = true
                detachedRecord.detached = true
                try FileCoordination.write(
                    try StoreCodec.encoder.encode(detachedRecord),
                    to: reactionDisplayFile(in: targetFolder),
                    coordinate: FileAvailability.isUbiquitous(rootDirectory)
                )
            } else {
                if let destination {
                    guard destination != identifier else { throw StoreError.unknownReaction(destination) }
                    let target = try currentReaction(destination, among: current)
                    try relocateItems(reaction, target)
                    if let isPhysicallyEmpty {
                        guard try isPhysicallyEmpty(reaction) else {
                            throw StoreError.nonEmptyAfterRelocation(reaction.folderName)
                        }
                    }
                }
                _ = try moveToTrash(targetFolder)
            }
            try writeReactionOrder(current.map(\.id).filter { $0 != identifier })
        }
    }

    func apply(
        _ set: ReactionSet,
        itemCount: (Reaction) throws -> Int,
        isPhysicallyEmpty: (Reaction) throws -> Bool = { _ in true }
    ) throws -> ReactionSetChange {
        try lock.ensureNotBeingMoved()
        try VerifiedPath.ensureDirectory(rootDirectory, create: true)
        return try lock.withLock {
            try verifyReactionSetForMutation()
            let current = try prepareReactions()
            let change = ReactionSetChange(applying: set, to: current, itemCount: { reaction in
                guard let count = try? itemCount(reaction) else { return nil }
                if count == 0 {
                    // Visible count of 0 does not prove physical emptiness (e.g. hidden dotfiles).
                    guard (try? isPhysicallyEmpty(reaction)) == true else { return nil }
                }
                return count
            })
            guard !change.isEmpty else { return change }
            for entry in change.added {
                do {
                    try VerifiedPath.createDirectory(folder(of: entry.reaction))
                } catch CocoaError.fileWriteFileExists {
                    throw StoreError.nameTaken(entry.reaction.folderName)
                }
                try writeRecord(of: entry.reaction)
            }
            for reaction in change.removed {
                let targetFolder = folder(of: reaction)
                let display = try verifyDisplayRecordForMutation(of: targetFolder)
                guard display?.detachOnly != true, (try? isPhysicallyEmpty(reaction)) == true else { continue }
                _ = try moveToTrash(targetFolder)
            }
            try reorderReactions(change.order)
            return change
        }
    }
}
