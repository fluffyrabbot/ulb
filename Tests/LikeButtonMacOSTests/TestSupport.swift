import AppKit
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

/// A store in a fresh temporary directory, removed when the test ends.
final class TemporaryStore {
    let directory: URL
    let store: ItemStore

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "LikeButtonTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let trash = directory.appending(path: "Trash", directoryHint: .isDirectory)
        store = ItemStore(
            rootDirectory: directory.appending(path: "store", directoryHint: .isDirectory),
            moveToTrash: { file in
                try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: file, to: trash.appending(path: file.lastPathComponent))
            }
        )
        try store.prepareReactions()
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// A private pasteboard holding one item, released when the test ends.
@MainActor
func temporaryPasteboard(_ contents: [(NSPasteboard.PasteboardType, Data)]) -> NSPasteboard {
    let pasteboard = NSPasteboard.withUniqueName()
    let item = NSPasteboardItem()
    for (type, data) in contents {
        item.setData(data, forType: type)
    }
    pasteboard.clearContents()
    pasteboard.writeObjects([item])
    return pasteboard
}

/// An 8 by 8 opaque red image in the requested encoding.
@MainActor
func imageData(_ fileType: NSBitmapImageRep.FileType) -> Data {
    let representation = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: representation)
    NSColor.red.setFill()
    NSRect(x: 0, y: 0, width: 8, height: 8).fill()
    NSGraphicsContext.restoreGraphicsState()
    return representation.representation(using: fileType, properties: [:])!
}

/// The part of a drag session a destination reads: a location, a pasteboard and the source's operation mask.
final class DragStub: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingSourceOperationMask: NSDragOperation
    var draggingLocation: NSPoint
    let draggingPasteboard: NSPasteboard

    @MainActor
    init(pasteboard: NSPasteboard, location: NSPoint, mask: NSDragOperation = [.copy, .move], window: NSWindow? = nil) {
        draggingPasteboard = pasteboard
        draggingLocation = location
        draggingSourceOperationMask = mask
        draggingDestinationWindow = window
    }

    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions = [],
        for view: NSView?,
        classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}

/// Preferences in a user defaults domain of their own, and what removes that domain.
func temporaryPreferences() throws -> (Preferences, () -> Void) {
    let suiteName = "LikeButtonTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    return (Preferences(defaults: defaults), { defaults.removePersistentDomain(forName: suiteName) })
}
