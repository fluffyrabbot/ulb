import AppKit
import Observation
import Testing
import LikeButtonCore
import LikeButtonHost
@testable import LikeButtonMacOS

/// The Settings window: its panes and what each sets.
@MainActor
@Suite struct SettingsWindowTests {
    /// A Settings window over a temporary store and temporary preferences, laid out
    /// but never shown, with what it was made of.
    private final class Fixture {
        let temporaryStore: TemporaryStore
        let preferences: Preferences
        let removePreferences: () -> Void
        let catalog: ReactionCatalog
        let clickController: ClickController
        let recordingController: RecordingController
        let window: SettingsWindow

        @MainActor
        init() throws {
            temporaryStore = try TemporaryStore()
            try temporaryStore.store.prepareReactions()
            (preferences, removePreferences) = try temporaryPreferences()
            catalog = ReactionCatalog(store: temporaryStore.store, settings: temporaryStore.settings)
            clickController = ClickController(
                preferences: preferences, captureController: CaptureController(store: temporaryStore.store)
            )
            recordingController = RecordingController(settings: temporaryStore.settings, preferences: preferences)
            let rates = ReactionRateModel(file: ReactionRateFile(url: temporaryStore.directory.appending(path: "reaction-rates.json")))
            window = SettingsWindow(
                catalog: catalog, clickController: clickController, recordingController: recordingController, rates: rates
            ) {
                BrowserIntegration.Installation(browserNames: ["Google Chrome"])
            }
        }

        deinit {
            removePreferences()
        }
    }

