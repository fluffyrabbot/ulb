import AppKit
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

@MainActor
@Suite struct CaptureControllerTests {
    private let reactions = Reaction.standard

    @Test func clipboardTextIsStoredUnderTheReaction() async throws {
        let temporary = try TemporaryStore()
        let controller = CaptureController(store: temporary.store)
        var changeCount = 0
        controller.itemsDidChange = { changeCount += 1 }
        let pasteboard = temporaryPasteboard([(.string, Data("a note".utf8))])
        defer { pasteboard.releaseGlobally() }

        #expect(controller.canSave(contentsOf: pasteboard))
        let saved = await controller.save(
            contentsOf: pasteboard, reaction: reactions[1], method: .clipboard, application: nil
        ).value

        #expect(saved.count == 1)
        #expect(try temporary.store.items() == saved)
        #expect(saved.first?.payload == .text("a note"))
        #expect(saved.first?.reactionIdentifier == reactions[1].id)
        #expect(saved.first?.provenance.method == .clipboard)
        #expect(changeCount == 1)
    }

    /// Replaces a pasteboard's contents, as copying something new does.
    private func copy(_ text: String, to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    @Test func theSameClipboardIsSavedOnceUnderAReaction() async throws {
        let temporary = try TemporaryStore()
        let controller = CaptureController(store: temporary.store)
        let pasteboard = temporaryPasteboard([(.string, Data("a note".utf8))])
        defer { pasteboard.releaseGlobally() }

        // The two clicks of a double-click.
        #expect(controller.saveClipboard(pasteboard, under: reactions[3]) == .saved)
        #expect(controller.saveClipboard(pasteboard, under: reactions[3]) == .alreadySaved)
        await controller.waitForPendingSaves()

        let items = try temporary.store.items()
        #expect(items.count == 1)
        #expect(items.first?.provenance.method == .clipboard)
        #expect(items.first?.reactionIdentifier == reactions[3].id)
    }

    @Test func aClipboardSavedUnderOneReactionCanBeSavedUnderAnother() async throws {
        let temporary = try TemporaryStore()
        let controller = CaptureController(store: temporary.store)
        let pasteboard = temporaryPasteboard([(.string, Data("a note".utf8))])
        defer { pasteboard.releaseGlobally() }

        #expect(controller.saveClipboard(pasteboard, under: reactions[0]) == .saved)
        #expect(controller.saveClipboard(pasteboard, under: reactions[1]) == .saved)
        #expect(controller.saveClipboard(pasteboard, under: reactions[0]) == .alreadySaved)
        await controller.waitForPendingSaves()
        #expect(try temporary.store.items().map(\.reactionIdentifier).sorted() == [reactions[1].id, reactions[0].id].sorted())
    }

    @Test func copyingAgainMakesTheClipboardNew() async throws {
        let temporary = try TemporaryStore()
        let controller = CaptureController(store: temporary.store)
        let pasteboard = temporaryPasteboard([(.string, Data("first".utf8))])
        defer { pasteboard.releaseGlobally() }

        #expect(controller.saveClipboard(pasteboard, under: reactions[0]) == .saved)
        copy("second", to: pasteboard)
        #expect(controller.saveClipboard(pasteboard, under: reactions[0]) == .saved)
        // The same text copied again is a new copy, and is saved again.
        copy("second", to: pasteboard)
        #expect(controller.saveClipboard(pasteboard, under: reactions[0]) == .saved)
        await controller.waitForPendingSaves()
        #expect(try temporary.store.items().count == 3)
    }

    @Test func pasteboardsAreToldApartEvenWithEqualChangeCounts() async throws {
        let temporary = try TemporaryStore()
        let controller = CaptureController(store: temporary.store)
        let first = temporaryPasteboard([(.string, Data("first".utf8))])
        let second = temporaryPasteboard([(.string, Data("second".utf8))])
        defer {
            first.releaseGlobally()
            second.releaseGlobally()
        }
        #expect(first.changeCount == second.changeCount)

        #expect(controller.saveClipboard(first, under: reactions[0]) == .saved)
        #expect(controller.saveClipboard(second, under: reactions[0]) == .saved)
        await controller.waitForPendingSaves()
        #expect(try temporary.store.items().count == 2)
    }

    @Test func aClipboardWithNothingToSaveIsReportedAndCanBeSavedOnceItHoldsSomething() async throws {
        let temporary = try TemporaryStore()
        let controller = CaptureController(store: temporary.store)
        let pasteboard = temporaryPasteboard([(.html, Data("<b>bold</b>".utf8))])
        defer { pasteboard.releaseGlobally() }

        #expect(controller.saveClipboard(pasteboard, under: reactions[0]) == .nothingToSave)
        #expect(controller.saveClipboard(pasteboard, under: reactions[0]) == .nothingToSave)
        #expect(try temporary.store.items().isEmpty)
        copy("a note", to: pasteboard)
        #expect(controller.saveClipboard(pasteboard, under: reactions[0]) == .saved)
        await controller.waitForPendingSaves()
        #expect(try temporary.store.items().count == 1)
    }

    @Test func aSaveThatStoredNothingCanBeTriedAgain() async throws {
        let temporary = try TemporaryStore()
        // A file where the store's directory should be makes every save fail.
        let aside = temporary.directory.appending(path: "aside", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: temporary.store.rootDirectory, to: aside)
        try Data().write(to: temporary.store.rootDirectory)
        let controller = CaptureController(store: temporary.store)
        let pasteboard = temporaryPasteboard([(.string, Data("a note".utf8))])
        defer { pasteboard.releaseGlobally() }

        #expect(controller.saveClipboard(pasteboard, under: reactions[0]) == .saved)
        await controller.waitForPendingSaves()
        for _ in 0..<20 { await Task.yield() }
        try FileManager.default.removeItem(at: temporary.store.rootDirectory)
        try FileManager.default.moveItem(at: aside, to: temporary.store.rootDirectory)

        #expect(controller.saveClipboard(pasteboard, under: reactions[0]) == .saved)
        await controller.waitForPendingSaves()
        #expect(try temporary.store.items().count == 1)
    }

    @Test func unsupportedContentIsNotSaved() async throws {
        let temporary = try TemporaryStore()
        let controller = CaptureController(store: temporary.store)
        let pasteboard = temporaryPasteboard([(.html, Data("<b>bold</b>".utf8))])
        defer { pasteboard.releaseGlobally() }

        #expect(!controller.canSave(contentsOf: pasteboard))
        let saved = await controller.save(
            contentsOf: pasteboard, reaction: reactions[0], method: .drop, application: nil
        ).value
        #expect(saved.isEmpty)
        #expect(try temporary.store.items().isEmpty)
    }

    /// The whole path of a drop: drag stub, drop view, capture controller, store.
    @Test func droppedImageFileReachesTheStoreWithItsProvenance() async throws {
        let temporary = try TemporaryStore()
        let photo = temporary.directory.appending(path: "photo.png")
        try imageData(.png).write(to: photo)
        let controller = CaptureController(store: temporary.store)
        let view = ReactionDropView(reactions: reactions)
        var saving: Task<[Item], Never>?
        view.dropHandler = { pasteboard, reaction, application in
            guard controller.canSave(contentsOf: pasteboard) else { return false }
            saving = controller.save(contentsOf: pasteboard, reaction: reaction, method: .drop, application: application)
            return true
        }
        let pasteboard = temporaryPasteboard([(.fileURL, Data(photo.absoluteString.utf8))])
        defer { pasteboard.releaseGlobally() }
        let drag = DragStub(
            pasteboard: pasteboard,
            location: NSPoint(x: ReactionDropView.cellSize * 0.5, y: ReactionDropView.cellSize / 2)
        )

        _ = view.draggingEntered(drag)
        drag.draggingLocation.x = ReactionDropView.cellSize * 1.5
        #expect(view.performDragOperation(drag))
        let saved = try #require(await saving?.value)

        #expect(saved.count == 1)
        let item = try #require(try temporary.store.items().first)
        #expect(item.payload == .image(fileName: temporary.store.fileURL(of: item).lastPathComponent))
        #expect(item.id.rawValue.hasSuffix(" photo.png"))
        #expect(item.reactionIdentifier == reactions[1].id)
        #expect(item.provenance.method == .drop)
        let copy = try #require(temporary.store.payloadFileURL(of: item))
        #expect(try Data(contentsOf: copy) == Data(contentsOf: photo))
    }

    /// Marks a store as being moved, as the process that moves one does (see
    /// `ItemStore.isBeingMoved(now:)`), so that it takes nothing.
    private func markAsBeingMoved(_ store: ItemStore) throws -> URL {
        let marker = store.rootDirectory.appending(path: ".moving")
        try Data("elsewhere\n".utf8).write(to: marker)
        return marker
    }

    @Test func aSaveThatStoresIsSaidToHaveSucceededUnderItsReaction() async throws {
        let temporary = try TemporaryStore()
        let controller = CaptureController(store: temporary.store)
        var succeeded: [Reaction] = []
        var failures: [SaveFailure] = []
        controller.saveDidSucceed = { succeeded.append($0) }
        controller.saveDidFail = { failures.append($0) }
        let pasteboard = temporaryPasteboard([(.string, Data("a note".utf8))])
        defer { pasteboard.releaseGlobally() }

        let saved = await controller.save(contentsOf: pasteboard, reaction: reactions[1], method: .drop, application: nil).value

        #expect(saved.count == 1)
        #expect(succeeded == [reactions[1]])
        #expect(failures.isEmpty)
    }

    @Test func aSaveThatFailsIsToldOfWithItsReasonAndIsNotSaidToHaveSucceeded() async throws {
        let temporary = try TemporaryStore()
        let controller = CaptureController(store: temporary.store)
        var changeCount = 0
        var succeeded: [Reaction] = []
        var failures: [SaveFailure] = []
        controller.itemsDidChange = { changeCount += 1 }
        controller.saveDidSucceed = { succeeded.append($0) }
        controller.saveDidFail = { failures.append($0) }
        let pasteboard = temporaryPasteboard([(.string, Data("a note".utf8))])
        defer { pasteboard.releaseGlobally() }
        let marker = try markAsBeingMoved(temporary.store)

        let saved = await controller.save(contentsOf: pasteboard, reaction: reactions[1], method: .drop, application: nil).value

        #expect(saved.isEmpty)
        #expect(try temporary.store.items().isEmpty)
        #expect(changeCount == 0)
        #expect(succeeded.isEmpty)
        let failure = try #require(failures.first)
        #expect(failures.count == 1)
        #expect(failure.reaction == reactions[1])
        #expect(failure.failedCount == 1 && failure.captureCount == 1)
        #expect(failure.message == "The item could not be saved under Love.")
        #expect(failure.explanation == "Your items are being moved to another folder. Try again when that is done.")

        // The same clipboard can be saved once the store takes things again.
        try FileManager.default.removeItem(at: marker)
        #expect(controller.saveClipboard(pasteboard, under: reactions[1]) == .saved)
        await controller.waitForPendingSaves()
        #expect(try temporary.store.items().count == 1)
        #expect(failures.count == 1)
    }

    @Test func aFailureSaysHowManyOfItsItemsWereNotSaved() {
        struct Failure: Error {}
        func message(_ failed: Int, of count: Int) -> String {
            SaveFailure(reaction: reactions[0], failedCount: failed, captureCount: count, error: Failure()).message
        }
        #expect(message(1, of: 1) == "The item could not be saved under Like.")
        #expect(message(3, of: 3) == "The 3 items could not be saved under Like.")
        #expect(message(1, of: 3) == "1 of the 3 items could not be saved under Like.")
    }

    /// The whole path of a drop that cannot be stored: the button is not marked, and
    /// the failure is told of.
    @Test func aDropThatCannotBeStoredMarksNothingOnTheButton() async throws {
        let temporary = try TemporaryStore()
        let controller = CaptureController(store: temporary.store)
        let view = ReactionDropView(reactions: reactions)
        var failures: [SaveFailure] = []
        controller.saveDidSucceed = { [unowned view] reaction in view.showConfirmation(for: reaction) }
        controller.saveDidFail = { failures.append($0) }
        view.dropHandler = { pasteboard, reaction, application in
            guard controller.canSave(contentsOf: pasteboard) else { return false }
            controller.save(contentsOf: pasteboard, reaction: reaction, method: .drop, application: application)
            return true
        }
        let pasteboard = temporaryPasteboard([(.string, Data("a note".utf8))])
        defer { pasteboard.releaseGlobally() }
        let drag = DragStub(
            pasteboard: pasteboard,
            location: NSPoint(x: ReactionDropView.cellSize * 1.5, y: ReactionDropView.cellSize / 2)
        )
        let marker = try markAsBeingMoved(temporary.store)

        _ = view.draggingEntered(drag)
        #expect(view.performDragOperation(drag))
        await controller.waitForPendingSaves()
        #expect(view.confirmedIndex == nil)
        #expect(failures.count == 1)

        // The same drop once the store takes things again is marked as it is stored.
        try FileManager.default.removeItem(at: marker)
        _ = view.draggingEntered(drag)
        #expect(view.performDragOperation(drag))
        await controller.waitForPendingSaves()
        #expect(view.confirmedIndex == 1)
        #expect(failures.count == 1)
        #expect(try temporary.store.items().count == 1)
    }

    @Test func promisedFilesReplaceOnlyImageCaptures() {
        let image = Capture(content: .image(Data([1]), typeIdentifier: "public.png"))
        let link = Capture(content: .link(URL(string: "https://example.com")!))
        #expect(CaptureController.prefersPromisedFiles(to: []))
        #expect(CaptureController.prefersPromisedFiles(to: [image, image]))
        #expect(!CaptureController.prefersPromisedFiles(to: [link]))
        #expect(!CaptureController.prefersPromisedFiles(to: [image, link]))
        #expect(!CaptureController.prefersPromisedFiles(to: [Capture(content: .text("note"))]))
        #expect(!CaptureController.prefersPromisedFiles(to: [Capture(content: .file(URL(fileURLWithPath: "/tmp/a.png")))]))
    }
}
