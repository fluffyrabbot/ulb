import AppKit
import SwiftUI
import Testing
import LikeButtonCore
import LikeButtonApplicationInterface
import LikeButtonHost
@testable import LikeButtonMacOS

/// A store in a fresh temporary directory, removed when the test ends.
final class TemporaryStore {
    let directory: URL
    let store: ItemStore
    let settings: HostSettingsStore

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "LikeButtonTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        settings = HostSettingsStore(file: directory.appending(path: "settings.json"))
        let trash = directory.appending(path: "Trash", directoryHint: .isDirectory)
        store = ItemStore(
            rootDirectory: directory.appending(path: "store", directoryHint: .isDirectory),
            moveToTrash: { file in
                try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
                // Under its own name, or as a Trash does when that is taken, another.
                var trashed = trash.appending(path: file.lastPathComponent)
                var number = 2
                while FileManager.default.fileExists(atPath: trashed.path(percentEncoded: false)) {
                    trashed = trash.appending(path: "\(number) \(file.lastPathComponent)")
                    number += 1
                }
                try FileManager.default.moveItem(at: file, to: trashed)
                return trashed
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

extension ReactionCatalog {
    /// A catalog over `store` on a session that is not started: its reactions are read
    /// from their folders, and no counts arrive until a history is opened with it, which
    /// opens the catalog on the history's session and starts that.
    convenience init(store: ItemStore, settings: HostSettingsStore) {
        self.init(
            session: StoreSession(store: store, indexing: NoOpStoreIndexer()), settings: settings,
            contextPacks: NoOpContextPackProvider()
        )
    }
}

extension ArchiveSettingsController {
    /// The settings over one store, with features made of the engines given.
    convenience init(
        store: ItemStore,
        onPauseWatcher: @escaping () -> Void = {},
        onResumeWatcher: @escaping (Bool) -> Void = { _ in },
        onDidImport: @escaping () -> Void = {},
        settings: HostSettingsStore? = nil,
        enrichment: any EnrichmentReading = NoOpEnrichmentReader(),
        semantic: any SemanticScoring = NoOpSemanticScorer(),
        indexing: any StoreIndexing = NoOpStoreIndexer(),
        markdownExport: any MarkdownExporting = NoOpMarkdownExporter(),
        backlogRescue: any BacklogRescuing = NoOpBacklogRescuer(),
        license: any LicenseProviding = NoOpLicenseProvider()
    ) {
        self.init(
            storeProvider: { store },
            onPauseWatcher: onPauseWatcher,
            onResumeWatcher: onResumeWatcher,
            onDidImport: onDidImport,
            settings: settings,
            features: ProFeatures(capabilities: ProCapabilities(
                enrichment: enrichment,
                indexing: indexing,
                license: license,
                markdownExport: markdownExport,
                semantic: semantic,
                backlogRescue: backlogRescue
            ))
        )
    }
}

extension History {
    /// A history with a catalog of its own. The catalog keeps its settings in a file
    /// beside the store, which for a `TemporaryStore` is that store's own settings, and
    /// never in the file the machine's application keeps.
    convenience init(
        store: ItemStore,
        preferences: Preferences? = nil,
        snapshot: StoreSnapshot? = nil,
        calendar: Calendar = .current,
        currentDate: @escaping @Sendable () -> Date = Date.init
    ) {
        let initial = snapshot ?? store.snapshot(preparing: false, digestingContent: true)
        let settings = HostSettingsStore(file: store.rootDirectory.deletingLastPathComponent().appending(path: "settings.json"))
        self.init(
            store: store,
            catalog: ReactionCatalog(store: store, settings: settings),
            preferences: preferences,
            snapshot: initial,
            calendar: calendar,
            currentDate: currentDate
        )
    }

    /// A history open on a session of its own over `store`, which reads the store as the
    /// application's does: off the main thread, and again after a change of the history's
    /// own. The catalog is opened on that session too, and its counts arrive with the
    /// session's readings. The folder is not watched, so the store is read only when the
    /// test or a change asks, and nothing a test draws changes under it. Until its first
    /// reading the history shows `snapshot`, or the store as it is now, read with a digest
    /// of what the files hold.
    convenience init(
        store: ItemStore,
        catalog: ReactionCatalog,
        preferences: Preferences? = nil,
        settings: HostSettingsStore? = nil,
        snapshot: StoreSnapshot? = nil,
        desktop: Desktop = .live,
        enrichment: any EnrichmentReading = NoOpEnrichmentReader(),
        semantic: any SemanticScoring = NoOpSemanticScorer(),
        license: any LicenseProviding = NoOpLicenseProvider(),
        indexing: any StoreIndexing = NoOpStoreIndexer(),
        markdownExport: any MarkdownExporting = NoOpMarkdownExporter(),
        linkSnapshotting: any LinkSnapshotting = NoOpLinkSnapshotter(),
        smartSearches: any SmartSearchProviding = NoOpSmartSearchProvider(),
        entities: any EntityProviding = NoOpEntityProvider(),
        additions: HistoryWindowAdditions = .none,
        webhooks: DiscordWebhookController? = nil,
        calendar: Calendar = .current,
        currentDate: @escaping @Sendable () -> Date = Date.init
    ) {
        let session = StoreSession(store: store, indexing: indexing)
        catalog.open(session)
        self.init(
            session: session,
            catalog: catalog,
            preferences: preferences,
            settings: settings,
            snapshot: snapshot ?? store.snapshot(preparing: false, digestingContent: true),
            desktop: desktop,
            features: ProFeatures(capabilities: ProCapabilities(
                enrichment: enrichment,
                indexing: indexing,
                license: license,
                markdownExport: markdownExport,
                semantic: semantic,
                linkSnapshotting: linkSnapshotting,
                smartSearches: smartSearches,
                entities: entities
            )),
            additions: additions,
            webhooks: webhooks,
            calendar: calendar,
            currentDate: currentDate
        )
        session.pauseWatcher()
        session.start(for: self, catalog: catalog, scan: nil)
    }

    /// Opens the history on a session of its own over another store, as the application
    /// does when its store is moved.
    func switchStore(to store: ItemStore) {
        session.stop()
        let next = StoreSession(store: store, indexing: NoOpStoreIndexer())
        catalog.open(next)
        open(next)
        next.pauseWatcher()
        next.start(for: self, catalog: catalog, scan: nil)
    }

    /// Waits until what the store holds now, and every change asked of the history so
    /// far, is shown.
    func waitUntilShown() async {
        await session.waitUntilIdle()
        await waitForQuery()
    }
}

/// Unified host settings in a temporary directory, with a cleanup closure removing that directory.
func temporaryHostSettings() throws -> (HostSettingsStore, () -> Void) {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: "LikeButtonSettingsTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = HostSettingsStore(file: directory.appending(path: "settings.json"))
    return (store, { try? FileManager.default.removeItem(at: directory) })
}

/// Presses a key in a window, as the keyboard does: the event goes to whatever in the
/// window has the keyboard.
@MainActor
func pressKey(_ characters: String, modifiers: NSEvent.ModifierFlags = [], keyCode: UInt16 = 0, in window: NSWindow) throws {
    window.sendEvent(try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, characters: characters,
        charactersIgnoringModifiers: characters.lowercased(), isARepeat: false, keyCode: keyCode
    )))
}

/// The keys that are not letters or digits, as the keyboard sends them.
enum SpecialKey {
    case leftArrow, rightArrow, upArrow, downArrow, delete, escape

