// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import SwiftUI

/// The window a button's reactions are chosen in. It is a window of its own and not
/// a sheet over Getting Started: it is wider than that window, to show the registry's
/// common entries six to a row.
final class ReactionPickerWindow: NSWindow {
    let picker: ReactionPicker

    init(picker: ReactionPicker) {
        self.picker = picker
        super.init(
            contentRect: NSRect(origin: .zero, size: ReactionPickerView.size),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        title = String(localized: "Choose Reactions", bundle: .module)
        isReleasedWhenClosed = false
        contentViewController = NSHostingController(rootView: ReactionPickerView(picker: picker) { [weak self] in
            self?.close()
        })
        setContentSize(ReactionPickerView.size)
        center()
    }
}

struct ReactionPickerView: View {
    static let size = CGSize(width: 660, height: 640)
    private static let cornerRadius: CGFloat = 8

    @Bindable var picker: ReactionPicker
    let done: () -> Void
    /// What went wrong giving the store the reactions, until the next try.
    @State private var problem: String?
    /// What was last copied from the card, said for people.
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(20)
            Divider()
            Group {
                if picker.stage != .card, picker.isLoadingCounts {
                    ProgressView()
                } else {
                    switch picker.stage {
                    case .templates: templates
                    case .entries: entries
                    case .card: card
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .onChange(of: picker.isLoadingCounts, initial: true) { picker.countsDidLoad() }
        .onChange(of: picker.chosen) { problem = nil }
        .onChange(of: picker.stage) { problem = nil }
    }

    // MARK: - The button as it would be

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(picker.stage == .card ? String(localized: "Your Button", bundle: .module) : String(localized: "Choose Your Reactions", bundle: .module)).font(.title2.weight(.semibold))
                Text(picker.prompt)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if picker.stage != .card, !picker.isLoadingCounts {
                HStack(spacing: 12) {
                    ChosenButtonView(picker: picker)
                    Text(picker.cells.isEmpty ? String(localized: "Nothing chosen yet", bundle: .module) : String(localized: "\(picker.cells.count) of \(Reaction.maximumCount)", bundle: .module))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
    }

    // MARK: - Templates

    private var templates: some View {
        ScrollView {
            VStack(spacing: 8) {
                row(title: String(localized: "Choose My Own", bundle: .module), detail: String(localized: "Start with nothing and pick each reaction.", bundle: .module)) {
                    Image(systemName: "plus.circle")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                } action: {
                    picker.chooseFreely()
                }
                row(title: Self.sharedButtonTitle, detail: String(localized: "Take the button of a link you copied.", bundle: .module)) {
                    Image(systemName: "link.circle")
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                } action: {
                    problem = picker.offerSet() ? nil : Self.noSharedButtonText
                }
                ForEach(ReactionTemplate.all) { template in
                    row(title: template.localizedTitle, detail: nil) {
                        HStack(spacing: 6) {
                            ForEach(template.set.entries) { entry in
                                Image(nsImage: picker.catalog.image(of: entry.reaction, side: 22))
                                    .accessibilityLabel(entry.reaction.title)
                            }
                        }
                    } action: {
                        picker.take(template)
                    }
                }
            }
            .padding(20)
        }
    }

    private func row(
        title: String, detail: String?, @ViewBuilder symbols: () -> some View, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.headline)
                    .frame(width: 150, alignment: .leading)
                symbols()
                if let detail {
                    Text(detail).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: Self.cornerRadius))
            .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    static let sharedButtonTitle = String(localized: "A Shared Button", bundle: .module)
    /// What is said when the clipboard tells no set.
    static let noSharedButtonText = String(localized: "The clipboard holds no link to a button. Copy the link, then try again.", bundle: .module)

    // MARK: - Entries

    private var entries: some View {
        VStack(spacing: 0) {
            HStack {
                TextField(String(localized: "Search all \(ReactionRegistry.entries.count) reactions", bundle: .module), text: $picker.searchText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { picker.chooseFirstFound() }
                Button(String(localized: "Templates…", bundle: .module)) { picker.showTemplates() }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], alignment: .leading, spacing: 8) {
                    if let found = picker.found {
                        ForEach(found) { cell($0) }
                    } else {
                        ForEach(picker.sections, id: \.meaning) { section in
                            Section {
                                ForEach(section.entries) { cell($0) }
                            } header: {
                                Text(section.meaning.localizedTitle)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.top, 6)
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
                if picker.found?.isEmpty == true {
                    Text(String(localized: "No built-in reaction matches that search. You can create a custom reaction in Settings → Reactions.", bundle: .module))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(40)
                }
            }
        }
    }

    private func cell(_ entry: ReactionRegistry.Entry) -> some View {
        let isChosen = picker.isChosen(entry)
        let canChoose = isChosen || picker.canChoose(entry)
        let isSuggested = picker.isSuggested(entry)
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius)
        return Button {
            picker.toggle(entry)
        } label: {
            VStack(spacing: 4) {
                Image(nsImage: picker.catalog.image(of: entry.reaction, side: 28))
                Text(entry.reaction.title)
                    .font(.caption)
                    .lineLimit(1)
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .frame(height: 62)
            .background(isChosen ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.05), in: shape)
            .overlay {
                if isChosen {
                    shape.strokeBorder(Color.accentColor, lineWidth: 2)
                } else if isSuggested {
                    shape.strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                }
            }
            .overlay(alignment: .topTrailing) {
                if isChosen {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                        .padding(4)
                        .accessibilityHidden(true)
                }
            }
            .opacity(canChoose ? 1 : 0.35)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(!canChoose)
        .help(canChoose ? entry.reaction.title : String(localized: "The button has no room for \(entry.reaction.title).", bundle: .module))
        .accessibilityLabel(entry.reaction.title)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    // MARK: - The card

    private var card: some View {
        VStack(spacing: 16) {
            ReactionCardView(set: picker.buttonSet, symbolStyle: picker.catalog.symbolStyle, pageAddress: picker.pageAddress)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
                .accessibilityElement(children: .combine)
            HStack(spacing: 10) {
                Button(String(localized: "Copy Picture", bundle: .module)) {
                    copied = picker.copyPicture() ? String(localized: "The picture is copied.", bundle: .module) : String(localized: "The picture could not be drawn.", bundle: .module)
                }
                Button(String(localized: "Copy Link", bundle: .module)) {
                    copied = picker.copyAddress() ? String(localized: "The link is copied.", bundle: .module) : nil
                }
                .disabled(picker.address == nil)
                Button(String(localized: "Copy for Discord", bundle: .module)) {
                    copied = picker.copyForDiscord() ? String(localized: "The Discord summary is copied.", bundle: .module) : nil
                }
            }
            if picker.address == nil {
                Text(Self.unpublishedText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 30)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// What the card says of its link while no page is published.
    static let unpublishedText = String(localized: "A link to this button will be offered once the page that draws it is published.", bundle: .module)

    // MARK: - Giving

    @ViewBuilder private var footer: some View {
        if picker.stage == .card {
            HStack(spacing: 12) {
                Text(copied ?? "")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Button(String(localized: "Change…", bundle: .module)) {
                    copied = nil
                    picker.showEntries()
                }
                Button(String(localized: "Done", bundle: .module)) { done() }
                    .keyboardShortcut(.defaultAction)
            }
        } else {
            choosingFooter
        }
    }

    private var choosingFooter: some View {
        HStack(spacing: 12) {
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .font(.callout)
            } else {
                Text(picker.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button(String(localized: "Not Now", bundle: .module)) { done() }
                .keyboardShortcut(.cancelAction)
            // Not the default button: Return in the search field chooses what was found.
            if picker.canShowCard {
                Button(String(localized: "Show Card", bundle: .module)) { picker.showCard() }
                    .buttonStyle(.borderedProminent)
            } else {
                Button(String(localized: "Use These Reactions", bundle: .module)) {
                    problem = picker.apply() ? nil : picker.catalog.lastProblem ?? String(localized: "The reactions could not be changed.", bundle: .module)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!picker.canApply)
            }
        }
    }
}

/// The button as it would be with what is chosen: a click on a chosen reaction takes
/// it back, and a reaction that stays whatever is chosen is drawn fainter.
private struct ChosenButtonView: View {
    let picker: ReactionPicker

    private static let cellSide: CGFloat = 40

    var body: some View {
        let cells = picker.cells
        HStack(spacing: 0) {
            ForEach(cells) { cell in
                Button {
                    if let entry = cell.entry { picker.toggle(entry) }
                } label: {
                    Image(nsImage: picker.catalog.image(of: cell.reaction, side: 26))
                        .opacity(cell.entry == nil ? 0.45 : 1)
                        .frame(width: Self.cellSide, height: Self.cellSide)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(cell.entry == nil)
                .help(cell.entry == nil
                    ? String(localized: "\(cell.reaction.title) stays: it holds items, or is your own.", bundle: .module)
                    : String(localized: "Take \(cell.reaction.title) off", bundle: .module))
                .accessibilityLabel(cell.reaction.title)
            }
            ForEach(0..<max(0, Reaction.maximumCount - cells.count), id: \.self) { _ in
                Circle()
                    .strokeBorder(Color.primary.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .frame(width: 24, height: 24)
                    .frame(width: Self.cellSide, height: Self.cellSide)
                    .accessibilityHidden(true)
            }
        }
        .floatingPill(cornerRadius: Self.cellSide / 2)
    }
}
