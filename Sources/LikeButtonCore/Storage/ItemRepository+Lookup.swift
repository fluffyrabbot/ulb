// SPDX-License-Identifier: MIT

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

extension ItemRepository {
    static func isHiddenItem(_ file: URL) -> Bool {
        let name = file.lastPathComponent
        return name.hasPrefix(".") || !VerifiedPath.isComponent(name)
    }

    func item(at file: URL, reaction: Reaction) throws -> Item {
        let metadata = try PlatformFileMetadata.of(file, isFileDataless: isFileDataless)
        return try itemEntry(at: file, metadata: metadata, reaction: reaction).item
    }

    /// The item of an identifier (`.primary` or `.mounted`), found via `ItemLocator` with
    /// exact parity against snapshot enumeration rules (projection scope, depth, package
    /// boundaries, volume identity, and isolated mounted-root I/O) without following symlinks.
    func item(id: ItemID) -> (item: Item, reaction: Reaction, fileSize: Int?)? {
        let composedID = PortableFileName.composed(id.rawValue)
        guard let locator = ItemLocator(itemID: ItemID(composedID)),
              let reaction = reactions.reactions().first(where: {
                  PortableFileName.composed($0.folderName) == PortableFileName.composed(locator.reactionFolder)
              })
        else { return nil }

        switch locator {
        case .primary(_, let relativeComponents) where relativeComponents.count == 1:
            if let directURL = try? locator.resolveURL(primaryRoot: rootDirectory, mountedRoot: { _ in nil }),
               let stat = SnapshotEntryCache.FileStat.of(directURL),
               !reaction.readsRecursively || !stat.isDirectory || Self.isPackageDirectory(directURL),
               let metadata = try? PlatformFileMetadata.of(directURL, isFileDataless: isFileDataless)
            {
                let finderTags = metadata.isDataless ? [] : FinderTagStore.readTagNames(of: directURL)
                let sidecar = Self.readDirectSidecar(
                    for: directURL,
                    in: directURL.deletingLastPathComponent(),
                    isDataless: metadata.isDataless
                )
                if let entry = try? itemEntry(
                    at: directURL,
                    relativeComponents: relativeComponents,
                    metadata: metadata,
                    reaction: reaction,
                    sidecar: sidecar,
                    finderTags: finderTags
                ),
                   PortableFileName.composed(entry.item.id.rawValue) == composedID
                {
                    return (entry.item, reaction, entry.fileSize)
                }
            }
            // Fallback for Unicode NFC/NFD composition differences on byte-exact filesystems.
            guard let listed = (try? listVisibleItems(of: reaction))?.first(where: {
                PortableFileName.composed($0.url.lastPathComponent) == PortableFileName.composed(relativeComponents[0])
            }),
                  !reaction.readsRecursively || !listed.metadata.isDirectory || Self.isPackageDirectory(listed.url),
                  let entry = try? itemEntry(
                      at: listed.url,
                      metadata: listed.metadata,
                      reaction: reaction,
                      sidecar: Self.readDirectSidecar(
                          for: listed.url,
                          in: listed.url.deletingLastPathComponent(),
                          isDataless: listed.metadata.isDataless
                      ),
                      finderTags: listed.metadata.isDataless ? [] : FinderTagStore.readTagNames(of: listed.url)
                  ),
                  PortableFileName.composed(entry.item.id.rawValue) == composedID
            else { return nil }
            return (entry.item, reaction, entry.fileSize)

        case .primary(_, let relativeComponents):
            guard reaction.readsRecursively,
                  relativeComponents.count - 1 <= DirectoryWalker.defaultMaxDepth,
                  let reactionFolder = try? reactions.checkedFolder(of: reaction),
                  !Self.hasPackageAncestor(relativeComponents: relativeComponents, inside: reactionFolder),
                  let url = try? locator.resolveURL(primaryRoot: rootDirectory, mountedRoot: { _ in nil }),
                  let stat = SnapshotEntryCache.FileStat.of(url),
                  !stat.isDirectory || Self.isPackageDirectory(url),
                  let metadata = try? PlatformFileMetadata.of(url, isFileDataless: isFileDataless)
            else { return nil }
            let finderTags = metadata.isDataless ? [] : FinderTagStore.readTagNames(of: url)
            let sidecar = Self.readDirectSidecar(
                for: url,
                in: url.deletingLastPathComponent(),
                isDataless: metadata.isDataless
            )
            guard let entry = try? itemEntry(
                at: url,
                relativeComponents: relativeComponents,
                metadata: metadata,
                reaction: reaction,
                sidecar: sidecar,
                finderTags: finderTags
            ),
                  PortableFileName.composed(entry.item.id.rawValue) == composedID
            else { return nil }
            return (entry.item, reaction, entry.fileSize)

        case .mounted(_, let bindingID, let relativeComponents):
            guard let binding = rootAuthorization.binding(for: bindingID),
                  let matchedProjection = Self.matchingProjection(
                      for: relativeComponents,
                      reactionID: reaction.id,
                      in: binding
                  )
            else { return nil }
            let ancestorStartIndex: Int
            switch matchedProjection.scope {
            case .entireTree, .topLevelFilesOnly:
                ancestorStartIndex = 0
            case .subdirectory(let prefix):
                ancestorStartIndex = prefix.count
            }
            return try? RootIOExecutor.shared.perform(for: binding.bindingID) {
                if let expectedVolume = binding.expectedVolumeIdentity,
                   let currentVolume = PhysicalVolumeIdentity.of(binding.rootDirectory),
                   currentVolume != expectedVolume
                {
                    return nil
                }
                let walkBase: URL
                let walkRelative: [String]
                if ancestorStartIndex > 0 {
                    var base = binding.rootDirectory
                    for component in relativeComponents.prefix(ancestorStartIndex) {
                        base = base.appending(path: component, directoryHint: .isDirectory)
                    }
                    walkBase = base
                    walkRelative = Array(relativeComponents.dropFirst(ancestorStartIndex))
                } else {
                    walkBase = binding.rootDirectory
                    walkRelative = relativeComponents
                }
                guard !Self.hasPackageAncestor(relativeComponents: walkRelative, inside: walkBase),
                      let url = try? locator.resolveURL(
                          primaryRoot: rootDirectory,
                          mountedRoot: { id in id == binding.bindingID ? binding.rootDirectory : nil }
                      ),
                      let stat = SnapshotEntryCache.FileStat.of(url),
                      !stat.isDirectory || Self.isPackageDirectory(url),
                      let metadata = try? PlatformFileMetadata.of(url, isFileDataless: isFileDataless)
                else { return nil }
                let finderTags = metadata.isDataless ? [] : FinderTagStore.readTagNames(of: url)
                let parentDir = url.deletingLastPathComponent()
                let siblingSidecar = Self.readDirectSidecar(for: url, in: parentDir, isDataless: metadata.isDataless)
                guard let built = try? mountedItemEntry(
                    at: url,
                    locator: locator,
                    metadata: metadata,
                    reaction: reaction,
                    sidecar: siblingSidecar,
                    finderTags: finderTags
                ),
                      PortableFileName.composed(built.item.id.rawValue) == composedID
                else { return nil }
                return (built.item, reaction, built.fileSize)
            }
        }
    }

