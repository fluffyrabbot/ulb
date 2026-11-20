import Foundation
import LikeButtonCore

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