    /// Waits until the window has taken up what changed, for as long as a person would.
    private func settle(_ window: NSWindow, until isSettled: () -> Bool = { false }) async throws {
        for _ in 0..<40 where !isSettled() {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// The height the pane shown needs.
    private func fittingHeight(of window: NSWindow) -> CGFloat {
        guard let panes = window.contentViewController as? NSTabViewController,
              let pane = panes.tabViewItems[panes.selectedTabViewItemIndex].viewController
        else { return 0 }
        return pane.view.fittingSize.height
    }

    @Test func theWindowHasAPaneForEachKindOfSettingAndIsTitledByTheOneShown() async throws {
        let fixture = try Fixture()
        let window = fixture.window
        #expect(window.toolbar?.items.map(\.label) == ["General", "Reactions", "Browser", "Rates", "Import & Export"])
        #expect(window.pane == .general)
        #expect(window.title == "General")
        let general = window.frame

        window.pane = .reactions
        #expect(window.title == "Reactions")
        // The window becomes as tall as the reactions need, at the bottom, and keeps
        // its title bar and its width.
        #expect(window.frame.height != general.height)
        #expect(abs(window.contentLayoutRect.height - fittingHeight(of: window)) < 1)
        #expect(window.frame.maxY == general.maxY)
        #expect(window.frame.width == general.width)

        window.pane = .browser
        #expect(window.title == "Browser")
        #expect(window.frame.maxY == general.maxY)

        window.pane = .rates
        #expect(window.title == "Rates")
        #expect(window.frame.maxY == general.maxY)
        #expect(window.frame.width == general.width)

        window.pane = .archive
        #expect(window.title == "Import & Export")
        #expect(window.frame.maxY == general.maxY)
        #expect(window.frame.width == general.width)

        window.pane = .general
        #expect(window.frame == general)
        #expect(!window.styleMask.contains(.resizable))
    }

    @Test func theReactionsPaneIsAsTallAsItsReactions() async throws {
        let fixture = try Fixture()
        let window = fixture.window
        window.pane = .reactions
        try await settle(window)
        let before = window.frame

        fixture.catalog.addReaction()
        try await settle(window) { window.frame.height > before.height }
        #expect(window.frame.height > before.height)
        #expect(window.frame.maxY == before.maxY)

        let added = try #require(fixture.catalog.reactions.last)
        fixture.catalog.remove(added)
        try await settle(window) { window.frame.height == before.height }
        #expect(window.frame == before)
    }

    /// Every view of a kind in a view, itself included.
    private func views<Kind: NSView>(_ kind: Kind.Type, in view: NSView) -> [Kind] {
        ((view as? Kind).map { [$0] } ?? []) + view.subviews.flatMap { views(kind, in: $0) }
    }

    /// The window showing its reactions, laid out, and the pane's content.
    private func reactionsPane(of fixture: Fixture) async throws -> NSView {
        fixture.window.pane = .reactions
        try await settle(fixture.window) { false }
        return try #require(fixture.window.contentView)
    }

    /// The report this guards against: a click in a reaction's name took half a second
    /// to be answered. The names were in a list, which is a table, and a table holds a
    /// click in a text field back for as long as a double click may take.
    @Test func aClickInAReactionsNameGoesStraightToTheName() async throws {
        let fixture = try Fixture()
        let content = try await reactionsPane(of: fixture)
        #expect(views(NSTableView.self, in: content).isEmpty)

        let names = views(NSTextField.self, in: content).filter(\.isEditable)
        #expect(names.map(\.stringValue) == fixture.catalog.reactions.map(\.title))
        for name in names {
            let middle = name.convert(NSPoint(x: name.bounds.midX, y: name.bounds.midY), to: nil)
            let clicked = try #require(content.hitTest(middle))
            #expect(clicked === name || clicked.isDescendant(of: name), "\(name.stringValue): \(type(of: clicked))")
        }
    }

    /// The handles rows are dragged by, from the top row down.
    private func handles(in content: NSView) -> [RowDragArea.TrackingView] {
        views(RowDragArea.TrackingView.self, in: content).sorted {
            $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY
        }
    }

    /// Drags a handle as the mouse does: down on it, along, and up.
    private func drag(_ handle: RowDragArea.TrackingView, down distance: CGFloat) throws {
        let start = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
        func mouse(_ type: NSEvent.EventType, _ travelled: CGFloat) throws -> NSEvent {
            // The window's coordinates rise upward.
            try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: start.x, y: start.y - travelled), modifierFlags: [], timestamp: 0,
                windowNumber: handle.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        handle.mouseDown(with: try mouse(.leftMouseDown, 0))
        for step in 1...4 { handle.mouseDragged(with: try mouse(.leftMouseDragged, distance * CGFloat(step) / 4)) }
        handle.mouseUp(with: try mouse(.leftMouseUp, distance))
    }

    @Test func draggingARowByItsHandleMovesItsReaction() async throws {
        let fixture = try Fixture()
        let catalog = fixture.catalog
        var content = try await reactionsPane(of: fixture)
        #expect(handles(in: content).count == catalog.reactions.count)
        let titles = catalog.reactions.map(\.title)
        #expect(titles == ["Like", "Love", "Favorite", "Read Later", "Funny"])

        // Not far enough for its lower edge to pass the middle of the next row: it stays.
        try drag(handles(in: content)[1], down: 15)
        #expect(catalog.reactions.map(\.title) == titles)

        // Past the middle of the next row and short of that of the one after.
        try drag(handles(in: content)[1], down: 55)
        #expect(catalog.reactions.map(\.title) == ["Like", "Favorite", "Love", "Read Later", "Funny"])

        // Up beyond the top of the column: it is the first, and no further.
        content = try await reactionsPane(of: fixture)
        try drag(handles(in: content)[4], down: -1000)
        #expect(catalog.reactions.map(\.title) == ["Funny", "Like", "Favorite", "Love", "Read Later"])

        // Down beyond the bottom of the column: it is the last.
        content = try await reactionsPane(of: fixture)
        try drag(handles(in: content)[0], down: 1000)
        #expect(catalog.reactions.map(\.title) == ["Like", "Favorite", "Love", "Read Later", "Funny"])
        try drag(try #require(handles(in: try await reactionsPane(of: fixture)).last), down: -1000)
        #expect(catalog.reactions.map(\.title) == ["Funny", "Like", "Favorite", "Love", "Read Later"])
        #expect(fixture.temporaryStore.store.reactions().map(\.title) == catalog.reactions.map(\.title))

        // A mouse let go with no drag begun does nothing.
        content = try await reactionsPane(of: fixture)
        let handle = handles(in: content)[0]
        handle.mouseUp(with: try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 0
        )))
        #expect(catalog.reactions.map(\.title) == ["Funny", "Like", "Favorite", "Love", "Read Later"])
    }

    @Test func aRowTakesAnothersPlaceOnceItsEdgeHasPassedThatRowsMiddle() {
        var move = RowMove(source: 1, rowHeights: [50, 50, 50, 50])
        #expect(move.destination == 1)
        #expect((0..<4).map(move.offset(ofRowAt:)) == [0, 0, 0, 0])

        move.translation = 24
        #expect(move.destination == 1)
        move.translation = 26
        #expect(move.destination == 2)
        #expect(move.insertionOffset == 3)
        // The row passed makes room where the dragged row was.
        #expect((0..<4).map(move.offset(ofRowAt:)) == [0, 26, -50, 0])

        move.translation = -24
        #expect(move.destination == 1)
        move.translation = -26
        #expect(move.destination == 0)
        #expect(move.insertionOffset == 0)
        #expect((0..<4).map(move.offset(ofRowAt:)) == [50, -26, 0, 0])

        // The row does not leave the column, however far the pointer goes, and at
        // either end of it is the last or the first.
        move.translation = 1000
        #expect(move.sourceOffset == 100)
        #expect(move.destination == 3)
        #expect(move.insertionOffset == 4)
        #expect((0..<4).map(move.offset(ofRowAt:)) == [0, 100, -50, -50])
        move.translation = -1000
        #expect(move.sourceOffset == -50)
        #expect(move.destination == 0)
    }

    @Test func rowsOfDifferentHeightsMakeRoomByTheHeightOfTheRowDragged() {
        // A tall first row, as the one that says where the clipboard shortcut saves.
        var move = RowMove(source: 0, rowHeights: [60, 40, 40])
        // The next row's middle is 20 below this row's lower edge.
        move.translation = 19
        #expect(move.destination == 0)
        move.translation = 21
        #expect(move.destination == 1)
        #expect((0..<3).map(move.offset(ofRowAt:)) == [21, -60, 0])
        move.translation = 59
        #expect(move.destination == 1)
        move.translation = 61
        #expect(move.destination == 2)
        #expect((0..<3).map(move.offset(ofRowAt:)) == [61, -60, -60])

        // A short last row dragged to the top passes both.
        move = RowMove(source: 2, rowHeights: [60, 40, 40])
        move.translation = -1000
        #expect(move.sourceOffset == -100)
        #expect(move.destination == 0)
        #expect((0..<3).map(move.offset(ofRowAt:)) == [40, 40, -100])
    }

    /// A name selected unasked would be replaced by whatever was typed next.
    @Test func choosingAPaneGivesTheKeyboardToNoField() async throws {
        let fixture = try Fixture()
        let window = fixture.window
        let content = try await reactionsPane(of: fixture)
        let name = try #require(views(NSTextField.self, in: content).first { $0.isEditable })
        #expect(window.makeFirstResponder(name))
        #expect(name.currentEditor() != nil)

        window.pane = .general
        #expect(window.firstResponder === window)
        window.pane = .reactions
        try await settle(window) { false }
        #expect(window.firstResponder === window)
    }

    @Test func whatAClickDoesIsChosenInTheSettingsKeptAndToldToTheButton() throws {
        let fixture = try Fixture()
        let controller = fixture.clickController
        var told: [ClickAction] = []
        controller.clickActionDidChange = { told.append($0) }
        #expect(controller.clickAction == .showHistory)

        // The pane's menu follows the setting: reading it is observed.
        // The change is told on the thread that makes it, which is this one.
        nonisolated(unsafe) var changeCount = 0
        withObservationTracking { _ = controller.clickAction } onChange: { changeCount += 1 }
        controller.clickAction = .saveClipboard

        #expect(changeCount == 1)
        #expect(told == [.saveClipboard])
        #expect(fixture.preferences.clickAction == .saveClipboard)
        #expect(controller.clickAction == .saveClipboard)
    }

    @Test func howTheButtonOpensIsChosenInTheSettingsKeptAndToldToTheButton() throws {
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let controller = OrientationController.button(preferences)
        var told: [Orientation] = []
        controller.orientationDidChange = { told.append($0) }
        #expect(controller.orientation == .horizontal)

        nonisolated(unsafe) var changeCount = 0
        withObservationTracking { _ = controller.orientation } onChange: { changeCount += 1 }
        controller.orientation = .vertical
        // Choosing what is already chosen tells nothing.
        controller.orientation = .vertical

        #expect(changeCount == 1)
        #expect(told == [.vertical])
        #expect(preferences.buttonOrientation == .vertical)
        #expect(Orientation.allCases.map(\.title) == ["In a Row", "In a Column"])
    }

    @Test func theKeysThatSaveTheClipboardAreSaidToDoNothingWhereTheSystemRefusedThem() {
        #expect(GeneralSettingsView.clipboardShortcutNote(isAvailable: true) == "Under the first reaction, from any application.")
        let refused = GeneralSettingsView.clipboardShortcutNote(isAvailable: false)
        #expect(refused.contains("do nothing here"))
        // Another application with the same keys does not take them from this one, so none is blamed.
        #expect(!refused.localizedCaseInsensitiveContains("another application"))
        #expect(refused.contains("Save Clipboard As"))
    }

    @Test func howReactionsAreDrawnIsTheCatalogsOwnSetting() throws {
        let fixture = try Fixture()
        fixture.catalog.symbolStyle = .icons
        #expect(fixture.temporaryStore.settings.read().symbolStyle == .icons)
    }

    @Test func registeringWithTheBrowsersSaysWhatCameOfIt() {
        let registered = BrowserRegistrationOutcome(registering: { BrowserIntegration.Installation(browserNames: ["Google Chrome", "Brave"]) })
        #expect(registered == .registered(["Google Chrome", "Brave"]))
        #expect(registered.message == "Registered with Google Chrome and Brave.")
        #expect(registered.isRegistered)

        let unregistered = BrowserRegistrationOutcome(unregistering: { BrowserIntegration.Installation(browserNames: ["Google Chrome"]) })
        #expect(unregistered == .unregistered(["Google Chrome"]))
        #expect(unregistered.message == "Unregistered from Google Chrome.")
        #expect(!unregistered.isRegistered)

        let none = BrowserRegistrationOutcome(registering: { BrowserIntegration.Installation() })
        #expect(none == .noBrowserFound)
        #expect(none.message == "No supported browser was found.")
        #expect(!none.isRegistered)

        let failed = BrowserRegistrationOutcome(registering: { throw CocoaError(.fileNoSuchFile) })
        #expect(failed == .failed(CocoaError(.fileNoSuchFile).localizedDescription))
        #expect(failed.message.hasPrefix("The application could not be registered: "))
        #expect(!failed.isRegistered)

        #expect(BrowserRegistrationOutcome(status: .registered(["Google Chrome"])) == .registered(["Google Chrome"]))
        #expect(
            BrowserRegistrationOutcome(status: .partiallyRegistered(registered: ["Brave"], unregistered: ["Chromium"]))
                == .registered(["Brave"])
        )
        let elsewhere = BrowserRegistrationOutcome(
            status: .registeredElsewhere(browsers: ["Google Chrome"], paths: ["/old/host"], allMissingOnDisk: false)
        )
        #expect(elsewhere == .registeredElsewhere(["Google Chrome"]))
        #expect(elsewhere.isRegistered == false)
        #expect(elsewhere.message == "Registered to another copy of the application. Click Register to use this copy.")

        let outdated = BrowserRegistrationOutcome(status: .outdatedOrigins(["Google Chrome"]))
        #expect(outdated == .outdatedOrigins(["Google Chrome"]))
        #expect(outdated.isRegistered == false)
        #expect(outdated.message == "Browser registration is out of date. Click Register to update it.")

        #expect(BrowserRegistrationOutcome(status: .notRegistered(["Google Chrome"])) == .notRegistered)
        #expect(BrowserRegistrationOutcome(status: .noBrowserFound) == .noBrowserFound)
    }