    static func matchingProjection(
        for relativeComponents: [String],
        reactionID: ReactionID,
        in binding: MountedRootBinding
    ) -> LibraryProjection? {
        for projection in binding.projections where projection.reactionID == reactionID {
            switch projection.scope {
            case .entireTree:
                if relativeComponents.count - 1 <= binding.maxDepth {
                    return projection
                }
            case .topLevelFilesOnly:
                if relativeComponents.count == 1 {
                    return projection
                }
            case .subdirectory(let prefix):
                guard relativeComponents.count > prefix.count else { continue }
                let matchesPrefix = zip(prefix, relativeComponents).allSatisfy {
                    PortableFileName.composed($0) == PortableFileName.composed($1)
                }
                if matchesPrefix, (relativeComponents.count - prefix.count - 1) <= binding.maxDepth {
                    return projection
                }
            }
        }
        return nil
    }

    static func isPackageDirectory(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty, DirectoryWalker.defaultPackageExtensions.contains(ext) {
            return true
        }
        #if canImport(Darwin)
        if let values = try? url.resourceValues(forKeys: [.isPackageKey]), values.isPackage == true {
            return true
        }
        #endif
        return false
    }

    static func hasPackageAncestor(relativeComponents: [String], inside baseDirectory: URL) -> Bool {
        guard relativeComponents.count > 1 else { return false }
        var current = baseDirectory
        for component in relativeComponents.dropLast() {
            current = current.appending(path: component, directoryHint: .isDirectory)
            if isPackageDirectory(current) {
                return true
            }
        }
        return false
    }

