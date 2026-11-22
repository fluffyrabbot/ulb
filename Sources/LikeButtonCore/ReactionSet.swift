import Foundation

/// The reactions of a button, as they can be told to anyone else: the entries of the
/// registry among them, in the button's order, and how many more the person made
/// themselves. What a person named is never part of a set, only that it is there.
///
/// A set is what a person chooses when a button's reactions are chosen for them to
/// start with, and what `ItemStore.apply(_:)` gives a store.
public struct ReactionSet: Equatable, Sendable {
    /// The entries of the registry in the set, each once, in the button's order.
    public let entries: [ReactionRegistry.Entry]
    /// How many reactions of the button are the person's own, and so no entry.
    public let customCount: Int

    /// A set of these entries. An entry listed again is left out, and a count below
    /// nothing is none.
    public init(entries: [ReactionRegistry.Entry], customCount: Int = 0) {
        var seen = Set<Int>()
        self.entries = entries.filter { seen.insert($0.number).inserted }
        self.customCount = max(0, customCount)
    }

    /// The set a store's reactions are: those of the button that are entries of the
    /// registry, and the count of the rest. The records of external reactions are not
    /// the button's, and are left out.
    public init(of reactions: [Reaction]) {
        let own = reactions.filter { !$0.isExternal }
        let entries = own.compactMap(ReactionRegistry.entry(of:))
        self.init(entries: entries, customCount: own.count - entries.count)
    }

    /// The reactions a new store starts with.
    public static let standard = ReactionSet(entries: Reaction.standard.compactMap { ReactionRegistry.entry(identifiedBy: $0.id) })

    // MARK: - Code

    /// The version of the code this version writes, and the only one it reads.
    public static let codeVersion = 1
    /// The longest code that is read, in characters. One a button's reactions are
    /// written as is far shorter, and one of every entry of the registry is within it.
    public static let maximumCodeLength = 1024
    /// The most digits a number of a code may have.
    static let maximumCodeFieldLength = 9

    /// The set as text short enough for a web address: the code's version, the count
    /// of the person's own reactions and the numbers of the entries, in order, each in
    /// decimal digits and with a dot between them. The standard set is `1.0.1.2.3.4.5`.
    public var code: String {
        ([Self.codeVersion, customCount] + entries.map(\.number)).map(String.init).joined(separator: ".")
    }

    /// The set a code stands for; nil for text that is no code, or is one of another
    /// version. A number no entry has is one a later version gave out, and is left
    /// out of what is read; a number written again counts once.
    public init?(code: String) {
        guard code.count <= Self.maximumCodeLength else { return nil }
        let fields = code.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count >= 2 else { return nil }
        var numbers: [Int] = []
        for field in fields {
            guard !field.isEmpty, field.count <= Self.maximumCodeFieldLength,
                  field.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(field)
            else { return nil }
            numbers.append(number)
        }
        guard numbers[0] == Self.codeVersion else { return nil }
        self.init(entries: numbers.dropFirst(2).compactMap(ReactionRegistry.entry(numbered:)), customCount: numbers[1])
    }
}