    /// The notice that everything is recorded stands at the head of the switches
    /// until it is answered; the window is as tall as the pane with it and without.
    @Test func theBrowserPaneShowsTheNoticeUntilItIsAnsweredAndTheWindowFitsEither() async throws {
        let fixture = try Fixture()
        let window = fixture.window
        window.pane = .browser
        try await settle(window)
        #expect(fixture.recordingController.showsNotice)
        let withNotice = window.frame
        _ = try render(window, named: "settings-browser-notice")
        // Every site's row is in it, and it is still no taller than a small display
        // shows: a section to each site made it taller than a large one.
        #expect(withNotice.height <= 900, "\(withNotice.height)")

        fixture.recordingController.keepRecording()
        try await settle(window) { window.frame.height < withNotice.height }
        let answered = window.frame
        // The notice's title, its text and its two buttons are gone, and nothing else.
        #expect(withNotice.height - answered.height > 60)
        #expect(withNotice.height - answered.height < 160)
        #expect(answered.maxY == withNotice.maxY)
        #expect(answered.width == withNotice.width)
        #expect(fixture.recordingController.isRecording)

        // Turning everything off hides no switch: each one's own stays, dimmed.
        fixture.recordingController.isRecording = false
        try await settle(window) { window.frame.height != answered.height }
        #expect(window.frame == answered)
        _ = try render(window, named: "settings-browser-paused")
    }

