import AppKit
import Observation
import Testing
import LikeButtonCore
@testable import LikeButtonHost
@testable import LikeButtonMacOS

/// Noting where the clipboard came from, and what a saved clipboard then says.
@MainActor
@Suite struct ClipboardOriginControllerTests {
    private static let notes = SourceApplication(identifier: "com.apple.Notes", name: "Notes")
    private static let chrome = SourceApplication(identifier: "com.google.Chrome", name: "Google Chrome")
    private static let page = URL(string: "https://example.com/essay")!

    /// A controller over a clipboard and preferences of its own, with the application
    /// in front and the time as the test sets them, and a store to save into.
    @MainActor
    private final class Fixture {
        let temporaryStore: TemporaryStore
        let settings: HostSettingsStore
        let pasteboard = NSPasteboard.withUniqueName()
        let captureController: CaptureController
        var inFront: SourceApplication? = ClipboardOriginControllerTests.notes
        var time = Date(timeIntervalSince1970: 1_800_000_000)
        private(set) var controller: ClipboardOriginController!

        init(isNoting: Bool = true) throws {
            temporaryStore = try TemporaryStore()
            settings = temporaryStore.settings
            try settings.mutate { $0.notesClipboardOrigin = isNoting }
            captureController = CaptureController(store: temporaryStore.store)
            copy("what was there before")
            controller = makeController()
            captureController.clipboardOrigin = { [unowned self] in controller.origin(of: $0) }
        }

        func makeController() -> ClipboardOriginController {
            ClipboardOriginController(
                settings: settings, pasteboard: pasteboard,
                frontmostApplication: { [unowned self] in inFront }, now: { [unowned self] in time }
            )
        }

        /// Replaces the clipboard's contents, as copying something new does.
        func copy(_ text: String) {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }

        /// Brings another application to the front, as the workspace tells it.
        func activate(_ application: SourceApplication?) {
            inFront = application
            controller.applicationDidActivate(application)
        }

        func savedClipboard() async throws -> Item {
            #expect(captureController.saveClipboard(pasteboard, under: Reaction.standard[0]) == .saved)
            await captureController.waitForPendingSaves()
            return try #require(try temporaryStore.store.items().first)
        }

        /// Releases the clipboard the test was given.
        func finish() {
            pasteboard.releaseGlobally()
        }
    }

    @Test func nothingIsNotedUntilThePersonTurnsItOn() async throws {
        let fixture = try Fixture(isNoting: false)
        defer { fixture.finish() }
        #expect(!fixture.controller.isNoting)
        fixture.copy("a note")
        fixture.controller.lookAtClipboard()
        #expect(fixture.controller.origin(of: fixture.pasteboard) == nil)

        let item = try await fixture.savedClipboard()
        #expect(item.provenance.method == .clipboard)
        #expect(item.provenance.application == nil)
        #expect(HistoryGrouping.application(of: item) == "Clipboard")
    }

    @Test func aSavedClipboardSaysWhichApplicationItWasCopiedIn() async throws {
        let fixture = try Fixture()
        defer { fixture.finish() }
        fixture.copy("a note")
        let item = try await fixture.savedClipboard()
        #expect(item.payload == .text("a note"))
        #expect(item.provenance.method == .clipboard)
        #expect(item.provenance.application == Self.notes)
        #expect(item.provenance.pageURL == nil)
        #expect(HistoryGrouping.application(of: item) == "Notes")
    }

    @Test func whatWasOnTheClipboardBeforeNotingBeganHasNoOriginOnRecord() async throws {
        let fixture = try Fixture()
        defer { fixture.finish() }
        #expect(fixture.controller.origin(of: fixture.pasteboard) == nil)
        #expect(try await fixture.savedClipboard().provenance.application == nil)
    }

    @Test func aCopyIsNotedWithTheApplicationThatWasInFrontWhenItWasMade() throws {
        let fixture = try Fixture()
        defer { fixture.finish() }
        // Copied in Notes, and another application brought forward before the clipboard was next looked at.
        fixture.copy("from notes")
        fixture.activate(Self.chrome)
        #expect(fixture.controller.origin(of: fixture.pasteboard)?.application == Self.notes)

        fixture.copy("from the browser")
        fixture.controller.lookAtClipboard()
        fixture.activate(Self.notes)
        #expect(fixture.controller.origin(of: fixture.pasteboard)?.application == Self.chrome)
    }

    @Test func aCopyReportedByTheBrowserGivesTheSavedTextItsPageAndPassage() async throws {
        let fixture = try Fixture()
        defer { fixture.finish() }
        fixture.activate(Self.chrome)
        fixture.copy("a passage of the essay")
        fixture.controller.notePageCopy(
            PageCopy(pageURL: Self.page, pageTitle: "An Essay", date: fixture.time.addingTimeInterval(-0.3), application: Self.chrome)
        )

        let item = try await fixture.savedClipboard()
        #expect(item.provenance.application == Self.chrome)
        #expect(item.provenance.pageURL == Self.page)
        #expect(item.provenance.pageTitle == "An Essay")
        #expect(item.provenance.sourceURL?.absoluteString == "https://example.com/essay#:~:text=a%20passage%20of%20the%20essay")
        #expect(HistoryGrouping.site(of: item) == "example.com")
    }