    private static func readDirectSidecar(for file: URL, in directory: URL, isDataless: Bool) -> ItemSidecarOverlay? {
        guard !isDataless else { return nil }
        for candidateName in SidecarOverlayReader.candidateFileNames(for: file.lastPathComponent) {
            let candidateURL = directory.appending(path: candidateName, directoryHint: .notDirectory)
            guard let stat = SnapshotEntryCache.FileStat.of(candidateURL),
                  !stat.isDirectory, !stat.hasDatalessFlag,
                  stat.fingerprint.fileSize > 0,
                  stat.fingerprint.fileSize <= Int64(SidecarOverlayReader.maximumFileBytes),
                  let data = try? VerifiedPath.localData(candidateURL, limit: SidecarOverlayReader.maximumFileBytes),
                  let parsed = SidecarOverlayReader.parse(data: data, fileName: candidateName)
            else { continue }
            return parsed
        }
        return nil
    }

    struct DirectoryCompanionResolution {
        let companionsByPayloadName: [String: PortableCompanion]
        let fingerprintsByPayloadName: [String: SidecarCandidateFingerprint]
        let hiddenCompanionNames: Set<String>
    }

    /// Resolves valid `.ulb.json` companions in one directory, hiding only companions whose
    /// declared `associatedFileName` matches an existing sibling payload entry in the same directory.
    static func resolveCompanions(
        in entries: [(name: String, url: URL, stat: SnapshotEntryCache.FileStat, isDataless: Bool)]
    ) -> DirectoryCompanionResolution {
        var companionEntries: [(name: String, url: URL, stat: SnapshotEntryCache.FileStat, isDataless: Bool)] = []
        var payloadNamesByFolded: [String: String] = [:]
        for entry in entries {
            if !entry.stat.isDirectory, PortableCompanion.isCompanionFileName(entry.name) {
                companionEntries.append(entry)
            } else {
                let folded = PortableFileName.composed(entry.name).lowercased()
                if payloadNamesByFolded[folded] == nil {
                    payloadNamesByFolded[folded] = entry.name
                }
            }
        }
        guard !companionEntries.isEmpty else {
            return DirectoryCompanionResolution(
                companionsByPayloadName: [:],
                fingerprintsByPayloadName: [:],
                hiddenCompanionNames: []
            )
        }
        var companionsByPayload: [String: PortableCompanion] = [:]
        var fingerprintsByPayload: [String: SidecarCandidateFingerprint] = [:]
        var hidden: Set<String> = []
        for entry in companionEntries where !entry.isDataless {
            let expectedPayloadName = String(entry.name.dropLast(PortableCompanion.fileSuffix.count))
            let foldedExpected = PortableFileName.composed(expectedPayloadName).lowercased()
            guard let payloadName = payloadNamesByFolded[foldedExpected],
                  let companion = PortableCompanion.read(from: entry.url),
                  PortableFileName.composed(companion.associatedFileName) == PortableFileName.composed(payloadName)
            else { continue }
            companionsByPayload[payloadName] = companion
            fingerprintsByPayload[payloadName] = SidecarCandidateFingerprint(
                fileName: entry.name,
                fingerprint: entry.stat.fingerprint
            )
            hidden.insert(entry.name)
        }
        return DirectoryCompanionResolution(
            companionsByPayloadName: companionsByPayload,
            fingerprintsByPayloadName: fingerprintsByPayload,
            hiddenCompanionNames: hidden
        )
    }

