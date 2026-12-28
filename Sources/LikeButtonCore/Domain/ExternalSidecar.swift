// SPDX-License-Identifier: MIT

import Foundation

/// Recognized third-party archival sidecar JSON formats supported as read-only overlays.
public enum SidecarFormat: String, Codable, Sendable, Equatable {
    case galleryDL = "gallery-dl"
    case ytDLP = "yt-dlp"

    public var displayName: String {
        switch self {
        case .galleryDL: "gallery-dl"
        case .ytDLP: "yt-dlp"
        }
    }
}

/// Strictly attributed read-only metadata parsed from a sibling `gallery-dl` or `yt-dlp` JSON sidecar.
///
/// Security & custody contract:
/// - Never flattened into ULB's canonical extended-attribute or embedded image record on move/copy/UUID backfill.
/// - Never used for `MCPContextPack` admission or `ExternalReactionLedger` withdrawal ownership.
/// - Distinguishes canonical `webpageURL` from transient media/CDN `mediaURL`.
public struct ItemSidecarOverlay: Codable, Sendable, Equatable {
    public var format: SidecarFormat
    public var sidecarFileName: String
    public var webpageURL: URL?
    public var mediaURL: URL?
    public var title: String?
    public var summary: String?
    public var author: String?
    public var extractor: String?
    public var externalID: String?
    public var sourceDate: Date?
    public var tags: [String]

    public init(
        format: SidecarFormat,
        sidecarFileName: String,
        webpageURL: URL? = nil,
        mediaURL: URL? = nil,
        title: String? = nil,
        summary: String? = nil,
        author: String? = nil,
        extractor: String? = nil,
        externalID: String? = nil,
        sourceDate: Date? = nil,
        tags: [String] = []
    ) {
        self.format = format
        self.sidecarFileName = sidecarFileName
        self.webpageURL = webpageURL
        self.mediaURL = mediaURL
        self.title = title
        self.summary = summary
        self.author = author
        self.extractor = extractor
        self.externalID = externalID
        self.sourceDate = sourceDate
        self.tags = tags
    }

    public var searchableText: String {
        var parts: [String] = []
        if let title, !title.isEmpty { parts.append(title) }
        if let author, !author.isEmpty { parts.append(author) }
        if let extractor, !extractor.isEmpty { parts.append(extractor) }
        if let summary, !summary.isEmpty { parts.append(summary) }
        if let webpageURL { parts.append(webpageURL.absoluteString) }
        if !tags.isEmpty { parts.append(tags.joined(separator: " ")) }
        return parts.joined(separator: "\n")
    }
}

/// Tracks the presence or file fingerprint of every candidate sidecar filename in probe priority
/// order so creating a higher-priority sidecar invalidates a previously cached lower-priority read.
package struct SidecarCandidateFingerprint: Hashable, Codable, Sendable {
    package let fileName: String
    package let fingerprint: SnapshotEntryCache.FileFingerprint?

    package init(fileName: String, fingerprint: SnapshotEntryCache.FileFingerprint?) {
        self.fileName = fileName
        self.fingerprint = fingerprint
    }
}

/// Directory-scoped resolution of recognized `gallery-dl` and `yt-dlp` JSON sidecars.
package struct DirectorySidecarResolution: Sendable {
    package let overlaysByMediaName: [String: ItemSidecarOverlay]
    package let candidateFingerprintsByMediaName: [String: [SidecarCandidateFingerprint]]
    /// Recognized sidecars that have a UNIQUE media sibling in the same directory and should
    /// therefore be hidden from visible item listings. Ambiguous or unrecognized JSON files stay visible.
    package let hiddenSidecarNames: Set<String>

    package static let empty = DirectorySidecarResolution(
        overlaysByMediaName: [:],
        candidateFingerprintsByMediaName: [:],
        hiddenSidecarNames: []
    )
}

/// Bounded, local-only parser for `gallery-dl` and `yt-dlp` JSON sidecar overlays.
public enum SidecarOverlayReader: Sendable {
    /// Maximum size of a single sidecar JSON file read during scanning (8 MiB).
    public static let maximumFileBytes = 8 * 1024 * 1024
    /// Default aggregate sidecar read budget per snapshot pass (64 MiB).
    public static let defaultScanBudgetBytes = 64 * 1024 * 1024
    private static let maximumTitleChars = 512
    private static let maximumSummaryChars = 8_192
    private static let maximumAuthorChars = 256
    private static let maximumTagCount = 64
    private static let maximumTagChars = 128

