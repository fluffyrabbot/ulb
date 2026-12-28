// SPDX-License-Identifier: MIT

import Foundation

/// Persists a strictly disposable, stat-validated store catalog outside the store directory
/// in the operating system's cache location.
///
/// Uses a compact, bounds-checked, little-endian binary format with lossless `Date` bit patterns
/// so cold-start loads and background flushes avoid `Codable`/plist reflection overhead.
/// Plain folders remain the sole source of truth: deleting, corrupting, or omitting the
/// cache segment loses zero data and falls back cleanly to scanning the store.
public enum StoreCatalogCache: Sendable {
    /// Set to `"1"` to disable reading and writing on-disk catalog caches.
    public static let disableEnvironmentKey = "LIKE_BUTTON_DISABLE_CATALOG_CACHE"

    static let magic: [UInt8] = [0x55, 0x4C, 0x42, 0x43, 0x41, 0x54, 0x00, 0x01] // "ULBCAT\0\1"
    static let schemaVersion: UInt32 = 7
    static let maximumSegmentBytes = 2 * 1024 * 1024
    private static let checksumLength = MemoryLayout<UInt64>.size
    private static let hashSeed: UInt64 = 0xcbf2_9ce4_8422_2325
    static let itemSegmentCount = 256
    static let segmentCount = itemSegmentCount * 2

    struct Segment {
        var entries: [SnapshotEntryCache.Key: SnapshotEntryCache.Entry] = [:]
        var externalEntries: [SnapshotEntryCache.ExternalFolderKey: [String: SnapshotEntryCache.ExternalFileEntry]] = [:]
    }

    static func segment(for key: SnapshotEntryCache.Key, external: Bool = false) -> Int {
        var seed = hashSeed
        switch key.partition {
        case .primary:
            seed = fnv1a64(bytes: [0], seed: seed)
        case .mounted(let bindingID, let generation):
            seed = fnv1a64(bytes: [1], seed: seed)
            seed = fnv1a64(bytes: bindingID.rawValue.utf8, seed: seed)
            var leGen = generation.littleEndian
            seed = withUnsafeBytes(of: &leGen) { fnv1a64(bytes: $0, seed: seed) }
        }
        seed = fnv1a64(bytes: key.folderName.precomposedStringWithCanonicalMapping.utf8, seed: seed)
        let hash = fnv1a64(bytes: key.fileName.precomposedStringWithCanonicalMapping.utf8, seed: seed)
        return Int((hash ^ (hash >> 32)) % UInt64(itemSegmentCount)) + (external ? itemSegmentCount : 0)
    }

    private static func partitionSortKey(_ partition: RootPartitionKey) -> (Int, String, UInt64) {
        switch partition {
        case .primary:
            return (0, "", 0)
        case .mounted(let bindingID, let generation):
            return (1, bindingID.rawValue, generation)
        }
    }

    static func segmentFile(_ number: Int, in directory: URL) -> URL {
        directory.appending(path: "\(number).catalog", directoryHint: .notDirectory)
    }

