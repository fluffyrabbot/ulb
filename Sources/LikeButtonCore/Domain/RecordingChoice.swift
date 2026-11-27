// SPDX-License-Identifier: MIT

import Foundation

/// What a person has chosen of the record of external reactions: whether any is kept
/// at all, and which are left out; and whether the posts seen are counted beside them. Everything is recorded until they choose otherwise:
/// the application is for keeping what one reacts to, and what is given with a site's
/// own control is part of that.
public struct RecordingChoice: Equatable, Sendable {
    /// Whether anything is recorded: the one switch over all the others. Off, it stops
    /// every record and leaves each reaction's own switch as it was, so turning it on
    /// again brings back what was chosen.
    public var isRecording: Bool
    /// The identifiers of the external reactions whose own switch is off, in order.
    /// One this version does not know is one a later version kept, and stays.
    public private(set) var excludedIdentifiers: [String]
    /// Whether the posts seen on sites are counted, for the rate of reactions given to
    /// them (see `ReactionRateTally`). Apart from the record, and off until the person
    /// turns it on: it counts what they look at, not what they keep.
    public var countsPostsSeen: Bool

    /// Everything recorded and nothing counted: how the choice stands until a person makes one.
    public static let everything = RecordingChoice()

    /// Records only the given external reactions, excluding all others.
    public static func recording(only included: [ExternalReaction], countsPostsSeen: Bool = false) -> RecordingChoice {
        let allowed = Set(included)
        let excluded = ExternalReaction.allCases.filter { !allowed.contains($0) }.map(\.rawValue)
        return RecordingChoice(isRecording: true, excludedIdentifiers: excluded, countsPostsSeen: countsPostsSeen)
    }

    public init(isRecording: Bool = true, excludedIdentifiers: [String] = [], countsPostsSeen: Bool = false) {
        self.isRecording = isRecording
        self.excludedIdentifiers = Set(excludedIdentifiers).sorted()
        self.countsPostsSeen = countsPostsSeen
    }

    /// Whether an external reaction's own switch is on, whatever the one over all says.
    public func includes(_ external: ExternalReaction) -> Bool {
        !excludedIdentifiers.contains(external.rawValue)
    }

    /// Turns an external reaction's own switch on or off.
    public mutating func setIncluded(_ external: ExternalReaction, _ isIncluded: Bool) {
        var excluded = Set(excludedIdentifiers)
        if isIncluded {
            excluded.remove(external.rawValue)
        } else {
            excluded.insert(external.rawValue)
        }
        excludedIdentifiers = excluded.sorted()
    }

    /// Whether an external reaction is recorded: its own switch and the one over all
    /// are both on.
    public func records(_ external: ExternalReaction) -> Bool {
        isRecording && includes(external)
    }

    /// The external reactions whose own switch is on, in their order.
    public var included: [ExternalReaction] {
        ExternalReaction.allCases.filter(includes)
    }

    /// The external reactions that are recorded, in their order.
    public var recorded: [ExternalReaction] {
        ExternalReaction.allCases.filter(records)
    }
}
