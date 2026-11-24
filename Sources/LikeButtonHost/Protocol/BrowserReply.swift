import Foundation
import LikeButtonCore

/// Host state carried on every `BrowserReply`, keeping browser switches and caches in sync.
package struct HostState: Codable, Sendable, Equatable {
    /// Names the reactions and how they are drawn as they are now. It differs from an
    /// earlier reply's when anything about them changed, so the browser knows to read
    /// them again. Every reply carries it.
    package var revision: String
    /// The identifiers of the external reactions the application records, in order:
    /// those whose own switch is on, while the one over all is. Every reply carries
    /// it, so the browser, which keeps no setting of its own, knows what to report.
    package var recordedExternalReactions: [String]
    /// Whether the application records external reactions at all: the one switch over
    /// all the others. Every reply carries it.
    package var recordsExternalReactions: Bool
    /// The identifiers of the external reactions whose own switch is on, in order,
    /// whatever the one over all says. Every reply carries it, with that switch.
    package var includedExternalReactions: [String]
    /// Whether the application counts the posts seen on sites, for the rate of
    /// reactions given to them. Every reply carries it; it is off until the person
    /// turns it on.
    package var countsPostsSeen: Bool
    /// Whether the reaction bar in the browser is laid out in a row or a column. Every
    /// reply carries it.
    package var reactionBarOrientation: Orientation
    /// Whether the application notes where the clipboard's contents came from, and so
    /// takes word of a copy made on a page. Every reply of an application that can note
    /// it carries it, and it is off until the person turns it on; a host with no
    /// application beside it sends none.
    package var notesClipboardOrigin: Bool?

    package init(
        revision: String = "",
        recordedExternalReactions: [String] = [],
        recordsExternalReactions: Bool = true,
        includedExternalReactions: [String] = [],
        countsPostsSeen: Bool = false,
        reactionBarOrientation: Orientation = .horizontal,
        notesClipboardOrigin: Bool? = nil
    ) {
        self.revision = revision
        self.recordedExternalReactions = recordedExternalReactions
        self.recordsExternalReactions = recordsExternalReactions
        self.includedExternalReactions = includedExternalReactions
        self.countsPostsSeen = countsPostsSeen
        self.reactionBarOrientation = reactionBarOrientation
        self.notesClipboardOrigin = notesClipboardOrigin
    }
}

/// A reaction as a browser shows it.
package struct BrowserReaction: Codable, Sendable, Equatable {
    package var id: String
    package var title: String
    /// The reaction's emoji, or a dot when it has none. Earlier extensions drew this.
    package var symbol: String
    /// What a menu that shows text alone says for the reaction: its emoji and title when
    /// reactions are drawn as emoji, else its title.
    package var menuTitle: String
    /// What to draw in place of `symbol`, as a `data:` address: the reaction's icon as
    /// SVG, or its picture as PNG. Nil when its emoji is what is drawn.
    package var picture: String?

    package init(id: String, title: String, symbol: String, menuTitle: String, picture: String? = nil) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.menuTitle = menuTitle
        self.picture = picture
    }
}

/// The application's answer to a browser request.
package struct BrowserReply: Codable, Sendable, Equatable {
    package var ok: Bool
    /// The reactions to offer, in answer to `list-reactions` when the revision changed.
    package var reactions: [BrowserReaction]?
    /// What was stored, in answer to `save`: `image`, `file` (a video), `link` or `text`.
    /// In answer to `record-external-reaction` it is what the record kept, in the same
    /// words, or absent when the record already held what the reaction was given to.
    package var saved: String?
    /// How many items were moved to the Trash, in answer to `withdraw-external-reaction`.
    package var removed: Int?
    package var error: String?
    /// Current host revision and setting flags.
    package var state: HostState?

    package init(
        ok: Bool,
        reactions: [BrowserReaction]? = nil,
        saved: String? = nil,
        removed: Int? = nil,
        error: String? = nil,
        state: HostState? = nil
    ) {
        self.ok = ok
        self.reactions = reactions
        self.saved = saved
        self.removed = removed
        self.error = error
        self.state = state
    }

    package static func failure(_ error: BrowserRequestError) -> BrowserReply {
        BrowserReply(ok: false, error: error.message)
    }
}