    /// Candidate sidecar filenames probed for `mediaFileName` in strict priority order:
    /// `<fileName>.info.json`, `<fileName>.json`, `<stem>.info.json`, `<stem>.json`.
    public static func candidateFileNames(for mediaFileName: String) -> [String] {
        guard !mediaFileName.isEmpty, !mediaFileName.lowercased().hasSuffix(".json") else {
            return []
        }
        var result: [String] = []
        var seen: Set<String> = []
        func append(_ name: String) {
            let key = PortableFileName.composed(name).lowercased()
            if seen.insert(key).inserted {
                result.append(name)
            }
        }
        append("\(mediaFileName).info.json")
        append("\(mediaFileName).json")
        let stem = (mediaFileName as NSString).deletingPathExtension
        if !stem.isEmpty, stem != mediaFileName {
            append("\(stem).info.json")
            append("\(stem).json")
        }
        return result
    }

    /// Resolves sidecar overlays, candidate invalidation fingerprints, and uniquely-associated
    /// hidden sidecars for all entries in a single directory without faulting cloud files.
    package static func resolveDirectory(
        entries: [(name: String, url: URL, stat: SnapshotEntryCache.FileStat, isDataless: Bool)],
        remainingBudgetBytes: inout Int
    ) -> DirectorySidecarResolution {
        guard !entries.isEmpty else { return .empty }

        var jsonByFoldedName: [String: (name: String, url: URL, stat: SnapshotEntryCache.FileStat, isDataless: Bool)] = [:]
        var mediaNames: [String] = []
        for entry in entries where !entry.stat.isDirectory {
            if PortableCompanion.isCompanionFileName(entry.name) {
                continue
            }
            if entry.name.lowercased().hasSuffix(".json") {
                let folded = PortableFileName.composed(entry.name).lowercased()
                if jsonByFoldedName[folded] == nil {
                    jsonByFoldedName[folded] = entry
                }
            } else {
                mediaNames.append(entry.name)
            }
        }
        guard !jsonByFoldedName.isEmpty, !mediaNames.isEmpty else {
            return .empty
        }

        // First collect all candidate fingerprints (including absent higher-priority candidates)
        // and determine which JSON files are referenced by which media files.
        var candidateFingerprintsByMedia: [String: [SidecarCandidateFingerprint]] = [:]
        var matchedCandidateJSONsByMedia: [String: [String]] = [:]
        var referencedJSONFoldedNames: Set<String> = []

        for mediaName in mediaNames {
            let candidates = candidateFileNames(for: mediaName)
            var fingerprints: [SidecarCandidateFingerprint] = []
            fingerprints.reserveCapacity(candidates.count)
            var presentFolded: [String] = []
            for candidate in candidates {
                let folded = PortableFileName.composed(candidate).lowercased()
                if let jsonEntry = jsonByFoldedName[folded] {
                    fingerprints.append(SidecarCandidateFingerprint(
                        fileName: jsonEntry.name,
                        fingerprint: jsonEntry.stat.fingerprint
                    ))
                    presentFolded.append(folded)
                    referencedJSONFoldedNames.insert(folded)
                } else {
                    fingerprints.append(SidecarCandidateFingerprint(fileName: candidate, fingerprint: nil))
                }
            }
            if !presentFolded.isEmpty {
                candidateFingerprintsByMedia[mediaName] = fingerprints
                matchedCandidateJSONsByMedia[mediaName] = presentFolded
            }
        }
        guard !referencedJSONFoldedNames.isEmpty else {
            return .empty
        }

        // Parse each referenced local JSON candidate once within file & aggregate budgets.
        var parsedByFoldedName: [String: ItemSidecarOverlay] = [:]
        for folded in referencedJSONFoldedNames.sorted() {
            guard let jsonEntry = jsonByFoldedName[folded],
                  !jsonEntry.isDataless,
                  jsonEntry.stat.fingerprint.fileSize > 0,
                  jsonEntry.stat.fingerprint.fileSize <= Int64(maximumFileBytes),
                  remainingBudgetBytes >= Int(jsonEntry.stat.fingerprint.fileSize)
            else { continue }

            let fileBytes = Int(jsonEntry.stat.fingerprint.fileSize)
            guard let data = try? VerifiedPath.localData(jsonEntry.url, limit: maximumFileBytes) else {
                continue
            }
            remainingBudgetBytes = max(0, remainingBudgetBytes - max(fileBytes, data.count))
            if let parsed = parse(data: data, fileName: jsonEntry.name) {
                parsedByFoldedName[folded] = parsed
            }
        }

        guard !parsedByFoldedName.isEmpty else {
            return DirectorySidecarResolution(
                overlaysByMediaName: [:],
                candidateFingerprintsByMediaName: candidateFingerprintsByMedia,
                hiddenSidecarNames: []
            )
        }

        // Pick highest-priority recognized sidecar per media entry and count claimants per sidecar.
        var overlaysByMedia: [String: ItemSidecarOverlay] = [:]
        var claimantsByFoldedJSON: [String: Int] = [:]
        for mediaName in mediaNames {
            guard let presentFolded = matchedCandidateJSONsByMedia[mediaName] else { continue }
            for folded in presentFolded {
                if let overlay = parsedByFoldedName[folded] {
                    overlaysByMedia[mediaName] = overlay
                    claimantsByFoldedJSON[folded, default: 0] += 1
                    break
                }
            }
        }

        // Hide a sidecar ONLY after positive format recognition AND unique media association.
        var hiddenSidecars: Set<String> = []
        for (folded, claimantCount) in claimantsByFoldedJSON where claimantCount == 1 {
            if let entry = jsonByFoldedName[folded] {
                hiddenSidecars.insert(entry.name)
            }
        }

        return DirectorySidecarResolution(
            overlaysByMediaName: overlaysByMedia,
            candidateFingerprintsByMediaName: candidateFingerprintsByMedia,
            hiddenSidecarNames: hiddenSidecars
        )
    }

