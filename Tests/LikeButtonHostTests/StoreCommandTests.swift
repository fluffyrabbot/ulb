import Foundation
import Testing
@testable import LikeButtonCore
@testable import LikeButtonHost

@Suite struct StoreCommandTests {
    @Test func shareStorageMakesDuplicatesShareAndSaysWhatItDid() throws {
        let temporary = try TemporaryStore()
        let store = temporary.store
        let clip = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 &* 13) })
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        var saved: [Item] = []
        for (number, reaction) in Reaction.standard.prefix(2).enumerated() {
            let folder = temporary.directory.appending(path: "source-\(number)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: "clip.mp4")
            try clip.write(to: file)
            saved.append(try store.save(Capture(content: .file(file)), reaction: reaction, method: .drop, date: date))
        }
        #expect(StoreCommand.isNamed(in: ["like-button-host", "share-storage"]))

        let rootDirectory = store.rootDirectory
        let errorOutput = Pipe()
        let status = StoreCommand.run(
            arguments: ["like-button-host", "share-storage", "--store", rootDirectory.path(percentEncoded: false)],
            storeDirectory: { (rootDirectory, false) },
            input: Pipe().fileHandleForReading,
            output: Pipe().fileHandleForWriting,
            errorOutput: errorOutput.fileHandleForWriting
        )
        try errorOutput.fileHandleForWriting.close()
        let said = String(decoding: try errorOutput.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)

        #expect(try saved.map { try Data(contentsOf: store.fileURL(of: $0)) } == [clip, clip])
        #if canImport(Darwin)
        #expect(status == 0)
        #expect(said.hasPrefix("1 file in "))
        #expect(said.contains("\(clip.count) bytes are no longer kept twice."))
        #else
        // A file system that cannot share storage is said to be one, and nothing is changed.
        #expect(status == 0 ? said.hasPrefix("1 file in ") : said.contains("cannot share storage"))
        #endif
    }
}
