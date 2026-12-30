// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import Observation

/// The choosing of a button's reactions from the registry: what is chosen so far, what
/// may still be, what the choice would change in the store, and the giving of it.
///
/// A person whose store is as it was made starts with nothing chosen, at the
/// templates; taking one, or choosing every reaction themselves, leads to the
/// entries. Anyone else starts at the entries with what their button has. Nothing is
/// changed in the store until `apply()`, which leads to the card: the button as a
/// person may show it to others. A set someone else told, by a link or by text a
/// person copied, is offered the same way: chosen, and given only by `apply()`.
@MainActor
@Observable
final class ReactionPicker {
    /// Where the choosing is: at the sets made beforehand, at the registry's entries,
    /// or done, at the card of the button as it now is.
    enum Stage: Equatable {
        case templates, entries, card
    }

    /// A cell of the button as it would be.
    struct Cell: Identifiable, Equatable {
        let reaction: Reaction
        /// The chosen entry the cell is, or nil for a reaction that stays whatever is
        /// chosen: one that holds items, or that the person made or renamed.
        let entry: ReactionRegistry.Entry?

        var id: ReactionID { reaction.id }
    }

    let catalog: ReactionCatalog
    /// The page a set's address is on, or nil while none is published.
    let pageAddress: URL?
    private(set) var stage: Stage = .entries
    /// The entries chosen, in the order they were, which is the button's.
    private(set) var chosen: [ReactionRegistry.Entry] = []
    /// The set someone else told that is offered, while what is chosen is still what
    /// was taken from it.
    private(set) var offered: ReactionSet?
    var searchText = ""
    private var isWaitingForInitialCounts = false
    var isLoadingCounts: Bool { !catalog.countsLoaded }

    init(catalog: ReactionCatalog, pageAddress: URL? = ReactionSet.publishedPageAddress) {
        self.catalog = catalog
        self.pageAddress = pageAddress
        begin()
    }

    /// Starts the choosing again from the store as it is now.
    func begin() {
        catalog.reload()
        isWaitingForInitialCounts = isLoadingCounts
        searchText = ""
        offered = nil
        if storeIsUntouched {
            chosen = []
            stage = .templates
        } else {
            chosen = ReactionSet(of: catalog.buttonReactions).entries
            stage = .entries
        }
    }

    /// Whether the store is as it was made: the standard reactions and no others, with
    /// nothing in them. Then nobody has chosen its reactions yet.
    var storeIsUntouched: Bool {
        !isLoadingCounts && catalog.reactions == Reaction.standard && catalog.reactions.allSatisfy { itemCount(of: $0) == 0 }
    }

    private func itemCount(of reaction: Reaction) -> Int {
        catalog.itemCounts[reaction.id] ?? 0
    }

    /// What giving the store these entries would change.
    private func change(choosing entries: [ReactionRegistry.Entry]) -> ReactionSetChange? {
        guard !isLoadingCounts else { return nil }
        return ReactionSetChange(
            applying: ReactionSet(entries: entries), to: catalog.reactions + catalog.externalReactions, itemCount: itemCount(of:)
        )
    }

    /// What giving the store the chosen entries would change.
    private var change: ReactionSetChange? { change(choosing: chosen) }

    // MARK: - Choosing

    func isChosen(_ entry: ReactionRegistry.Entry) -> Bool {
        chosen.contains(entry)
    }

    /// Whether an entry not yet chosen can be: with it, the button still has room for
    /// everything chosen beside what stays, and no other reaction keeps its title. An
    /// entry the store already has takes room too, from an entry the store would gain.
    func canChoose(_ entry: ReactionRegistry.Entry) -> Bool {
        !isChosen(entry) && change(choosing: chosen + [entry])?.omitted.isEmpty == true
    }

    /// Chooses an entry, or takes it back if it is chosen.
    func toggle(_ entry: ReactionRegistry.Entry) {
        offered = nil
        if let index = chosen.firstIndex(of: entry) {
            chosen.remove(at: index)
        } else if canChoose(entry) {
            chosen.append(entry)
        }
    }

    /// Chooses the first entry a search found, if it can be chosen, and ends the
    /// search: what Return does in the search field.
    func chooseFirstFound() {
        guard let first = found?.first, canChoose(first) else { return }
        offered = nil
        chosen.append(first)
        searchText = ""
    }

    /// Takes a template: its entries are chosen in place of whatever was, as many as
    /// the button has room for, and the choosing goes on at the entries.
    func take(_ template: ReactionTemplate) {
        choose(template.set.entries)
        offered = nil
        stage = .entries
    }

    /// Chooses these entries in place of whatever was, as many as the button has room for.
    private func choose(_ entries: [ReactionRegistry.Entry]) {
        chosen = []
        for entry in entries where canChoose(entry) {
            chosen.append(entry)
        }
    }

    /// Leaves the templates to choose every reaction oneself.
    func chooseFreely() {
        stage = .entries
    }

    func showTemplates() {
        searchText = ""
        offered = nil
        stage = .templates
    }

    // MARK: - A set someone else told

