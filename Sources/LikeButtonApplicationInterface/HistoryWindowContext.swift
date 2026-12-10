// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// The History window as what a private build adds to it sees it: the store the window
/// shows, what the window holds about that store's items, and what the window can be
/// asked to do. The application's own model of the window is the one implementation;
/// an added command or sheet is given it and nothing else of the application.
///
/// The implementation is observable: a view that reads a member here is drawn again
/// when the member's value changes.
@MainActor
public protocol HistoryWindowContext: AnyObject {
    // MARK: The store shown

    /// Names the store the window shows now. It is another once the person switches
    /// stores, so what was begun under one value is not finished under another.
    var sessionID: UUID { get }
    var store: ItemStore { get }
    /// The store's contents as the window holds them now, read without touching the disk.
    var storeSnapshot: StoreSnapshot { get }
    /// Counts the times the window has read the store's contents anew.
    var contentsGeneration: Int { get }
    /// Counts the times what is indexed about the items has changed.
    var enrichmentGeneration: Int { get }
    /// Says that what is indexed about the items has changed, so the window draws it anew.
    func noteEnrichmentChanged()

    /// Runs `work`, which changes the store's files, once every change begun before it
    /// has ended, and with no other change beside it. Where `changed` answers true for
    /// what `work` returned, the window then reads the store's contents anew.
    ///
    /// - Parameter sessionID: the store the change is meant for; nil means the one shown now.
    /// - Throws: `CancellationError` where the window shows another store by the time
    ///   the change would begin, and whatever `work` throws.
    func changeStore<Value: Sendable>(
        sessionID: UUID?,
        _ work: @escaping @Sendable (ItemStore) async throws -> Value,
        reloadingWhere changed: @escaping @Sendable (Value) -> Bool
    ) async throws -> Value

    // MARK: Reactions and items

    /// The reactions the person files items under, in the order the sidebar lists them.
    var reactions: [Reaction] { get }
    /// The reactions that stand for what the person did on a site.
    var externalReactions: [Reaction] { get }
    func reaction(_ identifier: ReactionID) -> Reaction?
    func reaction(of item: Item) -> Reaction?
    /// A reaction's title as a menu shows it: with its emoji where the person has reactions drawn as emoji.
    func menuTitle(of reaction: Reaction) -> String
    func item(_ identifier: ItemID) -> Item?
    /// The title the window shows for an item.
    func title(of identifier: ItemID) -> String?
    /// What the window calls a kind of item.
    func title(of kind: ItemKind) -> String

    // MARK: What the window does

    /// Selects an item and scrolls to it, leaving a search or a section that hides it.
    func revealItem(_ identifier: ItemID)
    /// Presents a sheet over the window, in place of one presented before.
    func present(_ sheet: HistorySheet)
    /// Reviews `entries` in turn, each with why it is shown again, for as long as
    /// `isAvailable` answers true when the license changes.
    func beginReview(
        rediscovering entries: [RediscoverEntry],
        whileAvailable isAvailable: @escaping @MainActor @Sendable () -> Bool
    )

    // MARK: What the application does

    func openURL(_ url: URL)
    func revealInFinder(_ files: [URL])
    /// Has the person choose a folder, beginning at `startingAt`; nil where they choose none.
    func chooseFolder(startingAt directory: URL?) -> URL?
    /// Has the application show another store, the one `vault` names.
    func switchStore(to vault: NamedVault)
    /// The port the application's local MCP server listens on now, or nil while it does not run.
    var warmMCPServerPort: UInt16? { get }
    /// Says that the local MCP server's settings have changed, so the application
    /// starts, stops or restarts it to match.
    func noteWarmMCPServerChanged()
}
