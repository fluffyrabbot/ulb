// SPDX-License-Identifier: MIT

import Foundation

/// Errors thrown by the folder-backed `ItemStore` and its storage repositories.
public enum StoreError: Error, Equatable, Sendable {
    case fileNotFound(URL)
    case unknownReaction(ReactionID)
    /// Every name tried for a new item was taken.
    case noFreeName(String)
    /// A reaction's folder would take the name of a folder already there.
    case nameTaken(String)
    /// The store's only reaction cannot be removed.
    case lastReaction
    /// The store is being moved to another folder, and takes nothing until that is done.
    case beingMoved
    /// A file the change depends on is in the cloud and not yet on this computer. It has been
    /// asked for, and the change is refused rather than made from a guess at what it holds.
    case notDownloaded(URL)
    /// Directory enumeration stopped early (unreadable folder or depth limit), so a destructive
    /// operation such as reaction relocation was refused rather than risking un-enumerated files.
    case incompleteEnumeration(String)
    /// A reaction folder still contained un-moved or hidden files after relocation, so moving
    /// the folder to Trash was refused.
    case nonEmptyAfterRelocation(String)
}

extension StoreError: LocalizedError {
    /// What a person is told when the store refuses something.
    public var errorDescription: String? {
        switch self {
        case .fileNotFound(let file): "“\(file.lastPathComponent)” is no longer there."
        case .unknownReaction: "That reaction is no longer there."
        case .noFreeName(let stem): "No name is free for “\(stem)” in its folder."
        case .nameTaken(let name): "A folder named \(name) is already in the store."
        case .lastReaction: "The button needs at least one reaction."
        case .beingMoved: "Your items are being moved to another folder. Try again when that is done."
        case .notDownloaded(let file):
            "“\(file.deletingLastPathComponent().lastPathComponent)” is still downloading from the cloud. Try again in a moment."
        case .incompleteEnumeration(let detail):
            "Could not enumerate every file in the reaction folder safely: \(detail)"
        case .nonEmptyAfterRelocation(let folder):
            "“\(folder)” still contains files that were not relocated, so it was not moved to the Trash."
        }
    }
}
