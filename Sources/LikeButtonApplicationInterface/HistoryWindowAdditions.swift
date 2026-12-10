// SPDX-License-Identifier: MIT

import Foundation
import SwiftUI

/// A sheet a private build has the History window present.
public struct HistorySheet: Identifiable, Sendable {
    public let id = UUID()
    /// Whether the sheet may stay; the window asks when the license changes and closes
    /// a sheet that answers false.
    public let isAvailable: @MainActor @Sendable () -> Bool
    public let content: @MainActor @Sendable () -> AnyView

    public init<Content: View>(
        whileAvailable isAvailable: @escaping @MainActor @Sendable () -> Bool = { true },
        @ViewBuilder content: @escaping @MainActor @Sendable () -> Content
    ) {
        self.isAvailable = isAvailable
        self.content = { AnyView(content()) }
    }
}

/// A command a private build adds to the History window. The window shows it where
/// its placement says, for as long as it is available, and knows nothing else of it.
public struct HistoryCommand: Identifiable, Sendable {
    /// Where the application shows a command.
    public enum Placement: Sendable {
        /// A button of the History window's toolbar.
        case toolbar
        /// An entry of the menu under the toolbar's Review button.
        case reviewMenu
        /// An entry of the Vaults menu of the application's menu bar item. The History
        /// window is shown before the command is performed.
        case vaultsMenu
    }

    /// Names the command among all commands; also its accessibility identifier.
    public let id: String
    public let title: String
    /// The name of the system image a button shows for the command.
    public let systemImage: String
    /// What a button says of the command when the pointer rests on it.
    public let help: String
    public let placement: Placement
    /// The key that, pressed with Command in the History window, performs the command.
    public let keyEquivalent: Character?
    public let isAvailable: @MainActor @Sendable (any HistoryWindowContext) -> Bool
    public let perform: @MainActor @Sendable (any HistoryWindowContext) async -> Void

    public init(
        id: String,
        title: String,
        systemImage: String,
        help: String = "",
        placement: Placement,
        keyEquivalent: Character? = nil,
        isAvailable: @escaping @MainActor @Sendable (any HistoryWindowContext) -> Bool,
        perform: @escaping @MainActor @Sendable (any HistoryWindowContext) async -> Void
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.help = help
        self.placement = placement
        self.keyEquivalent = keyEquivalent
        self.isAvailable = isAvailable
        self.perform = perform
    }
}

/// What a private build adds to the History window.
public struct HistoryWindowAdditions: Sendable {
    /// In the order a placement shows them.
    public var commands: [HistoryCommand]

    /// Nothing added: the History window of a build of this repository alone.
    public static let none = HistoryWindowAdditions()

    public init(commands: [HistoryCommand] = []) {
        self.commands = commands
    }
}
