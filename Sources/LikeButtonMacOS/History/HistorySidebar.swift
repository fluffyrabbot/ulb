// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import SwiftUI

struct HistorySidebar: View {
    @Bindable var history: History
    var onEditReactions: () -> Void = {
        NSApplication.shared.sendAction(#selector(ApplicationController.showReactions), to: nil, from: nil)
    }
    /// The reaction a drag of the history's items is over.
    @State private var dropTarget: ReactionID?
    /// Whether every site is listed, rather than those with the most items.
    @State private var showsEverySite = false

    /// How many sites are listed until a person asks for all of them.
    static let siteLimit = 8

    /// The sites the sidebar lists: all of them when asked for, else those with the
    /// most items. The site whose items the window shows is listed whatever its
    /// place, and stays listed when its last item is gone, so the section a person is
    /// looking at does not leave the sidebar under them.
    static func sites(shownOf sites: [HistorySite], everySite: Bool, section: HistorySection) -> [HistorySite] {
        var shown = everySite ? sites : Array(sites.prefix(siteLimit))
        if case .site(let name) = section, !shown.contains(where: { $0.name == name }) {
            shown.append(sites.first { $0.name == name } ?? HistorySite(name: name, itemCount: 0))
        }
        return shown
    }

    /// The kinds the sidebar lists: those with an item, as Photos lists the kinds of
    /// media it has. The kind whose items the window shows stays listed when its last
    /// item is gone, for the reason a site does.
    static func kinds(shownWith itemCount: (ItemKind) -> Int, section: HistorySection) -> [ItemKind] {
        ItemKind.allCases.filter { itemCount($0) > 0 || section == .kind($0) }
    }

    /// What marks the reaction a drag is over, as the Finder marks a folder.
    static var dropHighlight: some View {
        RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 2).padding(.horizontal, 10)
    }

    /// Whether a drag is over a reaction's row, as a drop destination reports it.
    private func isDropTarget(_ reaction: Reaction) -> Binding<Bool> {
        Binding(
            get: { dropTarget == reaction.id },
            set: { isOver in
                if isOver { dropTarget = reaction.id } else if dropTarget == reaction.id { dropTarget = nil }
            }
        )
    }

    /// Whether the sidebar's Review command can start a review for `section`.
    /// For the currently displayed section, respects active search filtering.
    static func canReview(_ section: HistorySection, in history: History) -> Bool {
        if section == history.section {
            return !history.visibleItems.isEmpty
        }
        return history.count(in: section) > 0
    }

    /// The command, in a section's menu, that goes through its items one at a time.
    private func reviewButton(of section: HistorySection) -> some View {
        Button(String(localized: "Review", bundle: .module)) { history.beginReview(of: section) }
            .disabled(!Self.canReview(section, in: history))
    }