    @Test func aPageIsNotGivenToWhatWasCopiedAfterwardsElsewhere() async throws {
        let fixture = try Fixture()
        defer { fixture.finish() }
        fixture.activate(Self.chrome)
        fixture.copy("a passage of the essay")
        fixture.controller.notePageCopy(PageCopy(pageURL: Self.page, date: fixture.time, application: Self.chrome))
        fixture.activate(Self.notes)
        fixture.time += 30
        fixture.copy("a note of my own")

        let item = try await fixture.savedClipboard()
        #expect(item.provenance.application == Self.notes)
        #expect(item.provenance.pageURL == nil)
        #expect(item.provenance.sourceURL == nil)
    }

    @Test func whatCameFromAnotherDeviceIsNotSaidToBeCopiedInTheApplicationInFront() throws {
        let fixture = try Fixture()
        defer { fixture.finish() }
        fixture.pasteboard.clearContents()
        fixture.pasteboard.setString("from the phone", forType: .string)
        fixture.pasteboard.setData(Data(), forType: ClipboardOriginController.fromAnotherDeviceType)
        #expect(fixture.controller.origin(of: fixture.pasteboard) == ClipboardOrigin())
    }

    @Test func theOriginOfAnotherClipboardIsNotKnown() throws {
        let fixture = try Fixture()
        defer { fixture.finish() }
        fixture.copy("a note")
        let other = temporaryPasteboard([(.string, Data("dragged".utf8))])
        defer { other.releaseGlobally() }
        #expect(fixture.controller.origin(of: other) == nil)
    }

    @Test func turningItOffForgetsTheNoteAndTurningItOnBeginsAgain() throws {
        let fixture = try Fixture()
        defer { fixture.finish() }
        fixture.copy("a note")
        #expect(fixture.controller.origin(of: fixture.pasteboard)?.application == Self.notes)

        nonisolated(unsafe) var changeCount = 0
        withObservationTracking { _ = fixture.controller.isNoting } onChange: { changeCount += 1 }
        fixture.controller.isNoting = false
        #expect(changeCount == 1)
        #expect(!fixture.settings.read().notesClipboardOrigin)
        #expect(fixture.controller.origin(of: fixture.pasteboard) == nil)

        // What was copied while it was off has no origin on record once it is on again.
        fixture.controller.isNoting = true
        #expect(fixture.settings.read().notesClipboardOrigin)
        #expect(fixture.controller.origin(of: fixture.pasteboard) == nil)
        fixture.copy("another note")
        #expect(fixture.controller.origin(of: fixture.pasteboard)?.application == Self.notes)
    }

    @Test func thisApplicationIsNotNamedAsWhereACopyCameFrom() {
        #expect(ClipboardOriginController.application(.current) == nil)
        #expect(ClipboardOriginController.application(nil) == nil)
    }

    @Test func theHostReadsAndSetsTheSettingAsTheApplicationKeepsItAndTheApplicationFollows() async throws {
        let fixture = try Fixture(isNoting: false)
        defer { fixture.finish() }
        let told = Recorder()
        let host = NativeMessagingHost(
            store: fixture.temporaryStore.store,
            settings: fixture.settings,
            supportsClipboardOrigin: true,
            settingsDidChange: { told.record() },
            downloader: MediaDownloader(fetch: { _ in nil }),
            rates: ReactionRateFile(url: fixture.temporaryStore.directory.appending(path: "reaction-rates.json")),
            application: nil,
            itemsDidChange: { _ in }
        )
        #expect(await host.reply(to: Data(#"{"version":2,"action":"list-reactions"}"#.utf8)).state?.notesClipboardOrigin == false)

        // The switch in the browser turns it on, in another process.
        nonisolated(unsafe) var changeCount = 0
        withObservationTracking { _ = fixture.controller.isNoting } onChange: { changeCount += 1 }
        let onReply = await host.reply(to: Data(#"{"version":2,"action":"set-noting-clipboard-origin","noting":true}"#.utf8))
        #expect(onReply.ok)
        #expect(told.count == 1)
        #expect(onReply.state?.notesClipboardOrigin == true)
        fixture.controller.settingDidChangeElsewhere()
        #expect(changeCount == 1, "the switch in the settings follows")
        #expect(fixture.controller.isNoting)
        fixture.copy("a note")
        #expect(fixture.controller.origin(of: fixture.pasteboard)?.application == Self.notes)

        let offReply = await host.reply(to: Data(#"{"version":2,"action":"set-noting-clipboard-origin","noting":false}"#.utf8))
        #expect(offReply.ok)
        fixture.controller.settingDidChangeElsewhere()
        #expect(!fixture.controller.isNoting)
        #expect(fixture.controller.origin(of: fixture.pasteboard) == nil)
    }

    /// Counts what another thread may tell it.
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func record() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    @Test func theButtonAndClipboardPaneOffersTheSwitchAndSaysWhatItDoes() async throws {
        let fixture = try Fixture(isNoting: false)
        defer { fixture.finish() }
        let (preferences, removePreferences) = try temporaryPreferences()
        defer { removePreferences() }
        let catalog = ReactionCatalog(store: fixture.temporaryStore.store, settings: fixture.settings)
        let clickController = ClickController(preferences: preferences, captureController: fixture.captureController)
        let window = SettingsWindow(
            catalog: catalog, clickController: clickController, clipboardOrigin: fixture.controller
        ) {
            BrowserIntegration.Installation(browserNames: [])
        }
        window.pane = .button
        for _ in 0..<10 {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        let bitmap = try render(window, named: "settings-button-clipboard-origin")
        #expect(bitmap.pixelsWide >= Int(SettingsPane.windowWidth))
        #expect(ButtonClipboardSettingsView.clipboardOriginNote.contains("Nothing you copy is read or kept until you save it."))
    }
}
