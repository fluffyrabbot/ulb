// SPDX-License-Identifier: MIT

import Foundation

/// Persists a strictly disposable, stat-validated store catalog outside the store directory
/// in the operating system's cache location.
///
/// Uses a compact, bounds-checked, little-endian binary format with lossless `Date` bit patterns
/// so cold-start loads and background flushes avoid `Codable`/plist reflection overhead.
/// Plain folders remain the sole source of truth: deleting, corrupting, or omitting the
/// cache file loses zero data and falls back cleanly to scanning the store.
public enum StoreCatalogCache: Sendable {
    /// Set to `"1"` to disable reading and writing on-disk catalog caches.
    public static let disableEnvironmentKey = "LIKE_BUTTON_DISABLE_CATALOG_CACHE"

    static let magic: [UInt8] = [0x55, 0x4C, 0x42, 0x43, 0x41, 0x54, 0x00, 0x01] // "ULBCAT\0\1"
    static let schemaVersion: UInt32 = 2
    static let maximumCacheBytes = 64 * 1024 * 1024
    static let maximumEntryCount = 2_000_000

    /// The OS-standard cache directory for Universal Like Button store catalogs.
    public static func defaultDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        #if canImport(Darwin)
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Caches", directoryHint: .isDirectory)
        return base.appending(path: "\(StoreLocation.reverseDomainName)/store-catalogs", directoryHint: .isDirectory)
        #elseif os(Windows)
        let base: URL
        if let localAppData = environment["LOCALAPPDATA"], !localAppData.isEmpty {
            base = URL(fileURLWithPath: localAppData, isDirectory: true)
        } else {
            base = FileManager.default.homeDirectoryForCurrentUser.appending(path: "AppData/Local", directoryHint: .isDirectory)
        }
        return base.appending(path: "UniversalLikeButton/Cache/store-catalogs", directoryHint: .isDirectory)
        #else
        return XDGDirectories.cache(environment: environment)
            .appending(path: "universal-like-button/store-catalogs", directoryHint: .isDirectory)
        #endif
    }

    /// Returns the default disposable catalog cache file for `storeDirectory`, or `nil` when
    /// caching is disabled or `storeDirectory` resides inside a temporary directory.
    public static func defaultFile(
        for storeDirectory: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        if environment[disableEnvironmentKey] == "1" { return nil }
        let storePath = StoreLocation.comparablePath(of: storeDirectory.resolvingSymlinksInPath())
        if isTemporaryDirectoryPath(storePath, environment: environment) { return nil }
        let digest = storeDigest(for: storePath)
        return defaultDirectory(environment: environment).appending(path: "\(digest).catalog", directoryHint: .notDirectory)
    }

    static func storeDigest(for comparablePath: String) -> String {
        let first = fnv1a64(bytes: comparablePath.utf8, seed: 0xcbf2_9ce4_8422_2325)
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

        init(capacity: Int = 4096) {
            bytes = []
            bytes.reserveCapacity(capacity)
        }

        mutating func writeUInt8(_ value: UInt8) {
            bytes.append(value)
        }

        mutating func writeBool(_ value: Bool) {
            bytes.append(value ? 1 : 0)
        }

        mutating func writeUInt32(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { bytes.append(contentsOf: $0) }
        }

        mutating func writeInt64(_ value: Int64) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { bytes.append(contentsOf: $0) }
        }

        mutating func writeUInt64(_ value: UInt64) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { bytes.append(contentsOf: $0) }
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
            let utf8 = value.utf8
            writeUInt32(UInt32(utf8.count))
            bytes.append(contentsOf: utf8)
        }

        mutating func writeOptionalString(_ value: String?) {
            if let value {
                writeUInt8(1)
                writeString(value)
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
    }

    static func load(
        from file: URL,
        expectedStorePath: String,
        currentLocaleIdentifier: String = Locale.current.identifier
    ) -> (entries: [SnapshotEntryCache.Key: SnapshotEntryCache.Entry], externalEntries: [SnapshotEntryCache.ExternalFolderKey: [String: SnapshotEntryCache.ExternalFileEntry]])? {
        guard let data = try? VerifiedPath.data(file, limit: maximumCacheBytes) else { return nil }
        var reader = BinaryReader(data: data)

        guard let header = reader.readBytes(magic.count), Array(header) == magic,
              let version = reader.readUInt32(), version == schemaVersion,
              let storePath = reader.readString(), storePath == expectedStorePath,
              let localeIdentifier = reader.readString(),
              let rawEntryCount = reader.readUInt32(),
              let entryCount = Int(exactly: rawEntryCount), entryCount <= maximumEntryCount
        else { return nil }

        let localeMatches = localeIdentifier == currentLocaleIdentifier
        var entries: [SnapshotEntryCache.Key: SnapshotEntryCache.Entry] = [:]
        entries.reserveCapacity(entryCount)

        for _ in 0..<entryCount {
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
                  let hasApp = reader.readBool()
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

            let application: SourceApplication?
            if hasApp {
                guard let appIDOpt = reader.readOptionalString(),
                      let appNameOpt = reader.readOptionalString()
                else { return nil }
                application = SourceApplication(identifier: appIDOpt, name: appNameOpt)
            } else {
                application = nil
            }

            guard let sourceURLOpt = reader.readOptionalString(),
                  let titleOpt = reader.readOptionalString(),
                  let pageURLOpt = reader.readOptionalString(),
                  let pageTitleOpt = reader.readOptionalString(),
                  let hasProduct = reader.readBool()
            else { return nil }

            let product: ProductSnapshot?
            if hasProduct {
                guard let priceOpt = reader.readOptionalString(),
                      let currencyOpt = reader.readOptionalString(),
                      let brandOpt = reader.readOptionalString(),
                      let merchantOpt = reader.readOptionalString(),
                      let skuOpt = reader.readOptionalString(),
                      let availabilityOpt = reader.readOptionalString()
                else { return nil }
                product = ProductSnapshot(
                    price: priceOpt,
                    currency: currencyOpt,
                    brand: brandOpt,
                    merchant: merchantOpt,
                    sku: skuOpt,
                    availability: availabilityOpt
                ).sanitized()
            } else {
                product = nil
            }

            guard let captureDate = reader.readDate(),
                  let fileSizeOpt = reader.readOptionalInt(),
                  let modificationDateOpt = reader.readOptionalDate(),
                  let rawSearchableText = reader.readString(),
                  let storedFoldedText = reader.readString()
            else { return nil }

            let provenance = Provenance(
                method: method,
                externalReaction: externalReactionOpt,
                application: application,
                sourceURL: sourceURLOpt.flatMap(URL.init(string:)),
                title: titleOpt,
                pageURL: pageURLOpt.flatMap(URL.init(string:)),
                pageTitle: pageTitleOpt,
                product: product
            )
            let reactionID = ReactionID(reactionIDRaw)
            let item = Item(
                id: ItemID(itemIDRaw),
                reactionIdentifier: reactionID,
                payload: payload,
                provenance: provenance,
                captureDate: captureDate
            )
            let folded = localeMatches ? storedFoldedText : SearchTextFolding.fold(rawSearchableText)
            let key = SnapshotEntryCache.Key(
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
                foldedSearchableText: folded
            )
        }

        guard let rawExternalCount = reader.readUInt32(),
              let externalCount = Int(exactly: rawExternalCount), externalCount <= maximumEntryCount
        else { return nil }

        var externalByFolder: [SnapshotEntryCache.ExternalFolderKey: [String: SnapshotEntryCache.ExternalFileEntry]] = [:]
        for _ in 0..<externalCount {
            guard let reactionIDRaw = reader.readString(),
                  let folderName = reader.readString(),
                  let fileName = reader.readString(),
                  let fingerprint = reader.readFingerprint(),
                  let isDataless = reader.readBool(),
                  let subjectKeyOpt = reader.readOptionalString()
            else { return nil }

            let folderKey = SnapshotEntryCache.ExternalFolderKey(
                reactionID: ReactionID(reactionIDRaw),
                folderName: folderName
            )
            externalByFolder[folderKey, default: [:]][fileName] = SnapshotEntryCache.ExternalFileEntry(
                fingerprint: fingerprint,
                isDataless: isDataless,
                subjectKey: subjectKeyOpt
            )
        }

        guard reader.offset == data.count else { return nil }
        return (entries, externalByFolder)
    }

    static func save(
        entries: [SnapshotEntryCache.Key: SnapshotEntryCache.Entry],
        externalEntries: [SnapshotEntryCache.ExternalFolderKey: [String: SnapshotEntryCache.ExternalFileEntry]],
        storePath: String,
        to file: URL,
        localeIdentifier: String = Locale.current.identifier
    ) {
        let externalTotal = externalEntries.values.reduce(0) { $0 + $1.count }
        var writer = BinaryWriter(capacity: max(4096, entries.count * 256 + externalTotal * 96))
        writer.bytes.append(contentsOf: magic)
        writer.writeUInt32(schemaVersion)
        writer.writeString(storePath)
        writer.writeString(localeIdentifier)
        writer.writeUInt32(UInt32(entries.count))

        for (key, entry) in entries {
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
            if let app = provenance.application {
                writer.writeBool(true)
                writer.writeOptionalString(app.identifier)
                writer.writeOptionalString(app.name)
            } else {
                writer.writeBool(false)
            }
            writer.writeOptionalString(provenance.sourceURL?.absoluteString)
            writer.writeOptionalString(provenance.title)
            writer.writeOptionalString(provenance.pageURL?.absoluteString)
            writer.writeOptionalString(provenance.pageTitle)
            if let product = provenance.product {
                writer.writeBool(true)
                writer.writeOptionalString(product.price)
                writer.writeOptionalString(product.currency)
                writer.writeOptionalString(product.brand)
                writer.writeOptionalString(product.merchant)
                writer.writeOptionalString(product.sku)
                writer.writeOptionalString(product.availability)
            } else {
                writer.writeBool(false)
            }
            writer.writeDate(entry.item.captureDate)
            writer.writeOptionalInt(entry.fileSize)
            writer.writeOptionalDate(entry.modificationDate)
            writer.writeString(entry.rawSearchableText)
            writer.writeString(entry.foldedSearchableText)
        }

        writer.writeUInt32(UInt32(externalTotal))
        for (folderKey, byFileName) in externalEntries {
            for (fileName, entry) in byFileName {
                writer.writeString(folderKey.reactionID.rawValue)
                writer.writeString(folderKey.folderName)
                writer.writeString(fileName)
                writer.writeFingerprint(entry.fingerprint)
                writer.writeBool(entry.isDataless)
                writer.writeOptionalString(entry.subjectKey)
            }
        }

        guard writer.bytes.count <= maximumCacheBytes else { return }
        let data = Data(writer.bytes)
        do {
            try VerifiedPath.ensureDirectory(file.deletingLastPathComponent(), create: true)
            try VerifiedPath.write(data, to: file)
        } catch {
            // Disposable cache write failures never affect store operations.
        }
    }
}
