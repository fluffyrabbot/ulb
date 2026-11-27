// SPDX-License-Identifier: MIT

import Foundation

/// The file the counts of reaction rates are kept in, which the browser's host adds to
/// and the application reads.
///
/// It is JSON, written whole each time, beside the settings and not in the store: the
/// store's folders are what the history shows, and a count changes every half minute.
/// Several hosts may add at once, one for each browser, so each takes an OS advisory
/// file lock first.
public struct ReactionRateFile: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// The counts as the file holds them. A file that is missing or cannot be read
    /// holds none.
    public func tally() -> ReactionRateTally {
        guard let data = try? Data(contentsOf: url),
              let file = try? StoreCodec.decoder.decode(FileContents.self, from: data)
        else { return ReactionRateTally() }
        return file.tally
    }

    private func readTallyForMutation() throws -> ReactionRateTally {
        guard let data = try url.dataIfPresent() else { return ReactionRateTally() }
        return try StoreCodec.decoder.decode(FileContents.self, from: data).tally
    }

    /// Adds a count to the file.
    public func add(_ count: SeenCount) throws {
        try add([count])
    }

    /// Adds every count in `counts` to the file under one lock acquisition and one atomic write.
    public func add(_ counts: [SeenCount]) throws {
        guard !counts.isEmpty else { return }
        try FileLock.withLock(at: lockURL) {
            var tally = try readTallyForMutation()
            for count in counts { tally.add(count) }
            try write(tally)
        }
    }

    /// Removes every count, as a person asks to when they start again.
    public func removeAll() throws {
        try FileLock.withLock(at: lockURL) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private var lockURL: URL {
        url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).lock")
    }

    private func write(_ tally: ReactionRateTally) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try StoreCodec.prettyEncoder.encode(FileContents(tally)).write(to: url, options: .atomic)
    }

    /// An environment variable that names the file in place of where it is kept. The
    /// browser starts the host and gives it no arguments of ours; the tests use it to
    /// leave a person's own counts alone.
    public static let environmentKey = "LIKE_BUTTON_REACTION_RATES_FILE"

    /// The file the environment names, or the one in `directory`.
    public static func located(
        in directory: URL, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ReactionRateFile {
        if let path = environment[environmentKey], !path.isEmpty { return ReactionRateFile(url: URL(fileURLWithPath: path)) }
        return ReactionRateFile(
            url: directory.appending(path: StoreLocation.reverseDomainName, directoryHint: .isDirectory)
                .appending(path: "reaction-rates.json")
        )
    }

    /// The file's form: a version, then one object for each day and site.
    private struct FileContents: Codable {
        var version = 1
        var days: [Day]

        struct Day: Codable {
            var day: String
            var site: String
            var seen: Int
            var given: [String: Int]
        }

        init(_ tally: ReactionRateTally) {
            days = tally.entries.map { entry in
                Day(
                    day: entry.day.description, site: entry.site.rawValue, seen: entry.seen,
                    given: Dictionary(uniqueKeysWithValues: entry.given.map { ($0.key.rawValue, $0.value) })
                )
            }
        }

        /// What the file holds. A day, site or reaction this version does not know is
        /// left out of what is read.
        var tally: ReactionRateTally {
            ReactionRateTally(entries: days.compactMap { day in
                guard let calendarDay = CalendarDay(day.day), let site = ExternalReaction.Site(rawValue: day.site) else { return nil }
                let given = Dictionary(
                    day.given.compactMap { key, value in ExternalReaction(rawValue: key).map { ($0, value) } },
                    uniquingKeysWith: +
                )
                return ReactionRateTally.Entry(day: calendarDay, site: site, seen: day.seen, given: given)
            })
        }
    }
}
