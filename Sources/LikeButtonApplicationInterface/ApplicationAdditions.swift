// SPDX-License-Identifier: MIT

import LikeButtonCore
import LikeButtonHost

/// What a private build adds to the application: the capabilities its searches, exports
/// and Model Context Protocol servers ask for, the store commands it runs besides the
/// application's own, the commands and sheets of its History window, and the permissions
/// in System Settings its capabilities need, which Getting Started asks for.
///
/// It is given at the composition root (`runApplication(makeAdditions:)`), and is made
/// of nothing but what the `MIT` modules declare, so that a private build links none of
/// the application's own code to make it. The open build adds nothing.
public struct ApplicationAdditions: Sendable {
    public var capabilities: ProCapabilities
    public var storeCommands: [AdditionalStoreCommand]
    public var historyWindow: HistoryWindowAdditions
    /// In the order Getting Started shows them.
    public var permissions: [SettingsPermission]

    public static let none = ApplicationAdditions()

    public init(
        capabilities: ProCapabilities = .openSource,
        storeCommands: [AdditionalStoreCommand] = [],
        historyWindow: HistoryWindowAdditions = .none,
        permissions: [SettingsPermission] = []
    ) {
        self.capabilities = capabilities
        self.storeCommands = storeCommands
        self.historyWindow = historyWindow
        self.permissions = permissions
    }
}
