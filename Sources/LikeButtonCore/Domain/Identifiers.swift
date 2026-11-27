// SPDX-License-Identifier: MIT

import Foundation

private struct RawStringCodingKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init?(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue: Int) {
        nil
    }
}

/// Shared string-backed identifier conformances for domain IDs serialized as bare JSON strings and dictionary keys.
public protocol StringIdentifier:
    RawRepresentable, Hashable, Comparable, Codable, CodingKeyRepresentable, Sendable, CustomStringConvertible, ExpressibleByStringLiteral
where RawValue == String, StringLiteralType == String {
    init(rawValue: String)
}

extension StringIdentifier {
    public init(_ rawValue: String) {
        self.init(rawValue: rawValue)
    }

    public init(stringLiteral value: String) {
        self.init(rawValue: value)
    }

    public var isEmpty: Bool { rawValue.isEmpty }
    public var description: String { rawValue }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var codingKey: any CodingKey {
        RawStringCodingKey(stringValue: rawValue)!
    }

    public init?(codingKey: any CodingKey) {
        self.init(rawValue: codingKey.stringValue)
    }
}

/// Stable identifier of a reaction folder (for example `"heart"` or `"x-like"`).
public struct ReactionID: StringIdentifier {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}

/// Stable relative identifier of a stored item (`"<reactionFolder>/<fileName>"`).
public struct ItemID: StringIdentifier {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}

/// Stable identifier of a visual reaction group (for example `"group-..."`).
public struct ReactionGroupID: StringIdentifier {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}