    /// Declining from the notice is the one switch turned off.
    @Test func decliningFromTheNoticeTurnsEveryRecordOffAndAnswersIt() async throws {
        let fixture = try Fixture()
        fixture.window.pane = .browser
        try await settle(fixture.window)
        let withNotice = fixture.window.frame
        fixture.recordingController.isRecording = false
        try await settle(fixture.window) { fixture.window.frame.height < withNotice.height }
        #expect(fixture.window.frame.height < withNotice.height)
        #expect(!fixture.recordingController.showsNotice)
        #expect(fixture.temporaryStore.settings.read().recordingChoice.recorded == [])
        #expect(fixture.temporaryStore.settings.read().recordingChoice.included == ExternalReaction.allCases)
    }

    @Test func recordingControllerPersistsDiscordTriggerEmojiAndDirectMessagePreference() throws {
        let fixture = try Fixture()
        #expect(fixture.recordingController.discordSaveEmoji == "🔖")
        #expect(!fixture.recordingController.discordIncludeDirectMessages)

        fixture.recordingController.discordSaveEmoji = "  ⭐🎉 "
        fixture.recordingController.discordIncludeDirectMessages = true

        #expect(fixture.recordingController.discordSaveEmoji == "⭐")
        #expect(fixture.recordingController.discordIncludeDirectMessages)
        let stored = fixture.temporaryStore.settings.read()
        #expect(stored.discordSaveEmoji == "⭐")
        #expect(stored.discordIncludeDirectMessages)

        fixture.recordingController.discordSaveEmoji = "   "
        #expect(fixture.recordingController.discordSaveEmoji == "🔖")
    }

