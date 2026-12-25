// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore

/// What the window says in place of the items of a section that has none: what is
/// missing, and how something comes to be there.
struct EmptySectionNotice: Equatable {
    let title: String
    let symbolName: String
    let description: String
    /// The reaction whose folder the notice offers to show; nil when it speaks of no
    /// one folder, or of one that nothing is put into by hand.
    let folderReaction: Reaction?

    /// The notice of a history with nothing in it, and of a section no longer known.
    static let ofEverything = EmptySectionNotice(
        title: "Nothing here yet",
        symbolName: "tray",
        description: "Drag an image, a link, a file or text onto the floating button, or put a file into a reaction's folder.",
        folderReaction: nil
    )

    private static var withButtonHidden: EmptySectionNotice {
        EmptySectionNotice(
            title: ofEverything.title,
            symbolName: ofEverything.symbolName,
            description: LocalSave.instruction(buttonVisible: false),
            folderReaction: nil
        )
    }

    /// What is said of folders of the store that could not be read when it was last read
    /// (`StoreSnapshot.unreadableFolders`): which, why, and what to do; nil when none.
    static func unreadable(_ folders: [String: String]) -> String? {
        if let reason = folders[""] {
            return "The folder your items are kept in could not be read (\(reason)). Check its permissions in Finder, or choose another folder in Settings."
        }
        let named = folders.sorted { $0.key < $1.key }.map { "“\($0.key)” (\($0.value))" }
        switch named.count {
        case 0: return nil
        case 1: return "\(named[0]) could not be read, so its items are not shown. Check its permissions in Finder."
        default:
            return "\(named.count) folders could not be read, so their items are not shown: \(named.joined(separator: ", ")). Check their permissions in Finder."
        }
    }

    /// - Parameters:
    ///   - reaction: gives the reaction of an identifier, as a catalog does.
    ///   - unreadableFolders: the folders that could not be read, whose emptiness is not
    ///     of nothing having been saved.
    init(
        of section: HistorySection, buttonVisible: Bool = true, unreadableFolders: [String: String] = [:],
        reaction: (ReactionID) -> Reaction?
    ) {
        if let description = Self.unreadable(unreadableFolders) {
            switch section {
            case .reaction(let identifier):
                if let reaction = reaction(identifier), let reason = unreadableFolders[reaction.folderName] {
                    self.init(
                        title: "\(reaction.title) could not be read",
                        symbolName: "exclamationmark.lock",
                        description: Self.unreadable([reaction.folderName: reason]) ?? description,
                        folderReaction: reaction
                    )
                    return
                }
            default:
                // Any other section may hold items of a folder that could not be read.
                self.init(title: "Some items could not be read", symbolName: "exclamationmark.lock", description: description, folderReaction: nil)
                return
            }
        }
        switch section {
        case .all:
            self = buttonVisible ? .ofEverything : .withButtonHidden
        case .products:
            self.init(
                title: "No products yet",
                symbolName: "bag",
                description: "Products saved from web stores are listed here, under any reaction.",
                folderReaction: nil
            )
        case .incomplete:
            self.init(
                title: "No incomplete saves",
                symbolName: "checkmark.circle",
                description: "Captures with missing, expired, or retrying media appear here so nothing fails silently.",
                folderReaction: nil
            )
        case .reaction(let identifier):
            guard let reaction = reaction(identifier) else {
                self = buttonVisible ? .ofEverything : .withButtonHidden
                return
            }
            if let external = reaction.externalIdentifier.flatMap(ExternalReaction.init(rawValue:)) {
                // Given on the site, not here: there is nothing to drag and no folder to fill.
                self.init(
                    title: "Nothing under \(reaction.title) yet",
                    symbolName: "tray",
                    description: "\(external.recordTitle) are recorded here from a browser with the extension, unless their record is turned off in the Site Recording pane of Settings.",
                    folderReaction: nil
                )
            } else {
                self.init(
                    title: "Nothing under \(reaction.title) yet",
                    symbolName: "tray",
                    description: buttonVisible
                        ? "Drag an image, a link, a file or text onto \(reaction.title) on the floating button, or put a file into its folder."
                        : LocalSave.instruction(buttonVisible: false, reaction: reaction.title),
                    folderReaction: reaction
                )
            }
        case .group:
            self.init(
                title: "Nothing in this group yet",
                symbolName: "square.stack",
                description: "What its reactions record is listed here, as each is given on its site.",
                folderReaction: nil
            )
        case .kind(let kind):
            self.init(
                title: "No \(kind.title.lowercased()) yet",
                symbolName: kind.symbolName,
                description: "Whatever is saved of this kind is listed here, under any reaction.",
                folderReaction: nil
            )
        case .site(let name):
            self.init(
                title: "Nothing from \(name)",
                symbolName: "globe",
                description: "Whatever is saved from a page of this site is listed here.",
                folderReaction: nil
            )
        case .smartSearch:
            self.init(
                title: "No matching items",
                symbolName: "magnifyingglass",
                description: "No saved items match this smart search right now.",
                folderReaction: nil
            )
        case .rediscover:
            self.init(
                title: "Nothing to rediscover yet",
                symbolName: "sparkles.rectangle.stack",
                description: "Older high-signal saves from prior months appear here once your archive matures.",
                folderReaction: nil
            )
        }
    }

    private init(title: String, symbolName: String, description: String, folderReaction: Reaction?) {
        self.title = title
        self.symbolName = symbolName
        self.description = description
        self.folderReaction = folderReaction
    }
}

/// Pending work takes precedence over any empty state from the previous
/// section or query. Once settled, offer an action that can change this result.
enum EmptyHistoryContent: Equatable {
    case loading
    case search(String)
    case visualFilter
    case entityFilter
    case section(EmptySectionNotice)

    @MainActor
    static func forHistory(_ history: History) -> Self? {
        guard history.visibleItems.isEmpty else { return nil }
        if history.isQueryPending || history.searchDraft != history.searchText || !history.catalog.countsLoaded { return .loading }
        if !history.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .search(history.searchText)
        }
        if history.hasActiveVisualFilter { return .visualFilter }
        if history.hasActiveEntityFilter { return .entityFilter }
        return .section(EmptySectionNotice(
            of: history.section, buttonVisible: history.isButtonVisible,
            unreadableFolders: history.contents.unreadableFolders, reaction: history.catalog.reaction
        ))
    }
}
