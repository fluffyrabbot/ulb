import AppKit
import Testing
import LikeButtonCore
@testable import LikeButtonMacOS

@MainActor
@Suite struct PasteboardReaderTests {
    @Test func webAddressWithNameBecomesTitledLink() {
        let pasteboard = temporaryPasteboard([
            (.URL, Data("https://example.com/article".utf8)),
            (NSPasteboard.PasteboardType("public.url-name"), Data("An article".utf8)),
            (.string, Data("https://example.com/article".utf8)),
        ])
        defer { pasteboard.releaseGlobally() }
        #expect(PasteboardReader.captures(from: pasteboard) == [
            Capture(content: .link(URL(string: "https://example.com/article")!), title: "An article"),
        ])
    }

    @Test func tiffImageIsStoredAsPNG() throws {
        let pasteboard = temporaryPasteboard([(.tiff, imageData(.tiff))])
        defer { pasteboard.releaseGlobally() }
        let capture = try #require(PasteboardReader.captures(from: pasteboard).first)
        guard case .image(let data, let typeIdentifier) = capture.content else {
            Issue.record("expected an image, got \(capture.content)")
            return
        }
        #expect(typeIdentifier == "public.png")
        #expect(data.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        let decoded = try #require(NSBitmapImageRep(data: data))
        #expect(decoded.pixelsWide == 8)
        #expect(decoded.colorAt(x: 4, y: 4)?.alphaComponent == 1)
    }

    @Test func fileAddressBecomesFile() {
        let pasteboard = temporaryPasteboard([(.fileURL, Data("file:///tmp/photo.png".utf8))])
        defer { pasteboard.releaseGlobally() }
        #expect(PasteboardReader.captures(from: pasteboard).map(\.content) == [.file(URL(fileURLWithPath: "/tmp/photo.png"))])
    }

    @Test func unsupportedContentYieldsNoCapture() {
        let pasteboard = temporaryPasteboard([(.html, Data("<b>bold</b>".utf8))])
        defer { pasteboard.releaseGlobally() }
        #expect(PasteboardReader.captures(from: pasteboard).isEmpty)
        #expect(PasteboardReader.filePromiseReceivers(in: pasteboard).isEmpty)
    }

    @Test func acceptedTypesIncludeFilePromises() {
        let accepted = Set(PasteboardReader.acceptedTypes.map(\.rawValue))
        #expect(accepted.isSuperset(of: NSFilePromiseReceiver.readableDraggedTypes))
        #expect(accepted.isSuperset(of: ["public.file-url", "public.url", "public.utf8-plain-text", "public.png", "public.tiff"]))
    }
}