    private func relativeComponents(of file: URL, inside reaction: Reaction) -> [String] {
        let folder = reactions.folder(of: reaction)
        for (base, target) in [
            (folder.standardizedFileURL, file.standardizedFileURL),
            (folder.resolvingSymlinksInPath().standardizedFileURL, file.resolvingSymlinksInPath().standardizedFileURL),
        ] {
            let baseParts = base.pathComponents
            let targetParts = target.pathComponents
            if targetParts.count > baseParts.count,
               Array(targetParts.prefix(baseParts.count)) == baseParts
            {
                let rel = Array(targetParts.dropFirst(baseParts.count))
                if !rel.isEmpty, rel.allSatisfy({ VerifiedPath.isComponent($0) && !$0.hasPrefix(".") }) {
                    return rel
                }
            }
        }
        return [file.lastPathComponent]
    }

    private static func searchableText(
        for item: Item,
        file: URL,
        isDirectory: Bool,
        isDataless: Bool
    ) -> String {
        let base = item.searchableText
        guard !isDirectory, !isDataless,
              PreviewSafety.isExcludedFromSystemPreview(url: file),
              let extracted = InertWebArchiveExtractor.extract(from: file, isFileDataless: { _ in isDataless }),
              let webText = extracted.searchableText
        else { return base }
        return "\(base)\n\(webText)"
    }

    func itemEntry(
        at file: URL,
        relativeComponents explicitRelativeComponents: [String]? = nil,
        metadata: PlatformFileMetadata,
        reaction: Reaction,
        sidecar: ItemSidecarOverlay? = nil,
        finderTags: [String] = [],
        companion: PortableCompanion? = nil
    ) throws -> (item: Item, fileSize: Int?, modificationDate: Date?, isDataless: Bool, rawSearchableText: String) {
        let name = file.lastPathComponent
        let components = explicitRelativeComponents ?? self.relativeComponents(of: file, inside: reaction)
        let xattrRecord = StoreCodec.readRecord(of: file)
        let embeddedImageRecord: StoreCodec.Record?
        if xattrRecord == nil, !metadata.isDataless, !metadata.isDirectory {
            embeddedImageRecord = ImageMetadata.readRecord(of: file)
        } else {
            embeddedImageRecord = nil
        }
        let record = xattrRecord ?? embeddedImageRecord
        let linkContents: LinkFile.Contents?
        if !metadata.isDataless, !metadata.isDirectory, LinkFile.isLink(filenameExtension: file.pathExtension) {
            linkContents = LinkFile.read(from: file)
        } else {
            linkContents = nil
        }
        let effectiveCompanion: PortableCompanion?
        if let companion {
            effectiveCompanion = companion
        } else if record == nil, !metadata.isDataless {
            let compURL = file.deletingLastPathComponent()
                .appending(path: PortableCompanion.companionFileName(for: name), directoryHint: .notDirectory)
            if let loaded = PortableCompanion.read(from: compURL),
               PortableFileName.composed(loaded.associatedFileName) == PortableFileName.composed(name)
            {
                effectiveCompanion = loaded
            } else {
                effectiveCompanion = nil
            }
        } else {
            effectiveCompanion = nil
        }
        let provenance = record?.provenance
            ?? effectiveCompanion?.provenance
            ?? linkContents?.provenance
            ?? StoreCodec.provenanceFromWhereFrom(of: file)
        let captureDate = record.map { Date.fromUnixMilliseconds($0.captureDate) }
            ?? effectiveCompanion?.captureDate
            ?? linkContents?.captureDate
            ?? sidecar?.sourceDate
            ?? metadata.fallbackDate
        let itemID = ItemLocator.primary(
            reactionFolder: reaction.folderName,
            relativeComponents: components
        ).itemID
        let item = Item(
            id: itemID,
            reactionIdentifier: reaction.id,
            payload: Self.payload(
                of: file,
                isDirectory: metadata.isDirectory,
                isDataless: metadata.isDataless,
                record: record,
                linkContents: linkContents
            ),
            provenance: provenance,
            captureDate: captureDate,
            sidecar: sidecar,
            finderTags: finderTags
        )
        let rawSearchableText = Self.searchableText(
            for: item,
            file: file,
            isDirectory: metadata.isDirectory,
            isDataless: metadata.isDataless
        )
        return (item, metadata.fileSize, metadata.modificationDate, metadata.isDataless, rawSearchableText)
    }