    var body: some View {
        List(selection: Binding<HistorySection?>(
            get: { history.section },
            set: { if let section = $0 { history.section = section } }
        )) {
            Label(String(localized: "All Items", bundle: .module), systemImage: "tray.full")
                .badge(history.count(in: .all))
                .tag(HistorySection.all)
                .contextMenu { reviewButton(of: .all) }
            if history.count(in: .products) > 0 || history.section == .products {
                Label(String(localized: "Products", bundle: .module), systemImage: "bag")
                    .badge(history.count(in: .products))
                    .tag(HistorySection.products)
                    .contextMenu { reviewButton(of: .products) }
            }
            if history.count(in: .incomplete) > 0 || history.section == .incomplete {
                Label(String(localized: "Incomplete Saves", bundle: .module), systemImage: "exclamationmark.triangle")
                    .badge(history.count(in: .incomplete))
                    .tag(HistorySection.incomplete)
                    .contextMenu { reviewButton(of: .incomplete) }
            }
            Section {
                if history.savedSmartSearches.isEmpty {
                    Button {
                        history.beginNewSmartSearch(fromCurrentState: false)
                    } label: {
                        Label(String(localized: "New Smart Search…", bundle: .module), systemImage: "plus.magnifyingglass")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("sidebar-new-smart-search")
                } else {
                    ForEach(history.savedSmartSearches) { smartSearch in
                        Label(smartSearch.name, systemImage: smartSearch.symbolName)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .badge(history.count(in: .smartSearch(smartSearch.id)))
                            .tag(HistorySection.smartSearch(smartSearch.id))
                            .contextMenu {
                                reviewButton(of: .smartSearch(smartSearch.id))
                                Divider()
                                Button(String(localized: "Edit Smart Search…", bundle: .module)) {
                                    history.beginEditSmartSearch(smartSearch)
                                }
                                Button(String(localized: "Delete", bundle: .module, comment: "Verb, or the name of the Delete key"), role: .destructive) {
                                    history.deleteSmartSearch(id: smartSearch.id)
                                }
                            }
                    }
                }
            } header: {
                HStack {
                    Text(String(localized: "Smart Searches", bundle: .module))
                    Spacer()
                    Button {
                        history.beginNewSmartSearch(fromCurrentState: false)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help(String(localized: "New Smart Search", bundle: .module))
                    .accessibilityLabel(String(localized: "New Smart Search", bundle: .module))
                }
            }
            Section {
                ForEach(history.reactions) { reaction in
                    let boundDestination = history.webhooks?.boundDestination(for: reaction, in: history.store)
                    Label {
                        HStack(spacing: 5) {
                            Text(reaction.title)
                            if boundDestination != nil {
                                Image(systemName: "paperplane.fill")
                                    .imageScale(.small)
                                    .foregroundStyle(Color.accentColor)
                                    .accessibilityHidden(true)
                            }
                        }
                    } icon: {
                        ReactionFaceView(catalog: history.catalog, reaction: reaction, side: 16)
                    }
                        .badge(history.count(in: .reaction(reaction.id)))
                        // The whole row takes the drop, not only its words.
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .help(boundDestination.map { String(localized: "Saves locally and sends to \($0.name)", bundle: .module) } ?? reaction.title)
                        .onDrop(of: [History.draggedItemsType], isTargeted: isDropTarget(reaction)) { providers in
                            HistoryActions.move(itemsDraggedIn: providers, to: reaction, in: history)
                        }
                        .listRowBackground(dropTarget == reaction.id ? Self.dropHighlight : nil)
                        .tag(HistorySection.reaction(reaction.id))
                        .contextMenu {
                            reviewButton(of: .reaction(reaction.id))
                            Divider()
                            Button(String(localized: "Edit Reactions…", bundle: .module)) { onEditReactions() }
                            Button(String(localized: "Show in Finder", bundle: .module)) {
                                history.desktop.revealInFinder([history.store.folder(of: reaction)])
                            }
                        }
                }
            } header: {
                HStack {
                    Text(String(localized: "Reactions", bundle: .module))
                    Spacer()
                    Button(action: onEditReactions) { Image(systemName: "slider.horizontal.3") }
                        .buttonStyle(.borderless)
                        .help(String(localized: "Edit Reactions", bundle: .module))
                        .accessibilityLabel(String(localized: "Edit Reactions", bundle: .module))
                }
            }
            let externalReactions = history.catalog.externalReactions
            if !externalReactions.isEmpty {
                // What was reacted to on a site, with the site's own control. No item is
                // dropped here: the site is where such a reaction is given. A row dropped
                // on another shows the two as one group.
                Section(String(localized: "Given Elsewhere", bundle: .module)) {
                    ExternalReactionRows(history: history)
                }
            }
            let kinds = Self.kinds(shownWith: { history.count(in: .kind($0)) }, section: history.section)
            if !kinds.isEmpty {
                Section(String(localized: "Kinds", bundle: .module)) {
                    ForEach(kinds, id: \.self) { kind in
                        Label(kind.title, systemImage: kind.symbolName)
                            .badge(history.count(in: .kind(kind)))
                            .tag(HistorySection.kind(kind))
                            .contextMenu { reviewButton(of: .kind(kind)) }
                    }
                }
            }
            let sites = history.sites
            if !sites.isEmpty {
                Section(String(localized: "Sources", bundle: .module)) {
                    ForEach(Self.sites(shownOf: sites, everySite: showsEverySite, section: history.section)) { site in
                        Label { Text(site.name) } icon: { SiteTile(name: site.name) }
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .badge(site.itemCount)
                            .tag(HistorySection.site(site.name))
                            .help(site.name)
                            .contextMenu { reviewButton(of: .site(site.name)) }
                    }
                    if sites.count > Self.siteLimit {
                        Button(showsEverySite ? String(localized: "Show Fewer", bundle: .module) : String(localized: "Show All \(sites.count)", bundle: .module)) { showsEverySite.toggle() }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .font(.callout)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }
}