    /// Offers a set someone else told: its entries are chosen in place of whatever
    /// was, as many as the button has room for, and the choosing goes on at the
    /// entries. The store is given nothing. Returns whether there was anything to
    /// offer: not a set with no entry of the registry.
    @discardableResult
    func offer(_ set: ReactionSet) -> Bool {
        guard !set.entries.isEmpty else { return false }
        searchText = ""
        if !isLoadingCounts { choose(set.entries) }
        offered = set
        stage = .entries
        return true
    }

    func countsDidLoad() {
        guard isWaitingForInitialCounts, !isLoadingCounts else { return }
        isWaitingForInitialCounts = false
        if let offered {
            choose(offered.entries)
        } else {
            begin()
        }
    }

    /// The set that addresses the application was opened with offer: the first that
    /// tells a set with an entry of the registry. Nil when none does, and then the
    /// choosing is not opened, nor one that is open put aside.
    static func setOffered(by addresses: [URL]) -> ReactionSet? {
        addresses.lazy.compactMap { ReactionSet(applicationAddress: $0) }.first { !$0.entries.isEmpty }
    }

    /// Offers the set that the text on a pasteboard tells: a link to a button, or its
    /// code. Returns whether it told one.
    @discardableResult
    func offerSet(from pasteboard: NSPasteboard = .general) -> Bool {
        guard let text = pasteboard.string(forType: .string), let set = ReactionSet(text: text) else { return false }
        return offer(set)
    }

    /// What is said of the set offered: what kind of button it is, that nothing is
    /// changed yet, and what of it is not here.
    private func prompt(offering set: ReactionSet) -> String {
        var sentences = [String(localized: "\(ReactionStyle(of: set).title), a button shared with you. Nothing changes until you use it.", bundle: .module)]
        let missing = set.entries.count - chosen.count
        if missing > 0 {
            sentences.append(missing == 1 ? String(localized: "One of its reactions has no room on yours.", bundle: .module) : String(localized: "\(missing) of its reactions have no room on yours.", bundle: .module))
        }
        if set.customCount > 0 {
            sentences.append(
                set.customCount == 1
                    ? String(localized: "One more was made by hand, and a link does not tell those.", bundle: .module)
                    : String(localized: "\(set.customCount) more were made by hand, and a link does not tell those.", bundle: .module)
            )
        }
        return sentences.joined(separator: " ")
    }

    /// Whether an entry is one a person is encouraged to begin with: Like or Love,
    /// until the button has a way to approve.
    func isSuggested(_ entry: ReactionRegistry.Entry) -> Bool {
        Self.suggestedIdentifiers.contains(entry.id) && !chosen.contains { $0.meaning == .approval } && canChoose(entry)
    }

    static let suggestedIdentifiers: Set<ReactionID> = ["thumbs-up", "heart"]

    // MARK: - What is shown

    /// The entries a search found, or nil while nothing is searched for.
    var found: [ReactionRegistry.Entry]? {
        searchText.trimmingCharacters(in: .whitespaces).isEmpty ? nil : ReactionRegistry.search(searchText)
    }

    /// The entries shown before any search, under their meanings: the common ones, and
    /// any other that is chosen, so it can be seen and taken back.
    var sections: [(meaning: ReactionMeaning, entries: [ReactionRegistry.Entry])] {
        ReactionMeaning.allCases.map { meaning in
            (meaning, ReactionRegistry.entries.filter { $0.meaning == meaning && ($0.isCommon || isChosen($0)) })
        }
    }

    /// The button as it would be: the chosen entries first, then the reactions that
    /// stay whatever is chosen. None while nothing is chosen.
    var cells: [Cell] {
        guard !chosen.isEmpty, let change else { return [] }
        let standing = chosen.filter { !change.omitted.contains($0) }
        return change.order.enumerated().compactMap { index, identifier in
            // An identifier of the order is a reaction the store has, or an entry it gains.
            let entry = index < standing.count ? standing[index] : nil
            guard let reaction = catalog.reaction(identifier) ?? entry?.reaction,
                  !reaction.isArchiveOnly
            else { return nil }
            return Cell(reaction: reaction, entry: entry)
        }
    }

    /// How many more reactions the button has room for.
    var remainingCount: Int {
        max(0, Reaction.maximumCount - cells.count)
    }

    /// Whether nothing more can be chosen.
    var isFull: Bool {
        chosen.isEmpty ? !ReactionRegistry.common.contains(where: canChoose) : remainingCount == 0
    }