    /// The OS-standard cache directory for Universal Like Button store catalogs.
    public static func defaultDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        #if canImport(Darwin)
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL.currentUserHomeDirectory.appending(path: "Library/Caches", directoryHint: .isDirectory)
        return base.appending(path: "\(StoreLocation.reverseDomainName)/store-catalogs", directoryHint: .isDirectory)
        #elseif os(Windows)
        let base: URL
        if let localAppData = environment["LOCALAPPDATA"], !localAppData.isEmpty {
            base = URL(fileURLWithPath: localAppData, isDirectory: true)
        } else {
            base = URL.currentUserHomeDirectory.appending(path: "AppData/Local", directoryHint: .isDirectory)
        }
        return base.appending(path: "UniversalLikeButton/Cache/store-catalogs", directoryHint: .isDirectory)
        #else
        return XDGDirectories.cache(environment: environment)
            .appending(path: "universal-like-button/store-catalogs", directoryHint: .isDirectory)
        #endif
    }

    /// Returns a versioned per-store cache directory when persistence is enabled.
    static func defaultCatalogDirectory(
        for storeDirectory: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        if environment[disableEnvironmentKey] == "1" { return nil }
        let storePath = StoreLocation.comparablePath(of: storeDirectory.resolvingSymlinksInPath())
        if isTemporaryDirectoryPath(storePath, environment: environment) { return nil }
        let digest = storeDigest(for: storePath)
        return validatedDirectory(
            defaultDirectory(environment: environment).appending(path: "\(digest).v3", directoryHint: .isDirectory),
            outside: storeDirectory
        )
    }

    /// Deletes only the disposable catalog cache directory for `storeDirectory` (never touching archive files).
    @discardableResult
    public static func clearCache(
        for storeDirectory: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        let storePath = StoreLocation.comparablePath(of: storeDirectory.resolvingSymlinksInPath())
        let digest = storeDigest(for: storePath)
        guard let directory = validatedDirectory(
            defaultDirectory(environment: environment).appending(path: "\(digest).v3", directoryHint: .isDirectory),
            outside: storeDirectory
        ) else { return false }
        guard FileManager.default.fileExists(atPath: directory.nativePath) else { return true }
        do {
            try VerifiedPath.removeTree(directory)
            return true
        } catch {
            return false
        }
    }

    static func validatedDirectory(_ directory: URL, outside store: URL) -> URL? {
        guard directory.isFileURL, store.isFileURL, (try? VerifiedPath.validate(directory)) != nil else { return nil }
        let roots = [store, store.resolvingSymlinksInPath()].map {
            StoreLocation.comparablePath(of: $0).lowercased()
        }
        for candidate in [directory, directory.resolvingSymlinksInPath()] {
            let path = StoreLocation.comparablePath(of: candidate).lowercased()
            if roots.contains(where: { path == $0 || path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }) {
                return nil
            }
        }
        // Filesystem aliases, including Windows short names, can have different spellings.
        if let identity = PlatformFileIdentity.of(store.resolvingSymlinksInPath()) {
            var ancestor = directory.standardizedFileURL
            while true {
                if PlatformFileIdentity.of(ancestor) == identity { return nil }
                let parent = ancestor.deletingLastPathComponent()
                if parent == ancestor || ancestor.pathComponents.count <= 1 { break }
                ancestor = parent
            }
        }
        return directory
    }

    static func storeDigest(for comparablePath: String) -> String {
        let first = fnv1a64(bytes: comparablePath.utf8, seed: hashSeed)
        let second = fnv1a64(bytes: comparablePath.utf8, seed: 0x8422_2325_cbf2_9ce4)
        return hex64(first) + hex64(second)
    }

    package static func isTemporaryDirectoryPath(_ path: String, environment: [String: String]) -> Bool {
        var prefixes: [String] = []
        let tempURL = FileManager.default.temporaryDirectory
        prefixes.append(StoreLocation.comparablePath(of: tempURL))
        prefixes.append(StoreLocation.comparablePath(of: tempURL.resolvingSymlinksInPath()))
        if let envTmp = environment["TMPDIR"], !envTmp.isEmpty {
            let url = URL(fileURLWithPath: envTmp, isDirectory: true)
            prefixes.append(StoreLocation.comparablePath(of: url))
            prefixes.append(StoreLocation.comparablePath(of: url.resolvingSymlinksInPath()))
        }
        #if !os(Windows)
        prefixes.append("/tmp")
        prefixes.append("/private/tmp")
        #endif
        let normalized = path.lowercased()
        for prefix in prefixes {
            let lower = prefix.lowercased()
            if normalized == lower || normalized.hasPrefix(lower + "/") {
                return true
            }
        }
        return false
    }

    private static func fnv1a64<S: Sequence>(bytes: S, seed: UInt64) -> UInt64 where S.Element == UInt8 {
        var hash = seed
        for byte in bytes {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        return hash
    }

    private static func hex64(_ value: UInt64) -> String {
        let digits = String(value, radix: 16)
        return String(repeating: "0", count: 16 - digits.count) + digits
    }

    // MARK: - Binary Codec

    private struct BinaryWriter {
        var bytes: [UInt8]

        var exceededBudget = false

        init() {
            bytes = []
            bytes.reserveCapacity(4096)
        }

        private mutating func append<S: Collection>(_ value: S) where S.Element == UInt8 {
            guard !exceededBudget else { return }
            guard value.count <= maximumSegmentBytes - checksumLength - bytes.count else {
                exceededBudget = true
                return
            }
            bytes.append(contentsOf: value)
        }

        mutating func finishRecord(startingAt start: Int) -> Bool {
            guard exceededBudget else { return true }
            bytes.removeSubrange(start...)
            exceededBudget = false
            return false
        }

        mutating func setUInt32(_ value: UInt32, at offset: Int) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { bytes.replaceSubrange(offset..<offset + 4, with: $0) }
        }

        mutating func writeUInt8(_ value: UInt8) {
            guard !exceededBudget else { return }
            guard bytes.count < maximumSegmentBytes - checksumLength else {
                exceededBudget = true
                return
            }
            bytes.append(value)
        }

        mutating func writeBool(_ value: Bool) {
            writeUInt8(value ? 1 : 0)
        }

        mutating func writeUInt32(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { append($0) }
        }

        mutating func writeInt64(_ value: Int64) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { append($0) }
        }

        mutating func writeUInt64(_ value: UInt64) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { append($0) }
        }

        mutating func writeDate(_ value: Date) {
            writeUInt64(value.timeIntervalSinceReferenceDate.bitPattern)
        }

        mutating func writeOptionalDate(_ value: Date?) {
            if let value {
                writeUInt8(1)
                writeDate(value)
            } else {
                writeUInt8(0)
            }
        }

        mutating func writeOptionalInt(_ value: Int?) {
            if let value {
                writeUInt8(1)
                writeInt64(Int64(value))
            } else {
                writeUInt8(0)
            }
        }

        mutating func writeString(_ value: String) {
            guard !exceededBudget else { return }
            let utf8 = value.utf8
            guard let length = UInt32(exactly: utf8.count) else {
                exceededBudget = true
                return
            }
            writeUInt32(length)
            append(utf8)
        }

        mutating func writeOptionalString(_ value: String?) {
            if let value {
                writeUInt8(1)
                writeString(value)
            } else {
                writeUInt8(0)
            }
        }

        mutating func writeOptionalDigest(_ value: ContentDigest?) {
            if let value {
                writeUInt8(1)
                append(value.bytes)
            } else {
                writeUInt8(0)
            }
        }

        mutating func writeFingerprint(_ fp: SnapshotEntryCache.FileFingerprint) {
            writeInt64(fp.deviceID)
            writeInt64(fp.inode)
            writeInt64(fp.fileSize)
            writeInt64(fp.mtimeNs)
            writeInt64(fp.ctimeNs)
        }

        mutating func writeOptional<T>(_ value: T?, _ writeValue: (inout BinaryWriter, T) -> Void) {
            if let value {
                writeBool(true)
                writeValue(&self, value)
            } else {
                writeBool(false)
            }
        }

        mutating func writeArray<C: Collection>(_ values: C, _ writeElement: (inout BinaryWriter, C.Element) -> Void) {
            writeUInt32(UInt32(values.count))
            for value in values {
                writeElement(&self, value)
            }
        }
    }

    private struct BinaryReader {
        let data: Data
        var offset: Int = 0

        mutating func readBytes(_ count: Int) -> Data? {
            guard count >= 0, offset <= data.count - count else { return nil }
            let slice = data[data.startIndex + offset ..< data.startIndex + offset + count]
            offset += count
            return slice
        }

        mutating func readUInt8() -> UInt8? {
            guard offset < data.count else { return nil }
            let value = data[data.startIndex + offset]
            offset += 1
            return value
        }

        mutating func readBool() -> Bool? {
            guard let b = readUInt8(), b <= 1 else { return nil }
            return b == 1
        }

        mutating func readUInt32() -> UInt32? {
            guard offset <= data.count - 4 else { return nil }
            var value: UInt32 = 0
            _ = withUnsafeMutableBytes(of: &value) { dest in
                data.copyBytes(to: dest, from: data.startIndex + offset ..< data.startIndex + offset + 4)
            }
            offset += 4
            return UInt32(littleEndian: value)
        }

        mutating func readInt64() -> Int64? {
            guard offset <= data.count - 8 else { return nil }
            var value: Int64 = 0
            _ = withUnsafeMutableBytes(of: &value) { dest in
                data.copyBytes(to: dest, from: data.startIndex + offset ..< data.startIndex + offset + 8)
            }
            offset += 8
            return Int64(littleEndian: value)
        }

        mutating func readUInt64() -> UInt64? {
            guard offset <= data.count - 8 else { return nil }
            var value: UInt64 = 0
            _ = withUnsafeMutableBytes(of: &value) { dest in
                data.copyBytes(to: dest, from: data.startIndex + offset ..< data.startIndex + offset + 8)
            }
            offset += 8
            return UInt64(littleEndian: value)
        }

        mutating func readDate() -> Date? {
            guard let bits = readUInt64() else { return nil }
            return Date(timeIntervalSinceReferenceDate: Double(bitPattern: bits))
        }

        mutating func readOptionalDate() -> Date?? {
            guard let flag = readUInt8(), flag <= 1 else { return nil }
            if flag == 0 { return .some(nil) }
            guard let date = readDate() else { return nil }
            return .some(date)
        }

        mutating func readOptionalInt() -> Int?? {
            guard let flag = readUInt8(), flag <= 1 else { return nil }
            if flag == 0 { return .some(nil) }
            guard let value = readInt64(), let intValue = Int(exactly: value) else { return nil }
            return .some(intValue)
        }

        mutating func readString() -> String? {
            guard let length = readUInt32(), let intLength = Int(exactly: length),
                  let slice = readBytes(intLength)
            else { return nil }
            return String(data: slice, encoding: .utf8)
        }

        mutating func readOptionalString() -> String?? {
            guard let flag = readUInt8(), flag <= 1 else { return nil }
            if flag == 0 { return .some(nil) }
            guard let value = readString() else { return nil }
            return .some(value)
        }

        mutating func readOptionalDigest() -> ContentDigest?? {
            guard let flag = readUInt8(), flag <= 1 else { return nil }
            if flag == 0 { return .some(nil) }
            guard let bytes = readBytes(ContentDigest.byteCount), let digest = ContentDigest(bytes: bytes) else { return nil }
            return .some(digest)
        }

        mutating func readFingerprint() -> SnapshotEntryCache.FileFingerprint? {
            guard let dev = readInt64(),
                  let ino = readInt64(),
                  let size = readInt64(),
                  let mtime = readInt64(),
                  let ctime = readInt64()
            else { return nil }
            return SnapshotEntryCache.FileFingerprint(
                deviceID: dev, inode: ino, fileSize: size, mtimeNs: mtime, ctimeNs: ctime
            )
        }

        mutating func readOptional<T>(_ readValue: (inout BinaryReader) -> T?) -> T?? {
            guard let present = readBool() else { return nil }
            guard present else { return .some(nil) }
            guard let value = readValue(&self) else { return nil }
            return .some(value)
        }

        mutating func readArray<T>(maxCount: Int, _ readElement: (inout BinaryReader) -> T?) -> [T]? {
            guard let rawCount = readUInt32(), let count = Int(exactly: rawCount), count <= maxCount else { return nil }
            var values: [T] = []
            values.reserveCapacity(count)
            for _ in 0..<count {
                guard let value = readElement(&self) else { return nil }
                values.append(value)
            }
            return values
        }
    }

    static func load(
        from directory: URL,
        expectedStorePath: String,
        currentLocaleIdentifier: String = Locale.current.identifier
    ) -> Segment? {
        guard (try? VerifiedPath.ensureDirectory(directory)) != nil,
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory.nativePath)
        else { return nil }
        var result = Segment()
        for name in names where name.hasSuffix(".catalog") {
            guard let number = Int(name.dropLast(".catalog".count)), (0..<segmentCount).contains(number),
                  let segment = loadSegment(
                    from: segmentFile(number, in: directory), expectedStorePath: expectedStorePath,
                    currentLocaleIdentifier: currentLocaleIdentifier
                  )
            else { continue }
            result.entries.merge(segment.entries) { first, _ in first }
            for (folder, entries) in segment.externalEntries {
                result.externalEntries[folder, default: [:]].merge(entries) { first, _ in first }
            }
        }
        return result
    }

    private static func loadSegment(
        from file: URL, expectedStorePath: String, currentLocaleIdentifier: String
    ) -> Segment? {
        guard let contents = try? VerifiedPath.data(file, limit: maximumSegmentBytes),
              contents.count >= checksumLength
        else { return nil }
        let data = contents.dropLast(checksumLength)
        var checksum = BinaryReader(data: contents.suffix(checksumLength))
        guard checksum.readUInt64() == data.withUnsafeBytes({ bytes in
            fnv1a64(bytes: bytes, seed: hashSeed)
        }) else { return nil }
        var reader = BinaryReader(data: data)

        guard let header = reader.readBytes(magic.count), Array(header) == magic,
              let version = reader.readUInt32(), version == schemaVersion,
              let storePath = reader.readString(), storePath == expectedStorePath,
              let localeIdentifier = reader.readString(),
              let rawEntryCount = reader.readUInt32(),
              let entryCount = Int(exactly: rawEntryCount), entryCount <= data.count / 48,
              let rawExternalCount = reader.readUInt32(),
              let externalCount = Int(exactly: rawExternalCount), externalCount <= data.count / 48
        else { return nil }

        let localeMatches = localeIdentifier == currentLocaleIdentifier
        var entries: [SnapshotEntryCache.Key: SnapshotEntryCache.Entry] = [:]
        entries.reserveCapacity(entryCount)

        for _ in 0..<entryCount {
            guard let partitionTag = reader.readUInt8() else { return nil }
            let partition: RootPartitionKey
            switch partitionTag {
            case 0:
                partition = .primary
            case 1:
                guard let bindingIDRaw = reader.readString(),
                      let bindingID = RootBindingID(rawValue: bindingIDRaw),
                      let generation = reader.readUInt64()
                else { return nil }
                partition = .mounted(bindingID: bindingID, generation: generation)
            default:
                return nil
            }
            guard let reactionIDRaw = reader.readString(),
                  let folderName = reader.readString(),
                  let fileName = reader.readString(),
                  let fingerprint = reader.readFingerprint(),
                  let isDataless = reader.readBool(),
                  let itemIDRaw = reader.readString(),
                  let payloadTag = reader.readUInt8(),
                  let payloadText = reader.readString(),
                  let methodRawOpt = reader.readOptionalString(),
                  let externalReactionOpt = reader.readOptionalString(),
                  let application = reader.readOptional({ r -> SourceApplication? in
                      guard let appID = r.readOptionalString(), let appName = r.readOptionalString() else { return nil }
                      return SourceApplication(identifier: appID, name: appName)
                  }),
                  let sourceURLOpt = reader.readOptionalString(),
                  let titleOpt = reader.readOptionalString(),
                  let pageURLOpt = reader.readOptionalString(),
                  let pageTitleOpt = reader.readOptionalString(),
                  let productOpt = reader.readOptional({ r -> ProductSnapshot?? in
                      guard let price = r.readOptionalString(),
                            let currency = r.readOptionalString(),
                            let brand = r.readOptionalString(),
                            let merchant = r.readOptionalString(),
                            let sku = r.readOptionalString(),
                            let availability = r.readOptionalString()
                      else { return nil }
                      return .some(ProductSnapshot(
                          price: price, currency: currency, brand: brand,
                          merchant: merchant, sku: sku, availability: availability
                      ).sanitized())
                  }),
                  let rawMediaNotFetched = reader.readArray(maxCount: Provenance.maximumMediaNotFetchedCount, { $0.readString() }),
                  let rawMediaKinds = reader.readArray(maxCount: Provenance.maximumMediaNotFetchedCount, { r -> (String, String)? in
                      guard let k = r.readString(), let v = r.readString() else { return nil }
                      return (k, v)
                  }),
                  let mediaNotFetchedCountOpt = reader.readOptionalInt(),
                  let captureDate = reader.readDate(),
                  let fileSizeOpt = reader.readOptionalInt(),
                  let modificationDateOpt = reader.readOptionalDate(),
                  let rawSearchableText = reader.readString(),
                  let storedFoldedText = reader.readString(),
                  let contentDigestOpt = reader.readOptionalDigest(),
                  let finderTags = reader.readArray(maxCount: 256, { $0.readString() }),
                  let sidecar = reader.readOptional({ r -> ItemSidecarOverlay? in
                      guard let formatRaw = r.readString(),
                            let format = SidecarFormat(rawValue: formatRaw),
                            let sidecarFileName = r.readString(),
                            let webpageURL = r.readOptionalString(),
                            let mediaURL = r.readOptionalString(),
                            let sidecarTitle = r.readOptionalString(),
                            let sidecarSummary = r.readOptionalString(),
                            let sidecarAuthor = r.readOptionalString(),
                            let sidecarExtractor = r.readOptionalString(),
                            let sidecarExternalID = r.readOptionalString(),
                            let sidecarDate = r.readOptionalDate(),
                            let sidecarTags = r.readArray(maxCount: 256, { $0.readString() })
                      else { return nil }
                      return ItemSidecarOverlay(
                          format: format,
                          sidecarFileName: sidecarFileName,
                          webpageURL: webpageURL.flatMap(URL.init(string:)),
                          mediaURL: mediaURL.flatMap(URL.init(string:)),
                          title: sidecarTitle,
                          summary: sidecarSummary,
                          author: sidecarAuthor,
                          extractor: sidecarExtractor,
                          externalID: sidecarExternalID,
                          sourceDate: sidecarDate,
                          tags: sidecarTags
                      )
                  }),
                  let sidecarFingerprints = reader.readArray(maxCount: 16, { r -> SidecarCandidateFingerprint? in
                      guard let fpFileName = r.readString(),
                            let fp = r.readOptional({ $0.readFingerprint() })
                      else { return nil }
                      return SidecarCandidateFingerprint(fileName: fpFileName, fingerprint: fp)
                  })
            else { return nil }

            let payload: Item.Payload
            switch payloadTag {
            case 0: payload = .image(fileName: payloadText)
            case 1: payload = .file(fileName: payloadText)
            case 2:
                guard let url = URL(string: payloadText) else { return nil }
                payload = .link(url)
            case 3: payload = .text(payloadText)
            default: return nil
            }

            let method: Provenance.Method?
            if let methodRaw = methodRawOpt {
                guard let parsed = Provenance.Method(rawValue: methodRaw) else { return nil }
                method = parsed
            } else {
                method = nil
            }
            let product = productOpt ?? nil
            let mediaNotFetchedURLs = rawMediaNotFetched.compactMap(URL.init(string:))
            let mediaNotFetchedKinds = Dictionary(rawMediaKinds, uniquingKeysWith: { _, latest in latest })

            let provenance = Provenance(
                method: method,
                externalReaction: externalReactionOpt,
                application: application,
                sourceURL: sourceURLOpt.flatMap(URL.init(string:)),
                title: titleOpt,
                pageURL: pageURLOpt.flatMap(URL.init(string:)),
                pageTitle: pageTitleOpt,
                product: product,
                mediaNotFetched: mediaNotFetchedURLs.isEmpty ? nil : mediaNotFetchedURLs,
                mediaNotFetchedKinds: mediaNotFetchedKinds.isEmpty ? nil : mediaNotFetchedKinds,
                mediaNotFetchedCount: mediaNotFetchedCountOpt
            )
            let reactionID = ReactionID(reactionIDRaw)
            let item = Item(
                id: ItemID(itemIDRaw),
                reactionIdentifier: reactionID,
                payload: payload,
                provenance: provenance,
                captureDate: captureDate,
                sidecar: sidecar,
                finderTags: finderTags
            )
            let folded = localeMatches ? storedFoldedText : SearchTextFolding.fold(rawSearchableText)
            let key = SnapshotEntryCache.Key(
                partition: partition,
                reactionID: reactionID,
                folderName: folderName,
                fileName: fileName
            )
            entries[key] = SnapshotEntryCache.Entry(
                fingerprint: fingerprint,
                isDataless: isDataless,
                item: item,
                fileSize: fileSizeOpt,
                modificationDate: modificationDateOpt,
                rawSearchableText: rawSearchableText,
                foldedSearchableText: folded,
                contentDigest: contentDigestOpt,
                sidecarFingerprints: sidecarFingerprints
            )
        }

        var externalByFolder: [SnapshotEntryCache.ExternalFolderKey: [String: SnapshotEntryCache.ExternalFileEntry]] = [:]
        for _ in 0..<externalCount {
            guard let reactionIDRaw = reader.readString(),
                  let folderName = reader.readString(),
                  let fileName = reader.readString(),
                  let fingerprint = reader.readFingerprint(),
                  let isDataless = reader.readBool(),
                  let subjectKeyOpt = reader.readOptionalString(),
                  let isOwnedRecord = reader.readBool()
            else { return nil }

            let folderKey = SnapshotEntryCache.ExternalFolderKey(
                reactionID: ReactionID(reactionIDRaw),
                folderName: folderName
            )
            externalByFolder[folderKey, default: [:]][fileName] = SnapshotEntryCache.ExternalFileEntry(
                fingerprint: fingerprint,
                isDataless: isDataless,
                subjectKey: subjectKeyOpt,
                isOwnedRecord: isOwnedRecord
            )
        }

        guard reader.offset == data.count else { return nil }
        return Segment(entries: entries, externalEntries: externalByFolder)
    }

    static func saveSegment(
        _ segment: Segment,
        number: Int,
        storePath: String,
        in directory: URL,
        localeIdentifier: String = Locale.current.identifier
    ) {
        var writer = BinaryWriter()
        writer.bytes.append(contentsOf: magic)
        writer.writeUInt32(schemaVersion)
        writer.writeString(storePath)
        writer.writeString(localeIdentifier)
        let entryCountOffset = writer.bytes.count
        writer.writeUInt32(0)
        let externalCountOffset = writer.bytes.count
        writer.writeUInt32(0)
        guard !writer.exceededBudget else { return }

        var entryCount: UInt32 = 0
        let sortedEntries = segment.entries.sorted { lhs, rhs in
            let leftPart = partitionSortKey(lhs.key.partition)
            let rightPart = partitionSortKey(rhs.key.partition)
            if leftPart != rightPart { return leftPart < rightPart }
            if lhs.key.reactionID.rawValue != rhs.key.reactionID.rawValue {
                return lhs.key.reactionID.rawValue < rhs.key.reactionID.rawValue
            }
            if lhs.key.folderName != rhs.key.folderName {
                return lhs.key.folderName < rhs.key.folderName
            }
            return lhs.key.fileName < rhs.key.fileName
        }
        for (key, entry) in sortedEntries {
            let start = writer.bytes.count
            switch key.partition {
            case .primary:
                writer.writeUInt8(0)
            case .mounted(let bindingID, let generation):
                writer.writeUInt8(1)
                writer.writeString(bindingID.rawValue)
                writer.writeUInt64(generation)
            }
            writer.writeString(key.reactionID.rawValue)
            writer.writeString(key.folderName)
            writer.writeString(key.fileName)
            writer.writeFingerprint(entry.fingerprint)
            writer.writeBool(entry.isDataless)
            writer.writeString(entry.item.id.rawValue)

            switch entry.item.payload {
            case .image(let fileName):
                writer.writeUInt8(0)
                writer.writeString(fileName)
            case .file(let fileName):
                writer.writeUInt8(1)
                writer.writeString(fileName)
            case .link(let url):
                writer.writeUInt8(2)
                writer.writeString(url.absoluteString)
            case .text(let text):
                writer.writeUInt8(3)
                writer.writeString(text)
            }

            let provenance = entry.item.provenance
            writer.writeOptionalString(provenance.method?.rawValue)
            writer.writeOptionalString(provenance.externalReaction)
            writer.writeOptional(provenance.application) { w, app in
                w.writeOptionalString(app.identifier)
                w.writeOptionalString(app.name)
            }
            writer.writeOptionalString(provenance.sourceURL?.absoluteString)
            writer.writeOptionalString(provenance.title)
            writer.writeOptionalString(provenance.pageURL?.absoluteString)
            writer.writeOptionalString(provenance.pageTitle)
            writer.writeOptional(provenance.product) { w, product in
                w.writeOptionalString(product.price)
                w.writeOptionalString(product.currency)
                w.writeOptionalString(product.brand)
                w.writeOptionalString(product.merchant)
                w.writeOptionalString(product.sku)
                w.writeOptionalString(product.availability)
            }
            writer.writeArray(provenance.mediaNotFetched ?? []) { w, address in
                w.writeString(address.absoluteString)
            }
            writer.writeArray((provenance.mediaNotFetchedKinds ?? [:]).sorted { $0.key < $1.key }) { w, pair in
                w.writeString(pair.key)
                w.writeString(pair.value)
            }
            writer.writeOptionalInt(provenance.mediaNotFetchedCount)
            writer.writeDate(entry.item.captureDate)
            writer.writeOptionalInt(entry.fileSize)
            writer.writeOptionalDate(entry.modificationDate)
            writer.writeString(entry.rawSearchableText)
            writer.writeString(entry.foldedSearchableText)
            writer.writeOptionalDigest(entry.contentDigest)
            writer.writeArray(entry.item.finderTags.prefix(256)) { w, tag in
                w.writeString(tag)
            }
            writer.writeOptional(entry.item.sidecar) { w, sidecar in
                w.writeString(sidecar.format.rawValue)
                w.writeString(sidecar.sidecarFileName)
                w.writeOptionalString(sidecar.webpageURL?.absoluteString)
                w.writeOptionalString(sidecar.mediaURL?.absoluteString)
                w.writeOptionalString(sidecar.title)
                w.writeOptionalString(sidecar.summary)
                w.writeOptionalString(sidecar.author)
                w.writeOptionalString(sidecar.extractor)
                w.writeOptionalString(sidecar.externalID)
                w.writeOptionalDate(sidecar.sourceDate)
                w.writeArray(sidecar.tags.prefix(256)) { w, tag in w.writeString(tag) }
            }
            writer.writeArray(entry.sidecarFingerprints.prefix(16)) { w, candidate in
                w.writeString(candidate.fileName)
                w.writeOptional(candidate.fingerprint) { w, fp in w.writeFingerprint(fp) }
            }
            if writer.finishRecord(startingAt: start) { entryCount += 1 }
        }
        writer.setUInt32(entryCount, at: entryCountOffset)

        var externalCount: UInt32 = 0
        let sortedExternalFolders = segment.externalEntries.sorted { lhs, rhs in
            if lhs.key.reactionID.rawValue != rhs.key.reactionID.rawValue {
                return lhs.key.reactionID.rawValue < rhs.key.reactionID.rawValue
            }
            return lhs.key.folderName < rhs.key.folderName
        }
        for (folderKey, byFileName) in sortedExternalFolders {
            for (fileName, entry) in byFileName.sorted(by: { $0.key < $1.key }) {
                let start = writer.bytes.count
                writer.writeString(folderKey.reactionID.rawValue)
                writer.writeString(folderKey.folderName)
                writer.writeString(fileName)
                writer.writeFingerprint(entry.fingerprint)
                writer.writeBool(entry.isDataless)
                writer.writeOptionalString(entry.subjectKey)
                writer.writeBool(entry.isOwnedRecord)
                if writer.finishRecord(startingAt: start) { externalCount += 1 }
            }
        }
        writer.setUInt32(externalCount, at: externalCountOffset)
        var checksum = writer.bytes.withUnsafeBufferPointer { fnv1a64(bytes: $0, seed: hashSeed) }.littleEndian
        withUnsafeBytes(of: &checksum) { writer.bytes.append(contentsOf: $0) }

        do {
            try VerifiedPath.ensureDirectory(directory, create: true)
            try VerifiedPath.write(Data(writer.bytes), to: segmentFile(number, in: directory))
        } catch {
            // Disposable cache write failures never affect store operations.
        }
    }
}