    @Test func everyPaneIsDrawnInTheWindow() async throws {
        let fixture = try Fixture()
        for pane in SettingsPane.allCases {
            fixture.window.pane = pane
            try await settle(fixture.window)
            let bitmap = try render(fixture.window, named: "settings-\(pane.rawValue)")
            #expect(bitmap.pixelsWide >= Int(SettingsPane.width))
        }
    }

    @Test func theReactionsPaneLeadsToTheChoosingOfReactions() async throws {
        let temporary = try TemporaryStore()
        try temporary.store.prepareReactions()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let clickController = ClickController(preferences: preferences, captureController: CaptureController(store: temporary.store))
        var openings = 0
        let window = SettingsWindow(catalog: catalog, clickController: clickController, chooseReactions: { openings += 1 }) {
            BrowserIntegration.Installation()
        }
        defer { window.close() }
        window.pane = .reactions
        window.orderFrontRegardless()
        try await settle(window) { self.fittingHeight(of: window) > 200 }

        // The pane tells a test process nothing of its controls, so the button is
        // pressed where it is drawn: at the foot of the pane, the second from the
        // left, after Add Reaction. A press that lands on neither changes nothing.
        func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: 228, y: 32), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        #expect(openings == 0)
        window.sendEvent(try mouse(.leftMouseDown))
        window.sendEvent(try mouse(.leftMouseUp))
        try await settle(window) { openings > 0 }
        #expect(openings == 1)
        // It was not Add Reaction that was pressed.
        #expect(catalog.reactions == Reaction.standard)
        _ = try render(window, named: "settings-reactions-choose")
    }

    @Test func theReactionsPaneShowsTheStoreThroughTheDesktopTheWindowWasGiven() async throws {
        let temporary = try TemporaryStore()
        try temporary.store.prepareReactions()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let clickController = ClickController(preferences: preferences, captureController: CaptureController(store: temporary.store))
        var revealed: [[URL]] = []
        let window = SettingsWindow(
            catalog: catalog,
            clickController: clickController,
            desktop: Desktop(revealInFinder: { revealed.append($0) })
        ) {
            BrowserIntegration.Installation()
        }
        defer { window.close() }
        window.pane = .reactions
        window.orderFrontRegardless()
        try await settle(window) { self.fittingHeight(of: window) > 200 }

        // Show in Finder is the last button at the foot of the pane, pressed where it
        // is drawn, as Choose Reactions is above.
        func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: SettingsPane.width - 70, y: 32), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        window.sendEvent(try mouse(.leftMouseDown))
        window.sendEvent(try mouse(.leftMouseUp))
        try await settle(window) { !revealed.isEmpty }
        #expect(revealed == [[temporary.store.rootDirectory]])
        #expect(catalog.reactions == Reaction.standard)
    }

    @Test func importAndExportPaneUsesExpectedTitleAndSymbol() {
        #expect(SettingsPane.archive.rawValue == "archive")
        #expect(SettingsPane.archive.title == "Import & Export")
        #expect(SettingsPane.archive.symbolName == "arrow.up.arrow.down")
    }

    @Test func licenseControllerReactsToPreviewActivateDeactivateAndExternalObservers() async throws {
        let license = TestLicenseProvider(isConfigured: true, status: .unlicensed)
        let indexing = TestStoreIndexer()

        var features: ProFeatures? = ProFeatures(capabilities: ProCapabilities(indexing: indexing, license: license))
        var controller: LicenseController? = LicenseController(features: try #require(features))
        #expect(controller?.status == .unlicensed)
        #expect(controller?.canActivate == false)
        #expect(license.observerCount == 1)

        controller?.beginActivation()
        #expect(controller?.isShowingActivationSheet == true)

        controller?.keyInput = "SECRET-INVALID-KEY"
        #expect(controller?.previewedStatus == nil)
        #expect(controller?.canActivate == false)
        #expect(controller?.activationError == "The license key could not be verified.")
        #expect(controller?.activationError?.contains("SECRET-INVALID-KEY") == false)

        let pasteboard = temporaryPasteboard([(.string, Data("  VALID-ULB-KEY \n".utf8))])
        controller?.pasteKeyFromPasteboard(pasteboard)
        #expect(controller?.previewedStatus == .licensed(edition: "Pro v1", email: "buyer@example.com"))
        #expect(controller?.activationError == nil)
        #expect(controller?.canActivate == true)

        #expect(controller?.activate() == true)
        #expect(controller?.status == .licensed(edition: "Pro v1", email: "buyer@example.com"))
        #expect(controller?.isShowingActivationSheet == false)
        #expect(controller?.keyInput.isEmpty == true)
        try await waitUntil { await indexing.refreshPolicyCount == 1 }

        // A deactivation elsewhere reaches the controller through the features' one observer.
        try license.deactivate()
        #expect(controller?.status == .unlicensed)

        // External activation also propagates, and controller's own deactivate notifies indexing.
        try license.activate(key: "VALID-ULB-KEY")
        #expect(controller?.status == .licensed(edition: "Pro v1", email: "buyer@example.com"))
        #expect(controller?.deactivate() == true)
        #expect(controller?.status == .unlicensed)
        try await waitUntil { await indexing.refreshPolicyCount == 2 }

        controller = nil
        features = nil
        #expect(license.observerCount == 0)
    }

    @Test func settingsWindowSupportsConfiguredUnlicensedAndLicensedProStates() async throws {
        let temporary = try TemporaryStore()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let clickController = ClickController(
            preferences: preferences, captureController: CaptureController(store: temporary.store)
        )
        let license = TestLicenseProvider(isConfigured: true, status: .unlicensed)
        let indexing = TestStoreIndexer(initialStatus: StoreIndexStatus(
            isIndexing: false,
            catalogItemCount: 5,
            ocrIndexedCount: 3,
            pendingOCRCount: 2,
            linkIndexedCount: 1,
            pendingLinkCount: 0
        ))
        let markdownExport = TestMarkdownExporter(license: license)

        let window = SettingsWindow(
            catalog: catalog,
            clickController: clickController,
            features: ProFeatures(capabilities: ProCapabilities(
                enrichment: TestEnrichmentReader(),
                indexing: indexing,
                license: license,
                markdownExport: markdownExport
            ))
        ) {
            BrowserIntegration.Installation(browserNames: ["Google Chrome"])
        }
        defer { window.close() }

        window.pane = .general
        try await settle(window)
        _ = try render(window, named: "settings-general-unlicensed")

        window.pane = .archive
        try await settle(window)
        let unlicensedArchiveHeight = window.frame.height
        _ = try render(window, named: "settings-archive-unlicensed")

        try license.activate(key: "VALID-ULB-KEY")
        try await settle(window) { window.frame.height != unlicensedArchiveHeight }
        #expect(window.frame.height != unlicensedArchiveHeight)
        _ = try render(window, named: "settings-archive-licensed")

        window.pane = .general
        try await settle(window)
        _ = try render(window, named: "settings-general-licensed")

        #expect(GeneralSettingsView.proPageAddress.scheme == "https")
        #expect(GeneralSettingsView.proPageAddress.fragment == "pro")
        #expect(GeneralSettingsView.licenseStatusLabel(.openSource) == "Open Source")
        #expect(GeneralSettingsView.licenseStatusLabel(.unlicensed) == "Not activated")
        #expect(GeneralSettingsView.licenseStatusLabel(.licensed(edition: "Pro v1", email: "a@b.com")) == "Pro v1 · a@b.com")
    }

    @Test func browserSettingsViewDocumentsFullRedditSaveSupport() {
        #expect(BrowserSettingsView.siteCaption(for: .reddit)?.contains("www.reddit.com") == true)
        #expect(BrowserSettingsView.siteCaption(for: .reddit)?.contains("old.reddit.com") == true)
        #expect(BrowserSettingsView.siteCaption(for: .x) == nil)
    }

    @Test func gettingStartedProvidesMCPJSONConfigAndArchiveImportForResearchQueue() async throws {
        let executable = "/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button"
        #expect(
            GettingStartedView.mcpCLICommand(executablePath: executable)
                == #"claude mcp add universal-like-button -- "/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button" serve-mcp"#
        )

        let jsonText = GettingStartedView.mcpServersJSON(executablePath: executable)
        let jsonData = try #require(jsonText.data(using: .utf8))
        let decoded = try #require(try JSONSerialization.jsonObject(with: jsonData) as? [String: Any])
        let servers = try #require(decoded["mcpServers"] as? [String: Any])
        let ulbServer = try #require(servers["universal-like-button"] as? [String: Any])
        #expect(ulbServer["command"] as? String == executable)
        #expect(ulbServer["args"] as? [String] == ["serve-mcp"])

        #expect(GettingStartedView.showsArchiveImport(for: .clipboardAndReview) == true)
        #expect(GettingStartedView.showsArchiveImport(for: .modelContextServer) == true)
        #expect(GettingStartedView.showsArchiveImport(for: .manualFolders) == false)
        #expect(GettingStartedView.showsArchiveImport(for: .browserAndImport) == false)
        #expect(GettingStartedView.showsArchiveImport(for: .visualCapture) == false)
        #expect(GettingStartedView.showsArchiveImport(for: .shoppingWishlists) == false)
        #expect(GettingStartedView.showsArchiveImport(for: .reactionsAndCard) == false)

        let temporary = try TemporaryStore()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let catalog = ReactionCatalog(store: temporary.store, settings: temporary.settings)
        let capture = CaptureController(store: temporary.store)
        let clickController = ClickController(preferences: preferences, captureController: capture)
        let buttonOrientation = OrientationController.button(preferences)
        let recording = RecordingController(settings: temporary.settings, preferences: preferences)
        let clipboardOrigin = ClipboardOriginController(settings: temporary.settings)
        defer { clipboardOrigin.stop() }
        let history = History(store: temporary.store, catalog: catalog, preferences: preferences)
        await history.waitUntilShown()
        let profileController = ArchiveProfileController(
            catalog: catalog,
            clickController: clickController,
            buttonOrientation: buttonOrientation,
            recordingController: recording,
            clipboardOrigin: clipboardOrigin,
            history: history,
            preferences: preferences,
            setButtonVisible: { _ in }
        )
        let connection = BrowserConnection(settings: temporary.settings, registration: .registered(["Google Chrome"])) {
            BrowserIntegration.Installation()
        }
        let storeLocation = StoreLocationController(
            directory: temporary.store.rootDirectory,
            setting: StoreLocationSetting(settings: temporary.settings)
        )

        let researchProfile = try #require(ArchiveProfile.profile(identifiedBy: "research-queue"))
        #expect(await profileController.apply(researchProfile))
        let researchWindow = GettingStartedWindow(
            catalog: catalog,
            chooseReactions: {},
            connection: connection,
            recording: recording,
            storeLocation: storeLocation,
            profileController: profileController,
            openArchiveSettings: {}
        )
        defer { researchWindow.close() }
        let researchContent = try #require(researchWindow.contentView)
        researchContent.layoutSubtreeIfNeeded()
        #expect(researchContent.fittingSize.width == GettingStartedView.width)
        #expect(researchContent.fittingSize.height > 300)

        let devProfile = try #require(ArchiveProfile.profile(identifiedBy: "developer-memory"))
        #expect(await profileController.apply(devProfile))
        let devWindow = GettingStartedWindow(
            catalog: catalog,
            chooseReactions: {},
            connection: connection,
            recording: recording,
            storeLocation: storeLocation,
            profileController: profileController,
            openArchiveSettings: {}
        )
        defer { devWindow.close() }
        let devContent = try #require(devWindow.contentView)
        devContent.layoutSubtreeIfNeeded()
        #expect(devContent.fittingSize.width == GettingStartedView.width)
        #expect(devContent.fittingSize.height > 300)

        let shoppingProfile = try #require(ArchiveProfile.profile(identifiedBy: "shopping-wishlists"))
        #expect(await profileController.apply(shoppingProfile))
        let shoppingWindow = GettingStartedWindow(
            catalog: catalog,
            chooseReactions: {},
            connection: connection,
            recording: recording,
            storeLocation: storeLocation,
            profileController: profileController,
            openArchiveSettings: {}
        )
        defer { shoppingWindow.close() }
        let shoppingContent = try #require(shoppingWindow.contentView)
        shoppingContent.layoutSubtreeIfNeeded()
        #expect(shoppingContent.fittingSize.width == GettingStartedView.width)
        #expect(shoppingContent.fittingSize.height > 300)
    }

    private func waitUntil(condition: @escaping @Sendable () async -> Bool) async throws {
        for _ in 0..<50 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Timed out waiting for async condition.")
    }
}