    /// Parses and validates a single JSON sidecar buffer using strict allowlisted scalar fields.
    /// Returns `nil` for arbitrary non-sidecar JSON files.
    public static func parse(data: Data, fileName: String) -> ItemSidecarOverlay? {
        guard data.count <= maximumFileBytes,
              let raw = try? JSONSerialization.jsonObject(with: data, options: []),
              let object = raw as? [String: Any],
              let format = recognizeFormat(of: object)
        else { return nil }

        let extractor = firstScalarString(in: object, keys: ["extractor_key", "extractor", "category", "subcategory"])
            .map { truncate($0, max: 128) }
        let title = firstScalarString(in: object, keys: ["fulltitle", "title"])
            .map { truncate($0, max: maximumTitleChars) }
        let summary = firstScalarString(in: object, keys: ["description", "content", "caption"])
            .map { truncate($0, max: maximumSummaryChars) }
        let author = extractAuthor(from: object).map { truncate($0, max: maximumAuthorChars) }
        let externalID = firstScalarID(in: object, keys: ["id", "tweet_id", "post_id", "display_id"])
            .map { truncate($0, max: 128) }

        // Strictly separate canonical webpage URL from direct/transient media URLs.
        let webpageURL = firstHTTPURL(in: object, keys: [
            "webpage_url", "original_url", "post_url", "tweet_url", "canonical_url", "permalink",
        ])
        let mediaURL = firstHTTPURL(in: object, keys: ["url", "file_url", "media_url"])

        let sourceDate = extractDate(from: object)
        let tags = extractTags(from: object)

        return ItemSidecarOverlay(
            format: format,
            sidecarFileName: fileName,
            webpageURL: webpageURL,
            mediaURL: mediaURL,
            title: title,
            summary: summary,
            author: author,
            extractor: extractor,
            externalID: externalID,
            sourceDate: sourceDate,
            tags: tags
        )
    }

    /// Positive format recognition so ordinary user `.json` files are never misidentified or hidden.
    public static func recognizeFormat(of object: [String: Any]) -> SidecarFormat? {
        // yt-dlp signature keys
        if object["extractor_key"] is String || object["extractor"] is String {
            return .ytDLP
        }
        if object["_type"] is String,
           object["webpage_url"] is String || object["upload_date"] is String || object["id"] != nil
        {
            return .ytDLP
        }
        if object["webpage_url"] is String,
           object["upload_date"] is String || object["uploader_id"] is String || object["formats"] != nil || object["_filename"] is String
        {
            return .ytDLP
        }

        // gallery-dl signature keys
        if object["category"] is String,
           object["subcategory"] is String
            || object["extension"] is String
            || object["filename"] is String
            || object["post_url"] is String
            || object["tweet_id"] != nil
            || object["date"] != nil
        {
            return .galleryDL
        }
        if object["extension"] is String,
           object["filename"] is String,
           object["url"] is String || object["date"] != nil || object["category"] is String
        {
            return .galleryDL
        }

        return nil
    }

