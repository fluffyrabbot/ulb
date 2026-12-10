// SPDX-License-Identifier: MIT

import Foundation

/// What a check of a site's page found: how far it got toward a reaction control the
/// record can use.
///
/// The browser's site scripts look over a page they are in, a few times after it opens
/// and on the post the pointer rests on, while a reaction given on that site is
/// recorded. A site that changes its pages leaves its script finding less than it did,
/// and reactions given there go unrecorded; the checks are how that shows.
public enum SiteCheckFinding: String, Codable, Sendable, CaseIterable {
    /// No post was found on the page.
    case nothing
    /// Posts were found, but in none of them a control the record can read.
    case post
    /// A control was found in a post and read: whether its reaction is given, and what
    /// it is given to. The record works there.
    case control
}

/// How the checks of one site's pages have gone since a control was last found there.
///
/// A day counts against the site when the checks of that day found posts without a
/// control. A day on which they found no post at all counts only once a control has
/// been found on the site before: a person who is signed out, or who only opens pages
/// without posts, has no control to find, and nothing about the site has changed.
public struct SiteCheckRecord: Equatable, Sendable {
    /// The last day a control was found on the site.
    public private(set) var lastFound: CalendarDay?
    /// The days after `lastFound` whose checks found posts but no control, in order.
    public private(set) var postDays: [CalendarDay]
    /// The days after `lastFound` whose checks found no post at all, in order.
    public private(set) var emptyDays: [CalendarDay]

    /// How many days must count against a site before it is shown as not found.
    public static let daysBeforeNotFound = 3
    /// The most days of each kind kept: a year's.
    static let maximumDays = 366

    public init(lastFound: CalendarDay? = nil, postDays: [CalendarDay] = [], emptyDays: [CalendarDay] = []) {
        self.lastFound = lastFound
        self.postDays = []
        self.emptyDays = []
        for day in postDays { note(.post, on: day) }
        for day in emptyDays { note(.nothing, on: day) }
    }

    /// Adds what a check found on `day`. A check of a day no later than the last a
    /// control was found changes nothing.
    public mutating func note(_ finding: SiteCheckFinding, on day: CalendarDay) {
        if let lastFound, day <= lastFound { return }
        switch finding {
        case .control:
            lastFound = day
            postDays.removeAll()
            emptyDays.removeAll()
        case .post:
            guard !postDays.contains(day) else { return }
            emptyDays.removeAll { $0 == day }
            postDays = Self.adding(day, to: postDays)
        case .nothing:
            guard !postDays.contains(day), !emptyDays.contains(day) else { return }
            emptyDays = Self.adding(day, to: emptyDays)
        }
    }

    private static func adding(_ day: CalendarDay, to days: [CalendarDay]) -> [CalendarDay] {
        Array((days + [day]).sorted().suffix(maximumDays))
    }

    /// The days that count against the site, in order.
    public var countedDays: [CalendarDay] {
        lastFound == nil ? postDays : (postDays + emptyDays).sorted()
    }

    /// Whether the site is shown as not found: since when, and whether posts were found.
    public var notFound: SiteNotFound.Evidence? {
        let counted = countedDays
        guard counted.count >= Self.daysBeforeNotFound, let first = counted.first else { return nil }
        return SiteNotFound.Evidence(since: first, postsFound: !postDays.isEmpty)
    }
}

/// A site whose checks have not found a control the record can use, on enough days to
/// say so: reactions given there may not be recorded, most likely because the site
/// changed its pages.
public struct SiteNotFound: Equatable, Sendable {
    public var site: ExternalReaction.Site
    public var evidence: Evidence

    public struct Evidence: Equatable, Sendable {
        /// The first day that counted against the site.
        public var since: CalendarDay
        /// Whether posts were found on the site's pages, only no control in them.
        public var postsFound: Bool

        public init(since: CalendarDay, postsFound: Bool) {
            self.since = since
            self.postsFound = postsFound
        }
    }

    public init(site: ExternalReaction.Site, evidence: Evidence) {
        self.site = site
        self.evidence = evidence
    }

    /// The sites of `records` shown as not found, among `sites`, in the order of `sites`.
    public static func among(
        _ sites: [ExternalReaction.Site], in records: [ExternalReaction.Site: SiteCheckRecord]
    ) -> [SiteNotFound] {
        sites.compactMap { site in
            records[site]?.notFound.map { SiteNotFound(site: site, evidence: $0) }
        }
    }
}

extension RecordingChoice {
    /// The sites on which some reaction is recorded, in their order: the sites checked.
    public var recordedSites: [ExternalReaction.Site] {
        let recorded = Set(recorded.map(\.site))
        return ExternalReaction.Site.allCases.filter(recorded.contains)
    }
}
