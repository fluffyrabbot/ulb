// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import LikeButtonApplicationInterface
import LikeButtonCore

/// The window's model is what a private build's commands and sheets are given of the
/// application (see `HistoryWindowContext`). What the protocol asks for that the model
/// does not already have under the same name is here.
extension History: HistoryWindowContext {
    var contentsGeneration: Int { contents.generation }
    var externalReactions: [Reaction] { catalog.externalReactions }
    var warmMCPServerPort: UInt16? { activeWarmMCPServerPort?() }

    func reaction(_ identifier: ReactionID) -> Reaction? {
        catalog.reaction(identifier)
    }

    func menuTitle(of reaction: Reaction) -> String {
        catalog.menuTitle(of: reaction)
    }

    func item(_ identifier: ItemID) -> Item? {
        index.itemsByID[identifier]
    }

    func title(of identifier: ItemID) -> String? {
        index.titlesByID[identifier]
    }

    func title(of kind: ItemKind) -> String {
        kind.title
    }

    func openURL(_ url: URL) {
        desktop.openURL(url)
    }

    func revealInFinder(_ files: [URL]) {
        desktop.revealInFinder(files)
    }

    func chooseFolder(startingAt directory: URL?) -> URL? {
        desktop.chooseFolder(directory)
    }

    func switchStore(to vault: NamedVault) {
        onSwitchVault?(vault)
    }

    func noteWarmMCPServerChanged() {
        onWarmMCPServerChanged?()
    }
}
