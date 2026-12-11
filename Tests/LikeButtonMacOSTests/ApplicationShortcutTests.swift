import AppKit
import Testing
import LikeButtonCore
import LikeButtonHost
@testable import LikeButtonMacOS

/// The keys the application answers itself, having no main menu to carry them.
@MainActor
@Suite struct ApplicationShortcutTests {
    private func keyDown(_ characters: String, modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0
        ))
    }

    /// Every view of a kind in a view, itself included.
    private func views<Kind: NSView>(_ kind: Kind.Type, in view: NSView) -> [Kind] {
        ((view as? Kind).map { [$0] } ?? []) + view.subviews.flatMap { views(kind, in: $0) }
    }

    /// Lets a window take up what changed.
    private func settle(_ window: NSWindow) async throws {
        for _ in 0..<8 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test func commandCommaOpensTheSettingsAndCommandWClosesAWindow() throws {
        #expect(ApplicationShortcut(try keyDown(",", modifiers: .command)) == .showSettings)
        #expect(ApplicationShortcut(try keyDown("w", modifiers: .command)) == .closeWindow)
        // Caps Lock is not part of a shortcut, and makes the letter a capital.
        #expect(ApplicationShortcut(try keyDown("W", modifiers: [.command, .capsLock])) == .closeWindow)

        #expect(ApplicationShortcut(try keyDown(",", modifiers: [])) == nil)
        #expect(ApplicationShortcut(try keyDown("w", modifiers: [.command, .shift])) == nil)
        #expect(ApplicationShortcut(try keyDown("w", modifiers: [.command, .option])) == nil)
        #expect(ApplicationShortcut(try keyDown("f", modifiers: .command)) == nil)
    }

    @Test func theEditMenusKeysAreShortcutsWithoutAnEditMenu() throws {
        #expect(ApplicationShortcut(try keyDown("z", modifiers: .command)) == .edit(.undo))
        // Shift makes the letter a capital.
        #expect(ApplicationShortcut(try keyDown("Z", modifiers: [.command, .shift])) == .edit(.redo))
        #expect(ApplicationShortcut(try keyDown("x", modifiers: .command)) == .edit(.cut))
        #expect(ApplicationShortcut(try keyDown("c", modifiers: .command)) == .edit(.copy))
        #expect(ApplicationShortcut(try keyDown("v", modifiers: .command)) == .edit(.paste))
        #expect(ApplicationShortcut(try keyDown("a", modifiers: .command)) == .edit(.selectAll))

        #expect(ApplicationShortcut(try keyDown("c", modifiers: [])) == nil)
        #expect(ApplicationShortcut(try keyDown("c", modifiers: [.command, .option])) == nil)
        #expect(ApplicationShortcut(try keyDown("A", modifiers: [.command, .shift])) == nil)
        #expect(ApplicationShortcut(try keyDown("v", modifiers: .control)) == nil)
    }

    /// A text that records what it is asked to do, so that no test touches the clipboard.
    private final class RecordingText: NSTextView {
        var performed: [Selector] = []
        override func cut(_ sender: Any?) { performed.append(#selector(NSText.cut(_:))) }
        override func copy(_ sender: Any?) { performed.append(#selector(NSText.copy(_:))) }
        override func paste(_ sender: Any?) { performed.append(#selector(NSText.paste(_:))) }
        override func selectAll(_ sender: Any?) { performed.append(#selector(NSText.selectAll(_:))) }
    }

    @Test func eachEditReachesTheTextBeingEditedAndOnlyThat() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let text = RecordingText(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        window.contentView?.addSubview(text)

        // Nothing is being edited: every key is left to whatever else answers it.
        #expect(window.firstResponder === window)
        for edit in ApplicationShortcut.TextEdit.allCases { #expect(!window.perform(edit)) }
        #expect(text.performed.isEmpty)

        #expect(window.makeFirstResponder(text))
        for edit in [ApplicationShortcut.TextEdit.cut, .copy, .paste, .selectAll] { #expect(window.perform(edit)) }
        #expect(text.performed == [
            #selector(NSText.cut(_:)), #selector(NSText.copy(_:)), #selector(NSText.paste(_:)), #selector(NSText.selectAll(_:)),
        ])
        // With nothing to take back the keys are still the text's.
        #expect(window.perform(.undo))
        #expect(window.perform(.redo))
        #expect(text.performed.count == 4)
    }

    @Test func inAReactionsNameTheKeysSelectTakeBackAndMakeAgain() async throws {
        let temporary = try TemporaryStore()
        try temporary.store.prepareReactions()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let clickController = ClickController(preferences: preferences, captureController: CaptureController(store: temporary.store))
        let window = SettingsWindow(catalog: catalog, clickController: clickController) { BrowserIntegration.Installation() }
        window.pane = .reactions
        try await settle(window)
        let content = try #require(window.contentView)
        let name = try #require(views(NSTextField.self, in: content).first { $0.isEditable })
        #expect(name.stringValue == "Like")
        #expect(window.makeFirstResponder(name))
        let editor = try #require(name.currentEditor() as? NSTextView)
        editor.selectedRange = NSRange(location: 4, length: 0)

        #expect(window.perform(.selectAll))
        #expect(editor.selectedRange == NSRange(location: 0, length: 4))

        editor.insertText("Adore", replacementRange: editor.selectedRange)
        #expect(name.stringValue == "Adore")
        try await settle(window)
        #expect(window.perform(.undo))
        #expect(name.stringValue == "Like")
        #expect(window.perform(.redo))
        #expect(name.stringValue == "Adore")
        // Nothing was named anew by any of it: a name is kept when its field is left.
        #expect(catalog.reactions.first?.title == "Like")
    }

    /// The history answers Command-A and Command-Z itself while its items have the
    /// keyboard, and gives them up to the search field while that has it.
    @Test func inTheHistoryTheKeysAreTheSearchFieldsOnlyWhileItIsEdited() async throws {
        let temporary = try TemporaryStore()
        for (index, text) in ["apple pie", "apple tart", "cherry cake"].enumerated() {
            try temporary.store.save(
                Capture(content: .text(text)), reaction: Reaction.standard[0], method: .clipboard,
                date: Date(timeIntervalSince1970: 1_800_000_000 + Double(index) * 60)
            )
        }
        let history = History(store: temporary.store)
        await history.waitUntilShown()
        let window = HistoryWindow(history: history)
        try await settle(window)
        #expect(!(window.firstResponder is NSText))
        for edit in ApplicationShortcut.TextEdit.allCases { #expect(!window.perform(edit)) }

        try pressKey("f", modifiers: .command, in: window)
        let field = try #require(window.searchField)
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.insertText("apple", replacementRange: editor.selectedRange)
        try await settle(window)
        editor.selectedRange = NSRange(location: 5, length: 0)
        let selectedBefore = history.selectedItems.count

        #expect(window.perform(.selectAll))
        #expect(editor.selectedRange == NSRange(location: 0, length: 5))
        #expect(history.selectedItems.count == selectedBefore)
        #expect(history.searchText == "apple")
    }
}
