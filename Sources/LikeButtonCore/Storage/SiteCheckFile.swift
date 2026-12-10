// SPDX-License-Identifier: MIT

import Foundation

/// The file the checks of sites' pages are kept in, which the browser's host adds to
/// and the application reads (see `SiteCheckRecord`).
///
/// It is JSON, written whole each time, beside the settings and not in the store. It
/// holds days and what was found on them, never an address or anything of a page.
/// Several hosts may add at once, one for each browser, so each takes an OS advisory
/// file lock first.
public struct SiteCheckFile: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// The record of each site as the file holds it. A file that is missing or cannot
    /// be read holds none.
    public func records() -> [ExternalReaction.Site: SiteCheckRecord] {
        guard let data = try? VerifiedPath.data(url, limit: StoreCodec.maximumTextSize),
              let file = try? StoreCodec.decoder.decode(FileContents.self, from: data)
        else { return [:] }
        return file.records
    }

    /// The sites among `sites` shown as not found, in the order of `sites`.
    public func sitesNotFound(among sites: [ExternalReaction.Site]) -> [SiteNotFound] {
        SiteNotFound.among(sites, in: records())
    }

    /// Adds what a check of `site` found on `day`, and says whether that changed the record.
    @discardableResult
    public func note(_ finding: SiteCheckFinding, on site: ExternalReaction.Site, day: CalendarDay) throws -> Bool {
        try FileLock.withLock(at: lockURL) {
            var records = try url.dataIfPresent().map { try StoreCodec.decoder.decode(FileContents.self, from: $0).records } ?? [:]
            var record = records[site] ?? SiteCheckRecord()
            record.note(finding, on: day)
            guard records[site] != record else { return false }
            records[site] = record
            try VerifiedPath.write(StoreCodec.prettyEncoder.encode(FileContents(records)), to: url)
            return true
        }
    }

    private var lockURL: URL {
        url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).lock")
    }

    /// The file's form: a version, then one object for each site.
    private struct FileContents: Codable {
        var version = 1
        var sites: [Site]

        struct Site: Codable {
            var site: String
            var lastFound: String?
            var postDays: [String]
            var emptyDays: [String]
        }

        init(_ records: [ExternalReaction.Site: SiteCheckRecord]) {
            sites = ExternalReaction.Site.allCases.compactMap { site in
                records[site].map { record in
                    Site(
                        site: site.rawValue,
                        lastFound: record.lastFound?.description,
                        postDays: record.postDays.map(\.description),
                        emptyDays: record.emptyDays.map(\.description)
                    )
                }
            }
        }

        /// What the file holds. A site this version does not know, or a day it cannot
        /// read, is left out of what is read.
        var records: [ExternalReaction.Site: SiteCheckRecord] {
            Dictionary(
                sites.compactMap { entry in
                    guard let site = ExternalReaction.Site(rawValue: entry.site) else { return nil }
                    let record = SiteCheckRecord(
                        lastFound: entry.lastFound.flatMap { CalendarDay($0) },
                        postDays: entry.postDays.compactMap { CalendarDay($0) },
                        emptyDays: entry.emptyDays.compactMap { CalendarDay($0) }
                    )
                    return (site, record)
                },
                uniquingKeysWith: { first, _ in first }
            )
        }
    }
}