    /// Reads an item from a read-only mounted external `library` root without writing bytes or xattrs.
    func mountedItemEntry(
        at file: URL,
        locator: ItemLocator,
        metadata: PlatformFileMetadata,
        reaction: Reaction,
        sidecar: ItemSidecarOverlay?,
        finderTags: [String]
    ) throws -> (item: Item, fileSize: Int?, modificationDate: Date?, isDataless: Bool, rawSearchableText: String) {
        let linkContents: LinkFile.Contents?
        if !metadata.isDataless, !metadata.isDirectory, LinkFile.isLink(filenameExtension: file.pathExtension) {
            linkContents = LinkFile.read(from: file)
        } else {
            linkContents = nil
        }
        // Read-only mounted library items never carry ULB external-reaction withdrawal ownership,
        // and fall back to sidecar sourceDate or min(creationDate, modificationDate).
        let provenance = linkContents?.provenance ?? StoreCodec.provenanceFromWhereFrom(of: file)
        let captureDate = linkContents?.captureDate
            ?? sidecar?.sourceDate
            ?? metadata.earliestContentDate
        let item = Item(
            id: locator.itemID,
            reactionIdentifier: reaction.id,
            payload: Self.payload(
                of: file,
                isDirectory: metadata.isDirectory,
                isDataless: metadata.isDataless,
                record: nil,
                linkContents: linkContents
            ),
            provenance: provenance,
            captureDate: captureDate,
            sidecar: sidecar,
            finderTags: finderTags
        )
        let rawSearchableText = Self.searchableText(
            for: item,
            file: file,
            isDirectory: metadata.isDirectory,
            isDataless: metadata.isDataless
        )
        return (item, metadata.fileSize, metadata.modificationDate, metadata.isDataless, rawSearchableText)
    }

    private static func payload(
        of file: URL,
        isDirectory: Bool,
        isDataless: Bool,
        record: StoreCodec.Record?,
        linkContents: LinkFile.Contents?
    ) -> Item.Payload {
        let name = file.lastPathComponent
        if isDirectory { return .file(fileName: name) }
        let ext = file.pathExtension.lowercased()
        if isDataless {
            switch ext {
            case LinkFile.propertyListExtension, LinkFile.internetShortcutExtension, "desktop":
                if let url = record?.linkURL ?? record?.provenance.sourceURL {
                    if let allowed = LinkFile.allowedTargetURL(from: url.absoluteString) { return .link(allowed) }
                }
                return .file(fileName: name)
            case "txt", "md", "markdown":
                return .text("")
            default:
                return ImageFormat.isImage(filenameExtension: file.pathExtension)
                    ? .image(fileName: name)
                    : .file(fileName: name)
            }
        }
        switch ext {
        case LinkFile.propertyListExtension, LinkFile.internetShortcutExtension, "desktop":
            if let url = linkContents?.url { return .link(url) }
        case "txt", "md", "markdown":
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

}
