// SPDX-License-Identifier: MIT

import Foundation

/// What a save is of. Every item is one file of one save, and saves of one subject are
/// shown together: a post liked and later bookmarked, a picture saved under two
/// reactions, a page kept twice.
public enum SubjectKey: Hashable, Sendable {
    /// A post, video, repository, pin or message a site names, by the site and the
    /// site's own key for it (see `ExternalReaction.Subject`).
    case named(ExternalReaction.Site, String)
    /// A page, by its address in one form.
    case address(String)
    /// A picture or file, by what it holds.
    case content(ContentDigest)
    /// An item nothing else identifies: its own subject.
    case item(ItemID)

    /// The subject of an item. The record of a reaction given on a site is of what the
    /// reaction was given to, and so is anything saved from that thing's own page. A link
    /// is of the page it leads to. Anything else is of what it holds when `contentDigest`
    /// says what that is, and otherwise of itself.
    public init(of item: Item, contentDigest: ContentDigest? = nil) {
        if let recorded = ExternalReaction.recordedSubject(of: item) {
            self = .named(recorded.reaction.site, recorded.subject.key)
            return
        }
        if item.provenance.method == .offlineSnapshot,
           let address = item.provenance.sourceURL ?? item.provenance.pageURL {
            if let named = ExternalSiteDescriptor.subject(at: address, namingOnlyItsOwnPage: true) {
                self = .named(named.site, named.subject.key)
                return
            }
            self = .address(ImportDeduplicator.canonicalURLString(for: address))
            return
        }
        let namingAddresses: [URL]
        switch item.payload {
        case .link(let address): namingAddresses = [address]
        case .image, .file, .text: namingAddresses = [item.provenance.pageURL, item.provenance.sourceURL].compactMap { $0 }
        }
        for address in namingAddresses {
            if let named = ExternalSiteDescriptor.subject(at: address, namingOnlyItsOwnPage: true) {
                self = .named(named.site, named.subject.key)
                return
            }
        }
        if case .link(let address) = item.payload {
            self = .address(ImportDeduplicator.canonicalURLString(for: address))
        } else if let contentDigest {
            self = .content(contentDigest)
        } else {
            self = .item(item.id)
        }
    }
}

extension ExternalSiteDescriptor {
    /// What an address names on any site reactions are recorded on, with the site.
    ///
    /// A repository's address goes on naming it under every page of the repository, which
    /// is right for a star and wrong for a file saved from one of those pages. With
    /// `namingOnlyItsOwnPage`, a repository is named by its own address alone.
    public static func subject(
        at address: URL, namingOnlyItsOwnPage: Bool = false
    ) -> (site: ExternalReaction.Site, subject: ExternalReaction.Subject)? {
        guard let web = WebURL(address) else { return nil }
        let parts = address.pathComponents.filter { $0 != "/" }
        for descriptor in all {
            guard let subject = descriptor.parseSubject(web.host, parts, address) else { continue }
            if namingOnlyItsOwnPage, descriptor.site == .gitHub, parts.count != 2 { return nil }
            return (descriptor.site, subject)
        }
        return nil
    }
}
