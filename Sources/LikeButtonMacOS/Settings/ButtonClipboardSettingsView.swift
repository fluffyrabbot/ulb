// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonCore
import SwiftUI

/// The Button & Clipboard pane: what a click on the floating button does, whether it opens
/// in a row or a column, how reactions are drawn, the clipboard shortcut, and whether copy
/// origins are noted.
struct ButtonClipboardSettingsView: View {
    @Bindable var catalog: ReactionCatalog
    @Bindable var clickController: ClickController
    @Bindable var buttonOrientation: OrientationController
    @Bindable var clipboardOrigin: ClipboardOriginController
    /// Whether the system let the application have the keys that save the clipboard.
    var isClipboardShortcutAvailable = true

    /// What the pane says of noting where the clipboard came from.
    static let clipboardOriginNote = "Include the source app when you save from the clipboard. If the extension can read the page, include its address too. Nothing you copy is read or kept until you save it."

    /// The keys that save the clipboard under the first reaction, as a menu writes them.
    static let clipboardShortcutTitle = "⌃⌥⌘L"

    /// What the pane says of those keys: what they do, or, when the system did not let
    /// the application have them, that they do nothing here and what does it in their place.
    /// It names no cause: the system gives no reason, and another application that has
    /// the same keys is not one, since a press then reaches both.
    static func clipboardShortcutNote(isAvailable: Bool) -> String {
        isAvailable
            ? "Under the first reaction, from any application."
            : "The system refused these keys, so they do nothing here. Save Clipboard As in the menu bar item saves it all the same."
    }

    var body: some View {
        Form {
            Section("Floating button") {
                Picker("Clicking the button", selection: $clickController.clickAction) {
                    ForEach(ClickAction.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("The button opens", selection: $buttonOrientation.orientation) {
                    ForEach(Orientation.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker(selection: $catalog.symbolStyle) {
                    ForEach(SymbolStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                } label: {
                    Text("Show reactions as")
                    Text("On the button, in menus, in History and in the browser.")
                }
                .pickerStyle(.segmented)
            }
            Section("Clipboard") {
                LabeledContent {
                    Text(Self.clipboardShortcutTitle)
                        .accessibilityLabel("Control-Option-Command-L")
                        .foregroundStyle(isClipboardShortcutAvailable ? .primary : .secondary)
                } label: {
                    Text("Save the clipboard")
                    Text(Self.clipboardShortcutNote(isAvailable: isClipboardShortcutAvailable))
                }
                Toggle(isOn: $clipboardOrigin.isNoting) {
                    Text("Note where copies come from")
                    Text(Self.clipboardOriginNote)
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
