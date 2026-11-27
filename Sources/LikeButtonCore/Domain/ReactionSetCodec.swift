// SPDX-License-Identifier: MIT

import Foundation

extension ReactionSet {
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

    // MARK: - Page addresses

    /// The address of the web page that draws a set from its code, or nil while the
    /// page is not published. Until it is, no address of a set is offered.
    public static let publishedPageAddress: URL? = nil

    /// What comes before a set's code in the part of an address after `#`.
    static let addressFragmentPrefix = "set="

    /// The address a set is told by: the page's, with the set's code after `#`. That
    /// part of an address is not sent to the page's server, so the set is drawn by
    /// the reader's own browser and told to nobody else.
    public func address(onPageAt page: URL) -> URL {
        guard var components = URLComponents(url: page, resolvingAgainstBaseURL: false) else { return page }
        components.fragment = Self.addressFragmentPrefix + code
        return components.url ?? page
    }

    /// The set an address tells, or nil when it tells none.
    public init?(address: URL) {
        guard let fragment = URLComponents(url: address, resolvingAgainstBaseURL: false)?.fragment,
              fragment.hasPrefix(Self.addressFragmentPrefix)
        else { return nil }
        self.init(code: String(fragment.dropFirst(Self.addressFragmentPrefix.count)))
    }

    // MARK: - Offering a set to the application

    /// The scheme of the addresses the application answers. A page offers a set to
    /// the application by a link to such an address.
    public static let applicationScheme = "universal-like-button"
    /// What an address of the application that offers a set has for its host.
    static let applicationAddressHost = "set"

    /// The address that has the application offer this set to the person:
    /// `universal-like-button://set/1.0.1.2.3.4.5` for the standard set.
    public var applicationAddress: String {
        "\(Self.applicationScheme)://\(Self.applicationAddressHost)/\(code)"
    }

    /// The set an address of the application offers, or nil when it offers none.
    public init?(applicationAddress: URL) {
        guard let components = URLComponents(url: applicationAddress, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == Self.applicationScheme,
              components.host == Self.applicationAddressHost,
              components.path.hasPrefix("/")
        else { return nil }
        self.init(code: String(components.path.dropFirst()))
    }

    /// The longest text a set is looked for in, in characters: a code at its longest
    /// and an address before it.
    static let maximumTextLength = maximumCodeLength + 1024

    /// The set that text a person copied tells: a code by itself, the page's address
    /// with a code after `#`, or an address of the application. The space around it
    /// is left out. Nil when the text tells no set.
    public init?(text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= Self.maximumTextLength else { return nil }
        if let set = ReactionSet(code: text) {
            self = set
        } else if let address = URL(string: text), let set = ReactionSet(applicationAddress: address) ?? ReactionSet(address: address) {
            self = set
        } else {
            return nil
        }
    }
}