    private static func firstScalarString(in object: [String: Any], keys: [String]) -> String? {
        for key in keys {
            guard let raw = object[key] as? String else { continue }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    private static func isJSONBoolean(_ raw: Any?) -> Bool {
        #if canImport(CoreFoundation)
        if let number = raw as? NSNumber {
            return CFGetTypeID(number) == CFBooleanGetTypeID()
        }
        return false
        #else
        return raw is Bool
        #endif
    }

    private static func firstScalarID(in object: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let str = object[key] as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            } else if !isJSONBoolean(object[key]), let num = object[key] as? NSNumber {
                return num.stringValue
            }
        }
        return nil
    }

    private static func extractAuthor(from object: [String: Any]) -> String? {
        if let direct = firstScalarString(in: object, keys: ["uploader", "channel", "creator", "artist", "uploader_id", "author", "username"]) {
            return direct
        }
        for nestedKey in ["author", "user"] {
            if let nested = object[nestedKey] as? [String: Any],
               let name = firstScalarString(in: nested, keys: ["name", "nick", "username", "handle", "id"])
            {
                return name
            }
        }
        return nil
    }

    private static func firstHTTPURL(in object: [String: Any], keys: [String]) -> URL? {
        for key in keys {
            guard let raw = object[key] as? String else { continue }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = LinkFile.allowedTargetURL(from: trimmed) else { continue }
            return url
        }
        return nil
    }

    private static func extractDate(from object: [String: Any]) -> Date? {
        // 1. Numeric Unix timestamp (`timestamp` or `release_timestamp`)
        for key in ["timestamp", "release_timestamp", "created_at_timestamp"] {
            if !isJSONBoolean(object[key]), let num = object[key] as? NSNumber {
                let seconds = num.doubleValue
                if seconds > 946_684_800, seconds < 4_102_444_800 { // 2000..2100
                    return Date(timeIntervalSince1970: seconds)
                }
            }
        }
        // 2. ISO-8601 or gallery-dl `"YYYY-MM-DD HH:MM:SS"` string (`date`, `created_at`)
        for key in ["date", "created_at"] {
            if let raw = object[key] as? String {
                if let parsed = parseDateString(raw) { return parsed }
            }
        }
        // 3. yt-dlp `upload_date` `"YYYYMMDD"`
        if let uploadDate = object["upload_date"] as? String, uploadDate.count == 8,
           let year = Int(uploadDate.prefix(4)),
           let month = Int(uploadDate.dropFirst(4).prefix(2)),
           let day = Int(uploadDate.suffix(2)),
           (1970...2100).contains(year), (1...12).contains(month), (1...31).contains(day)
        {
            var components = DateComponents()
            components.calendar = Calendar(identifier: .gregorian)
            components.timeZone = TimeZone(secondsFromGMT: 0)
            components.year = year
            components.month = month
            components.day = day
            return components.date
        }
        return nil
    }

    private static let isoFractionalStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let isoBasicStyle = Date.ISO8601FormatStyle()

    private static func parseDateString(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let d = try? isoFractionalStyle.parse(trimmed) { return d }
        if let d = try? isoBasicStyle.parse(trimmed) { return d }
        // gallery-dl default format: "YYYY-MM-DD HH:MM:SS" (UTC)
        let normalized = trimmed.replacingOccurrences(of: " ", with: "T") + "Z"
        return try? isoBasicStyle.parse(normalized)
    }

    private static func extractTags(from object: [String: Any]) -> [String] {
        var collected: [String] = []
        var seen: Set<String> = []
        for key in ["tags", "hashtags", "categories"] {
            guard let array = object[key] as? [Any] else { continue }
            for element in array {
                guard collected.count < maximumTagCount,
                      let raw = element as? String
                else { continue }
                let trimmed = truncate(raw.trimmingCharacters(in: .whitespacesAndNewlines), max: maximumTagChars)
                guard !trimmed.isEmpty else { continue }
                if seen.insert(trimmed.lowercased()).inserted {
                    collected.append(trimmed)
                }
            }
        }
        return collected
    }

    private static func truncate(_ value: String, max limit: Int) -> String {
        guard value.count > limit else { return value }
        return String(value.prefix(limit))
    }
}
