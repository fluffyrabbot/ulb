// SPDX-License-Identifier: MIT

import Foundation

/// Immutable, never-reused 12-character lowercase alphanumeric identifier for a mounted external root.
///
/// Embedded inside mounted item identifiers (`<reactionFolder>/.mount/<bindingID>/<relative...>`) so
/// mounted occurrences are unambiguously separated from primary in-store files and safely rejected by
/// older builds that only recognize 2-part flat item IDs.
public struct RootBindingID: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public static let length = 12
    private static let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")

    public let rawValue: String
    public var description: String { rawValue }

    public init?(rawValue: String) {
        guard Self.isValid(rawValue) else { return nil }
        self.rawValue = rawValue
    }

    /// Generates a fresh, cryptographically random 12-character lowercase alphanumeric binding ID.
    public static func generate() -> RootBindingID {
        var generator = SystemRandomNumberGenerator()
        let chars = (0..<length).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &generator)] }
        return RootBindingID(rawValue: String(chars))!
    }

    public static func isValid(_ value: String) -> Bool {
        guard value.utf8.count == length else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57)
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let valid = RootBindingID(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid RootBindingID '\(raw)'; expected 12 lowercase ASCII alphanumerics."
            )
        }
        self = valid
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Partition key separating primary store cache entries from mounted root generations so
/// non-current, offline, or re-bound external roots never collide with or prune sibling partitions.
public enum RootPartitionKey: Hashable, Codable, Sendable {
    case primary
    case mounted(bindingID: RootBindingID, generation: UInt64)

    public var bindingID: RootBindingID? {
        switch self {
        case .primary: nil
        case .mounted(let bindingID, _): bindingID
        }
    }

    public var generation: UInt64 {
        switch self {
        case .primary: 0
        case .mounted(_, let generation): generation
        }
    }
}

/// Single authoritative parser, validator, and builder for `ItemID` values across both
/// primary in-store files and mounted external root files.
///
/// Format:
/// - Primary store item: `<reactionFolder>/<relativeComponent...>` (flat items are unchanged: `<reactionFolder>/<fileName>`).
/// - Mounted external root item: `<reactionFolder>/.mount/<bindingID>/<relativeComponent...>`.
public enum ItemLocator: Hashable, Codable, Sendable {
    /// Reserved segment separating a reaction folder from a mounted root's binding identifier.
    /// Dot-prefixed so ordinary directory scans never synthesize a colliding folder name.
    public static let mountSegment = ".mount"

    case primary(reactionFolder: String, relativeComponents: [String])
    case mounted(reactionFolder: String, bindingID: RootBindingID, relativeComponents: [String])

    /// Parses and strictly validates an `ItemID`, rejecting empty segments, traversal segments,
    /// hidden components (other than the canonical `.mount/<bindingID>` prefix), and malformed IDs.
    public init?(itemID: ItemID) {
        self.init(rawValue: itemID.rawValue)
    }

    public init?(rawValue: String) {
        let parts = rawValue.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return nil }
        let reactionFolder = parts[0]
        guard Self.isSafeVisibleComponent(reactionFolder) else { return nil }

        if parts[1] == Self.mountSegment {
            guard parts.count >= 4,
                  let bindingID = RootBindingID(rawValue: parts[2])
            else { return nil }
            let relative = Array(parts[3...])
            guard !relative.isEmpty, relative.allSatisfy(Self.isSafeVisibleComponent) else { return nil }
            self = .mounted(reactionFolder: reactionFolder, bindingID: bindingID, relativeComponents: relative)
            return
        }

        let relative = Array(parts[1...])
        guard !relative.isEmpty, relative.allSatisfy(Self.isSafeVisibleComponent) else { return nil }
        self = .primary(reactionFolder: reactionFolder, relativeComponents: relative)
    }

    public var reactionFolder: String {
        switch self {
        case .primary(let folder, _), .mounted(let folder, _, _): folder
        }
    }

    public var relativeComponents: [String] {
        switch self {
        case .primary(_, let components), .mounted(_, _, let components): components
        }
    }

    /// Relative path inside the reaction folder (for `.primary`) or mounted root (for `.mounted`).
    public var relativePath: String {
        relativeComponents.joined(separator: "/")
    }

    public var fileName: String {
        relativeComponents.last ?? ""
    }

    public var isMounted: Bool {
        if case .mounted = self { return true }
        return false
    }

    public var bindingID: RootBindingID? {
        switch self {
        case .primary: nil
        case .mounted(_, let bindingID, _): bindingID
        }
    }

    /// Canonical `ItemID` string representation.
    public var itemID: ItemID {
        switch self {
        case .primary(let folder, let components):
            ItemID(([folder] + components).joined(separator: "/"))
        case .mounted(let folder, let bindingID, let components):
            ItemID(([folder, Self.mountSegment, bindingID.rawValue] + components).joined(separator: "/"))
        }
    }

    /// Resolves this locator to a verified filesystem URL without following symlinks on any intermediate
    /// directory component or accepting non-regular/non-directory entries.
    package func resolveURL(
        primaryRoot: URL,
        mountedRoot: (RootBindingID) -> URL?,
        requireExisting: Bool = true
    ) throws -> URL {
        let baseDirectory: URL
        switch self {
        case .primary(let folder, _):
            baseDirectory = primaryRoot.appending(path: folder, directoryHint: .isDirectory)
        case .mounted(_, let bindingID, _):
            guard let root = mountedRoot(bindingID) else {
                throw RootOperationError.rootUnavailable(bindingID: bindingID, reason: "Mounted root is not available.")
            }
            baseDirectory = root
        }

        var current = baseDirectory
        let directoryComponents = relativeComponents.dropLast()
        for component in directoryComponents {
            guard Self.isSafeVisibleComponent(component) else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            current = current.appending(path: component, directoryHint: .isDirectory)
        }
        guard let leaf = relativeComponents.last, Self.isSafeVisibleComponent(leaf) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let target = current.appending(path: leaf, directoryHint: .notDirectory)

        try VerifiedPath.ensureDirectory(target.deletingLastPathComponent())
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: target.nativePath)
            guard let type = attributes[.type] as? FileAttributeType,
                  type == .typeRegular || type == .typeDirectory
            else {
                throw CocoaError(.fileReadInvalidFileName)
            }
        } catch CocoaError.fileReadNoSuchFile where !requireExisting {
            // Allowed when callers construct destination URLs before file creation.
        }
        return target
    }

    private static func isSafeVisibleComponent(_ name: String) -> Bool {
        VerifiedPath.isComponent(name) && !name.hasPrefix(".")
    }
}