    var characters: String {
        switch self {
        case .leftArrow: String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        case .rightArrow: String(UnicodeScalar(NSRightArrowFunctionKey)!)
        case .upArrow: String(UnicodeScalar(NSUpArrowFunctionKey)!)
        case .downArrow: String(UnicodeScalar(NSDownArrowFunctionKey)!)
        case .delete: "\u{7F}"
        case .escape: "\u{1B}"
        }
    }

    var keyCode: UInt16 {
        switch self {
        case .leftArrow: 123
        case .rightArrow: 124
        case .downArrow: 125
        case .upArrow: 126
        case .delete: 51
        case .escape: 53
        }
    }
}

@MainActor
func pressKey(_ key: SpecialKey, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) throws {
    let arrows: [SpecialKey] = [.leftArrow, .rightArrow, .upArrow, .downArrow]
    let flags = arrows.contains(key) ? modifiers.union([.numericPad, .function]) : modifiers
    try pressKey(key.characters, modifiers: flags, keyCode: key.keyCode, in: window)
}

/// A drawing of the items' side of the window, written to `LIKE_BUTTON_RENDER_DIRECTORY` when that is set.
///
/// - Parameter appearance: the appearance it is drawn in; nil for the one the tests run in.
@MainActor
func render(_ history: History, size: NSSize, appearance: NSAppearance? = nil, named name: String) async throws -> NSBitmapImageRep {
    let hosting = NSHostingView(rootView: HistoryContent(history: history).frame(width: size.width, height: size.height))
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = appearance
    window.contentView = hosting
    hosting.layoutSubtreeIfNeeded()
    // The items' side asks for the shown items again when it appears.
    await history.waitUntilShown()
    try await Task.sleep(for: .milliseconds(400))
    let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    if let directory = ProcessInfo.processInfo.environment["LIKE_BUTTON_RENDER_DIRECTORY"] {
        let url = URL(fileURLWithPath: directory, isDirectory: true).appending(path: "\(name).png")
        try bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
    return bitmap
}

/// A drawing of a whole window, title bar and toolbar with its content, written to
/// `LIKE_BUTTON_RENDER_DIRECTORY` when that is set. The window is never shown, so its
/// toolbar is drawn as an inactive window's is, and a scrolling grid inside it is not
/// drawn at all: this shows the toolbar, and `render(_:size:named:)` the content.
@MainActor
func render(_ window: NSWindow, named name: String) throws -> NSBitmapImageRep {
    // The frame around the content holds the title bar, and so the toolbar.
    let frame = try #require(window.contentView?.superview)
    let bitmap = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
    frame.cacheDisplay(in: frame.bounds, to: bitmap)
    if let directory = ProcessInfo.processInfo.environment["LIKE_BUTTON_RENDER_DIRECTORY"] {
        let url = URL(fileURLWithPath: directory, isDirectory: true).appending(path: "\(name).png")
        try bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
    return bitmap
}

/// A guide to System Settings that opens nothing: it counts the times it is shown, and
/// `grant()` does what the guide does once the permission is granted there.
@MainActor
final class StubSettingsGuide: SettingsGuide {
    let instruction = "Switch on Universal Like Button under the list in System Settings."
    private(set) var shownCount = 0
    private var onGrant: (() -> Void)?

    func show(onGrant: @escaping () -> Void) {
        shownCount += 1
        self.onGrant = onGrant
    }

    func grant() {
        onGrant?()
    }
}
