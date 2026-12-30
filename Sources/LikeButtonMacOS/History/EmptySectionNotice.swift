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
        title: String(localized: "Nothing here yet", bundle: .module),
        symbolName: "tray",
        description: String(localized: "Drag an image, a link, a file or text onto the floating button, or put a file into a reaction's folder.", bundle: .module),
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
            return String(localized: "The folder your items are kept in could not be read (\(reason)). Check its permissions in Finder, or choose another folder in Settings.", bundle: .module)
        }
        let named = folders.sorted { $0.key < $1.key }.map { "“\($0.key)” (\($0.value))" }
        switch named.count {
        case 0: return nil
        case 1: return String(localized: "\(named[0]) could not be read, so its items are not shown. Check its permissions in Finder.", bundle: .module)
        default:
            return String(localized: "\(named.count) folders could not be read, so their items are not shown: \(named.joined(separator: ", ")). Check their permissions in Finder.", bundle: .module)
        }
    }

    private static func nothingSaved(of kind: ItemKind) -> String {
        switch kind {
        case .images: String(localized: "No images yet", bundle: .module)
        case .videos: String(localized: "No videos yet", bundle: .module)
        case .links: String(localized: "No links yet", bundle: .module)
        case .text: String(localized: "No text yet", bundle: .module)
        case .files: String(localized: "No other files yet", bundle: .module)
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
                        title: String(localized: "\(reaction.title) could not be read", bundle: .module),
                        symbolName: "exclamationmark.lock",
                        description: Self.unreadable([reaction.folderName: reason]) ?? description,
                        folderReaction: reaction
                    )
                    return
                }
            default:
                // Any other section may hold items of a folder that could not be read.
                self.init(title: String(localized: "Some items could not be read", bundle: .module), symbolName: "exclamationmark.lock", description: description, folderReaction: nil)
                return
            }
        }
        switch section {
        case .all:
            self = buttonVisible ? .ofEverything : .withButtonHidden
        case .products:
            self.init(
                title: String(localized: "No products yet", bundle: .module),
                symbolName: "bag",
                description: String(localized: "Products saved from web stores are listed here, under any reaction.", bundle: .module),
                folderReaction: nil
            )
        case .incomplete:
            self.init(
                title: String(localized: "No incomplete saves", bundle: .module),
                symbolName: "checkmark.circle",
                description: String(localized: "Captures with missing, expired, or retrying media appear here so nothing fails silently.", bundle: .module),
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
                    title: String(localized: "Nothing under \(reaction.title) yet", bundle: .module),
                    symbolName: "tray",
                    description: String(localized: "\(external.localizedRecordTitle) are recorded here from a browser with the extension, unless their record is turned off in the Site Recording pane of Settings.", bundle: .module),
                    folderReaction: nil
                )
            } else {
                self.init(
                    title: String(localized: "Nothing under \(reaction.title) yet", bundle: .module),
                    symbolName: "tray",
                    description: buttonVisible
                        ? String(localized: "Drag an image, a link, a file or text onto \(reaction.title) on the floating button, or put a file into its folder.", bundle: .module)
                        : LocalSave.instruction(buttonVisible: false, reaction: reaction.title),
                    folderReaction: reaction
                )
            }
        case .group:
            self.init(
                title: String(localized: "Nothing in this group yet", bundle: .module),
                symbolName: "square.stack",
                description: String(localized: "What its reactions record is listed here, as each is given on its site.", bundle: .module),
                folderReaction: nil
            )
        case .kind(let kind):
            self.init(
                title: Self.nothingSaved(of: kind),
                symbolName: kind.symbolName,
                description: String(localized: "Whatever is saved of this kind is listed here, under any reaction.", bundle: .module),
                folderReaction: nil
            )
        case .site(let name):
            self.init(
                title: String(localized: "Nothing from \(name)", bundle: .module),
                symbolName: "globe",
                description: String(localized: "Whatever is saved from a page of this site is listed here.", bundle: .module),
                folderReaction: nil
            )
        case .smartSearch:
            self.init(
                title: String(localized: "No matching items", bundle: .module),
                symbolName: "magnifyingglass",
                description: String(localized: "No saved items match this smart search right now.", bundle: .module),
                folderReaction: nil
            )
        case .rediscover:
            self.init(
                title: String(localized: "Nothing to rediscover yet", bundle: .module),
                symbolName: "sparkles.rectangle.stack",
                description: String(localized: "Older high-signal saves from prior months appear here once your archive matures.", bundle: .module),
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