private enum TestLicenseFailure: Error, LocalizedError {
    case invalid

    var errorDescription: String? {
        "The license key could not be verified."
    }
}

private final class TestLicenseProvider: LicenseProviding, @unchecked Sendable {
    private let lock = NSLock()
    let isConfigured: Bool
    private var currentStatus: LicenseStatus
    private var observers: [UUID: @Sendable (LicenseStatus) -> Void] = [:]

    init(isConfigured: Bool, status: LicenseStatus) {
        self.isConfigured = isConfigured
        self.currentStatus = status
    }

    var status: LicenseStatus { lock.withLock { currentStatus } }
    var observerCount: Int { lock.withLock { observers.count } }

    func preview(key: String) throws -> LicenseStatus {
        guard key == "VALID-ULB-KEY" else { throw TestLicenseFailure.invalid }
        return .licensed(edition: "Pro v1", email: "buyer@example.com")
    }

    @discardableResult
    func activate(key: String) throws -> LicenseStatus {
        let next = try preview(key: key)
        let handlers: [@Sendable (LicenseStatus) -> Void] = lock.withLock {
            currentStatus = next
            return Array(observers.values)
        }
        for handler in handlers { handler(next) }
        return next
    }

    func deactivate() throws {
        let handlers: [@Sendable (LicenseStatus) -> Void] = lock.withLock {
            currentStatus = .unlicensed
            return Array(observers.values)
        }
        for handler in handlers { handler(.unlicensed) }
    }