    /// What a person is encouraged to do next.
    var prompt: String {
        if stage == .templates {
            return String(localized: "Take a set as it is, change it afterwards, or choose every reaction yourself.", bundle: .module)
        }
        if stage == .card {
            return String(localized: "This is your button as others may see it. It tells which reactions you chose and how many you made yourself, and names none of those.", bundle: .module)
        }
        if isLoadingCounts { return String(localized: "Loading reaction counts…", bundle: .module) }
        if let offered { return prompt(offering: offered) }
        if isFull { return String(localized: "The button is full. Take one off to put another on.", bundle: .module) }
        if chosen.isEmpty { return String(localized: "Start with how you say yes: Like, Love, or both.", bundle: .module) }
        let remaining = remainingCount == 1 ? String(localized: "One more fits.", bundle: .module) : String(localized: "\(remainingCount) more fit.", bundle: .module)
        if !chosen.contains(where: { $0.meaning == .approval }) {
            return String(localized: "Most buttons have a Like or a Love. Yours does not have to. \(remaining)", bundle: .module)
        }
        if chosen.allSatisfy({ $0.meaning == .approval }) {
            return String(localized: "Now what else would you reach for? A way to say no, a feeling, something to keep for later. \(remaining)", bundle: .module)
        }
        return String(localized: "The first is where the clipboard shortcut saves. \(remaining)", bundle: .module)
    }

    /// What Use These Reactions would do, said for people.
    var summary: String {
        guard !isLoadingCounts else { return "" }
        guard !chosen.isEmpty else {
            return storeIsUntouched
                ? String(localized: "Until you choose, the button has \(Self.list(Reaction.standard.map(\.title))).", bundle: .module)
                : String(localized: "Choose at least one reaction.", bundle: .module)
        }
        guard let change, !change.isEmpty else { return String(localized: "The button already has these reactions.", bundle: .module) }
        var sentences: [String] = []
        if !change.added.isEmpty {
            sentences.append(change.added.count == 1 ? String(localized: "Adds 1 reaction.", bundle: .module) : String(localized: "Adds \(change.added.count) reactions.", bundle: .module))
        }
        if !change.removed.isEmpty {
            sentences.append(
                change.removed.count == 1 ? String(localized: "Removes 1 that holds nothing.", bundle: .module) : String(localized: "Removes \(change.removed.count) that hold nothing.", bundle: .module)
            )
        }
        let staying = cells.filter { $0.entry == nil }.map(\.reaction.title)
        if !staying.isEmpty {
            sentences.append(staying.count == 1 ? String(localized: "\(staying[0]) stays.", bundle: .module, comment: "One reaction is not removed") : String(localized: "\(Self.list(staying)) stay.", bundle: .module, comment: "Several reactions are not removed; a list of their names"))
        }
        if sentences.isEmpty { sentences.append(String(localized: "Puts them in this order.", bundle: .module)) }
        return sentences.joined(separator: " ")
    }

    /// Names as a sentence lists them: "A", "A and B", "A, B and C".
    static func list(_ names: [String]) -> String {
        guard names.count > 1 else { return names.first ?? "" }
        return String(localized: "\(names.dropLast().joined(separator: ", ")) and \(names[names.count - 1])", bundle: .module, comment: "The end of a list of reaction names: “A, B and C”")
    }

    // MARK: - Giving

    /// Whether there is something to give the store: an entry is chosen, and the
    /// store would be changed.
    var canApply: Bool {
        !chosen.isEmpty && change?.isEmpty == false
    }

    /// Gives the store the chosen reactions and goes on to the card. Returns whether
    /// it was done; if not, the catalog's `lastProblem` says why.
    @discardableResult
    func apply() -> Bool {
        guard canApply, catalog.apply(ReactionSet(entries: chosen)) != nil else { return false }
        offered = nil
        chosen = buttonSet.entries
        stage = .card
        return true
    }

    // MARK: - The card

    /// The button's reactions as they are told: the registry's entries among them and
    /// a count of the rest. What the card draws.
    var buttonSet: ReactionSet {
        ReactionSet(of: catalog.reactions)
    }

    /// Whether the card can be gone to without giving the store anything: what is
    /// chosen is what the button has.
    var canShowCard: Bool {
        stage != .card && !chosen.isEmpty && change?.isEmpty == true
    }

    func showCard() {
        guard canShowCard else { return }
        offered = nil
        stage = .card
    }

    /// Leaves the card to choose again, from what the button has.
    func showEntries() {
        chosen = buttonSet.entries
        searchText = ""
        stage = .entries
    }

    /// The address the button's set is told by, or nil while no page is published.
    var address: URL? {
        pageAddress.map { buttonSet.address(onPageAt: $0) }
    }

    /// Puts the card on a pasteboard as a picture. Returns whether it was done.
    @discardableResult
    func copyPicture(to pasteboard: NSPasteboard = .general) -> Bool {
        guard let data = ReactionCard.pngData(of: buttonSet, symbolStyle: catalog.symbolStyle, pageAddress: pageAddress) else {
            return false
        }
        pasteboard.clearContents()
        return pasteboard.setData(data, forType: .png)
    }

    /// Puts the set's address on a pasteboard, as an address and as text. Returns
    /// whether it was done: not while no page is published.
    @discardableResult
    func copyAddress(to pasteboard: NSPasteboard = .general) -> Bool {
        guard let address else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects([address as NSURL, address.absoluteString as NSString])
    }

    /// Formats the button's `ReactionSet` as a Discord-ready message and copies it to `pasteboard`.
    @discardableResult
    func copyForDiscord(to pasteboard: NSPasteboard = .general) -> Bool {
        let text = buttonSet.discordSummary(pageAddress: pageAddress)
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }
}
