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

    @Test func theSameClipboardIsSavedOnceUnderAReaction() throws {
        let temporary = try TemporaryStore()
        let controller = CaptureController(store: temporary.store)
        let pasteboard = temporaryPasteboard([(.string, Data("a note".utf8))])
        defer { pasteboard.releaseGlobally() }

        // The two clicks of a double-click.
        #expect(controller.saveClipboard(pasteboard, under: reactions[3]) == .saved)
        #expect(controller.saveClipboard(pasteboard, under: reactions[3]) == .alreadySaved)

        let items = try temporary.store.items()
        #expect(items.count == 1)
        #expect(items.first?.provenance.method == .clipboard)
        #expect(items.first?.reactionIdentifier == reactions[3].id)
    }

    @Test func aClipboardSavedUnderOneReactionCanBeSavedUnderAnother() throws {
        let temporary = try TemporaryStore()
        let controller = CaptureController(store: temporary.store)
        let pasteboard = temporaryPasteboard([(.string, Data("a note".utf8))])
        defer { pasteboard.releaseGlobally() }

        #expect(controller.saveClipboard(pasteboard, under: reactions[0]) == .saved)
        #expect(controller.saveClipboard(pasteboard, under: reactions[1]) == .saved)
        #expect(controller.saveClipboard(pasteboard, under: reactions[0]) == .alreadySaved)
        #expect(try temporary.store.items().map(\.reactionIdentifier).sorted() == [reactions[1].id, reactions[0].id].sorted())
    }

    @Test func copyingAgainMakesTheClipboardNew() throws {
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
        #expect(try temporary.store.items().count == 3)
    }

    @Test func pasteboardsAreToldApartEvenWithEqualChangeCounts() throws {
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
        #expect(try temporary.store.items().count == 2)
    }

    @Test func aClipboardWithNothingToSaveIsReportedAndCanBeSavedOnceItHoldsSomething() throws {
        let temporary = try TemporaryStore()
        let controller = CaptureController(store: temporary.store)
        let pasteboard = temporaryPasteboard([(.html, Data("<b>bold</b>".utf8))])
        defer { pasteboard.releaseGlobally() }

        #expect(controller.saveClipboard(pasteboard, under: reactions[0]) == .nothingToSave)
        #expect(controller.saveClipboard(pasteboard, under: reactions[0]) == .nothingToSave)
        #expect(try temporary.store.items().isEmpty)
        copy("a note", to: pasteboard)
        #expect(controller.saveClipboard(pasteboard, under: reactions[0]) == .saved)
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
        for _ in 0..<50 { await Task.yield() }
        try FileManager.default.removeItem(at: temporary.store.rootDirectory)
        try FileManager.default.moveItem(at: aside, to: temporary.store.rootDirectory)

        #expect(controller.saveClipboard(pasteboard, under: reactions[0]) == .saved)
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
        #expect(item.id.hasSuffix(" photo.png"))
        #expect(item.reactionIdentifier == reactions[1].id)
        #expect(item.provenance.method == .drop)
        let copy = try #require(temporary.store.payloadFileURL(of: item))
        #expect(try Data(contentsOf: copy) == Data(contentsOf: photo))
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

    @Test func storeDirectoryFollowsTheEnvironmentThenTheLaunchArgument() throws {
        let suiteName = "LikeButtonTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let standard = StoreLocation.directory(environment: [:], defaults: defaults)
        #expect(standard == URL.downloadsDirectory.appending(path: "ulb", directoryHint: .isDirectory))
        #expect(StoreLocation.replacedDirectory(environment: [:], defaults: defaults) == nil)

        defaults.set("/tmp/from-argument", forKey: StoreLocation.launchArgumentKey)
        #expect(StoreLocation.directory(environment: [:], defaults: defaults).path(percentEncoded: false) == "/tmp/from-argument/")

        let environment = [StoreLocation.environmentKey: "/tmp/from-environment"]
        #expect(StoreLocation.directory(environment: environment, defaults: defaults).path(percentEncoded: false) == "/tmp/from-environment/")
    }
}