    @discardableResult
    func addStatusObserver(_ observer: @escaping @Sendable (LicenseStatus) -> Void) -> UUID {
        let id = UUID()
        lock.withLock { observers[id] = observer }
        return id
    }

    func removeStatusObserver(_ id: UUID) {
        lock.withLock { _ = observers.removeValue(forKey: id) }
    }
}

private actor TestStoreIndexer: StoreIndexing {
    private(set) var refreshPolicyCount = 0
    private var status: StoreIndexStatus

    init(initialStatus: StoreIndexStatus = .idle) {
        self.status = initialStatus
    }

    var currentStatus: StoreIndexStatus { status }
    func update(_ snapshot: StoreSnapshot, of store: ItemStore) async throws {}
    func pause() async {}
    func resume() async {}
    func stop() async {}

    func refreshPolicy() async {
        refreshPolicyCount += 1
    }
}

private struct TestEnrichmentReader: EnrichmentReading {
    func ocrText(for itemID: ItemID) -> String? { nil }
    func matchingItemIDs(forWords words: [String]) -> Set<ItemID> { [] }
}

private final class TestMarkdownExporter: MarkdownExporting, @unchecked Sendable {
    private let license: TestLicenseProvider

    init(license: TestLicenseProvider) {
        self.license = license
    }

    var isAvailable: Bool {
        if case .licensed = license.status { return true }
        return false
    }

    func markdown(for item: Item, reaction: Reaction, store: ItemStore, enrichment: any EnrichmentReading) -> String? { nil }

    func exportVault(
        snapshot: StoreSnapshot,
        store: ItemStore,
        enrichment: any EnrichmentReading,
        to destinationDirectory: URL,
        copyMedia: Bool
    ) throws -> MarkdownExportReport {
        MarkdownExportReport(writtenCount: snapshot.items.count, mediaCopiedCount: 0, destinationDirectory: destinationDirectory)
    }
}
