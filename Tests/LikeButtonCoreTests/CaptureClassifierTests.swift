import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct CaptureClassifierTests {
    private func representation(_ typeIdentifier: String, _ string: String) -> Representation {
        Representation(typeIdentifier: typeIdentifier, data: Data(string.utf8))
    }

    @Test func fileAddressWinsOverEveryOtherRepresentation() {
        let capture = CaptureClassifier.capture(from: [
            Representation(typeIdentifier: "public.png", data: Data([1, 2, 3])),
            representation("public.utf8-plain-text", "photo.png"),
            representation("public.file-url", "file:///tmp/photo.png"),
        ])
        #expect(capture?.content == .file(URL(fileURLWithPath: "/tmp/photo.png")))
    }

    @Test func imageDraggedFromBrowserKeepsItsWebAddressAndTitle() {
        let capture = CaptureClassifier.capture(from: [
            Representation(typeIdentifier: "public.tiff", data: Data([9, 9])),
            Representation(typeIdentifier: "public.jpeg", data: Data([1, 2, 3])),
            representation("public.url", "https://example.com/cat.jpg"),
            representation("public.url-name", "A cat"),
        ])
        #expect(capture?.content == .image(Data([1, 2, 3]), typeIdentifier: "public.jpeg"))
        #expect(capture?.sourceURL == URL(string: "https://example.com/cat.jpg"))
        #expect(capture?.title == "A cat")
    }

    @Test func tiffIsUsedWhenItIsTheOnlyImageFormat() {
        let capture = CaptureClassifier.capture(from: [
            Representation(typeIdentifier: "public.tiff", data: Data([9, 9])),
        ])
        #expect(capture?.content == .image(Data([9, 9]), typeIdentifier: "public.tiff"))
    }

    @Test func webAddressBecomesLinkWithTitle() {
        let capture = CaptureClassifier.capture(from: [
            representation("public.url", "https://example.com/article"),
            representation("public.url-name", "An article"),
            representation("public.utf8-plain-text", "https://example.com/article"),
        ])
        #expect(capture == Capture(content: .link(URL(string: "https://example.com/article")!), title: "An article"))
    }

    @Test func textThatIsOneWebAddressBecomesLink() {
        let capture = CaptureClassifier.capture(from: [
            representation("public.utf8-plain-text", "  https://example.com/a?b=c\n"),
        ])
        #expect(capture?.content == .link(URL(string: "https://example.com/a?b=c")!))
    }

    @Test(arguments: ["see https://example.com", "example", "ftp://example.com/file", "https://"])
    func otherTextStaysText(text: String) {
        let capture = CaptureClassifier.capture(from: [representation("public.utf8-plain-text", text)])
        #expect(capture?.content == .text(text))
    }

    @Test func nothingUsableYieldsNoCapture() {
        #expect(CaptureClassifier.capture(from: []) == nil)
        #expect(CaptureClassifier.capture(from: [representation("public.utf8-plain-text", "  \n")]) == nil)
        #expect(CaptureClassifier.capture(from: [representation("public.html", "<b>bold</b>")]) == nil)
        #expect(CaptureClassifier.capture(from: [Representation(typeIdentifier: "public.png", data: Data())]) == nil)
        #expect(CaptureClassifier.capture(from: [representation("public.url", "javascript:alert(1)")]) == nil)
        #expect(CaptureClassifier.capture(from: [representation("public.url", "ssh://example.com")]) == nil)
    }
}
