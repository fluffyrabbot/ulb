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
