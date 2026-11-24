import Foundation
import LikeButtonCore
@testable import LikeButtonHost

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

/// Collects values from `@Sendable` closures.
final class Recorder<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Value] = []

    func record(_ value: Value) {
        lock.withLock { storage.append(value) }
    }

    var values: [Value] {
        lock.withLock { storage }
    }
}

/// A whole PNG file: one transparent pixel.
let smallestPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

/// What a test asks of one request. Each goes through `validate`, the one way the host
/// reads a request, so what a test sees refused is what the host refuses.
extension BrowserCapturePlanner {
    static func validate(_ request: BrowserRequest, reactions: [Reaction]) throws -> ValidatedBrowserRequest {
        try validate(request) { reactions }
    }

    /// What to do with a `save` request under one of the standard reactions.
    static func plan(for request: BrowserRequest) throws -> BrowserCapturePlan {
        guard case .save(_, let plan) = try validate(request, reactions: Reaction.standard) else {
            throw BrowserRequestError.missingKind
        }
        return plan
    }

    /// The reaction a `save` request names, among those given.
    static func reaction(for request: BrowserRequest, among reactions: [Reaction]) throws -> Reaction {
        guard case .save(let reaction, _) = try validate(request, reactions: reactions) else {
            throw BrowserRequestError.missingReaction
        }
        return reaction
    }

    /// The copy a `note-copy` request reports.
    static func pageCopy(in request: BrowserRequest) throws -> PageCopy {
        guard case .noteCopy(let copy) = try validate(request, reactions: []) else {
            throw BrowserRequestError.unreadable
        }
        return copy
    }

    /// The external reaction a request reports given or taken back.
    static func externalReactionEvent(in request: BrowserRequest) throws -> ExternalReactionEvent {
        switch try validate(request, reactions: []) {
        case .recordExternalReaction(let event), .withdrawExternalReaction(let event): return event
        default: throw BrowserRequestError.missingExternalReaction
        }
    }
}
