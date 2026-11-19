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
        #expect(item.payload == .image(fileName: "photo.png"))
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
        #expect(standard.lastPathComponent == StoreLocation.directoryName)

        defaults.set("/tmp/from-argument", forKey: StoreLocation.launchArgumentKey)
        #expect(StoreLocation.directory(environment: [:], defaults: defaults).path(percentEncoded: false) == "/tmp/from-argument/")

        let environment = [StoreLocation.environmentKey: "/tmp/from-environment"]
        #expect(StoreLocation.directory(environment: environment, defaults: defaults).path(percentEncoded: false) == "/tmp/from-environment/")
    }
}
