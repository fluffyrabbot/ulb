// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct StorageBoundaryTests {
    @Test func shortcutsRejectDeclarationsAndInjectedFields() throws {
        let temporary = try TemporaryStore()
        let xml = temporary.directory.appending(path: "link.webloc")
        let declaration = "<!DOCTYPE plist [<!ENTITY title 'Example'>]>"
        let document = declaration + "<plist><dict><key>URL</key><string>https://example.org</string></dict></plist>"
        for encoding in [String.Encoding.utf8, .utf16] {
            try #require(document.data(using: encoding)).write(to: xml)
            #expect(LinkFile.url(in: xml) == nil)
        }
        for (name, content) in [
            ("shortcut.url", "[InternetShortcut]\nURL=https://example.org\nURL=https://example.net\n"),
            ("shortcut.url", "[InternetShortcut]\nURL=https://example.org\0suffix"),
            ("shortcut.desktop", "[Desktop Entry]\nType=Link\nURL=https://example.org\nExec=ignored\n"),
        ] {
            let file = temporary.directory.appending(path: name)
            try Data(content.utf8).write(to: file)
            #expect(LinkFile.url(in: file) == nil)
        }
        #expect(throws: (any Error).self) {
            try LinkFile.internetShortcut(linkingTo: #require(URL(string: "https://example.org/%0A")))
        }
    }

    @Test func archivesRejectOversizeAndDeepJSONAndSkipUnsafeSchemes() throws {
        let data = Data(repeating: 32, count: ArchiveImporter.maximumBytes + 1)
        #expect(throws: (any Error).self) { try NetscapeBookmarkParser.parse(data) }
        let nested = String(repeating: "[", count: 65) + String(repeating: "]", count: 65)
        #expect(throws: (any Error).self) { try GitHubStarsParser.parse(Data(nested.utf8)) }
        let store = try TemporaryStore()
        let entries = ["javascript:foo", "file:///tmp/foo", "vbscript:foo", "data:,foo"].map {
            ImportedEntry(url: URL(string: $0)!, captureDate: Date())
        }
        let report = try ArchiveImportCoordinator().run(ParsedArchive(entries: entries), in: store.store)
        #expect(report.importedCount == 0)
        #expect(report.leftOutCount == entries.count)
    }

    @Test func oversizedAttributesDoNotReplaceExistingData() throws {
        let temporary = try TemporaryStore()
        let file = temporary.directory.appending(path: "record")
        try Data().write(to: file)
        try ExtendedAttribute.set("io.example.bound", to: Data([42]), on: file)
        #expect(throws: ExtendedAttribute.Failure.lackOfRoom) {
            try ExtendedAttribute.set("io.example.bound", to: Data(count: ExtendedAttribute.maximumSize + 1), on: file)
        }
        #expect(ExtendedAttribute.value("io.example.bound", of: file) == Data([42]))
    }

    #if !os(Windows)
    @Test func symlinkedInputsAndStagingCannotAccessSiblingFiles() throws {
        let temporary = try TemporaryStore()
        let outside = temporary.directory.appending(path: "outside.txt")
        try Data("unchanged".utf8).write(to: outside)
        let store = temporary.store
        let reaction = try #require(store.reactions().first)
        let link = store.folder(of: reaction).appending(path: "link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(store.snapshot().items.isEmpty)
        #expect(throws: (any Error).self) { try ArchiveImporter.readFile(link) }
        try FileManager.default.createSymbolicLink(at: store.incomingDirectory, withDestinationURL: temporary.directory)
        #expect(throws: (any Error).self) { try store.save(Capture(content: .text("text")), reaction: reaction, method: .drop) }
        #expect(store.removeAbandonedStaging(olderThan: -1) == 0)
        try FileManager.default.createSymbolicLink(at: store.moveMarker, withDestinationURL: outside)
        try store.writeMoveMarker()
        #expect(try Data(contentsOf: outside) == Data("unchanged".utf8))
        #expect(try Data(contentsOf: store.moveMarker) == Data("moving\n".utf8))
    }
    #endif
}
