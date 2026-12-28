// SPDX-License-Identifier: MIT

import Foundation

// MARK: - Named Multi-Vault Workspaces

/// First-class named archive folder workspace switchable from the menu bar.
public struct NamedVault: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var directoryPath: String
    public var defaultMCPPackName: String?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        directoryPath: String,
        defaultMCPPackName: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = cleanName.isEmpty ? URL(fileURLWithPath: directoryPath).lastPathComponent : cleanName
        self.directoryPath = StoreLocation.comparablePath(of: URL(fileURLWithPath: directoryPath, isDirectory: true))
        if let rawPack = defaultMCPPackName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawPack.isEmpty {
            self.defaultMCPPackName = MCPContextPack.normalizedSlug(rawPack)
        } else {
            self.defaultMCPPackName = nil
        }
        self.createdAt = createdAt
    }

    public var directoryURL: URL {
        URL(fileURLWithPath: directoryPath, isDirectory: true)
    }
}
