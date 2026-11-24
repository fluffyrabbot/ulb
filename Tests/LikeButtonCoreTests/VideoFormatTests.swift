import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct VideoFormatTests {
    @Test func filenameExtensionRecognisesContainerMagicBytes() {
        func ftyp(_ brand: String) -> Data {
            Data([0x00, 0x00, 0x00, 0x18]) + Data("ftyp".utf8) + Data(brand.utf8)
        }
        let ebmlHeader = Data([0x1A, 0x45, 0xDF, 0xA3, 0x9F, 0x42, 0x82, 0x88])
        let webm = ebmlHeader + Data("webm".utf8)
        let mkv = ebmlHeader + Data("matroska".utf8)

        for brand in ["isom", "mp42", "M4V ", "3gp4"] {
            #expect(VideoFormat.filenameExtension(ofFileStartingWith: ftyp(brand)) == "mp4", "\(brand)")
        }
        #expect(VideoFormat.filenameExtension(ofFileStartingWith: ftyp("qt  ")) == "mov")
        for nonVideoBrand in ["heic", "avif", "mif1", "M4A "] {
            #expect(VideoFormat.filenameExtension(ofFileStartingWith: ftyp(nonVideoBrand)) == nil, "\(nonVideoBrand)")
        }
        #expect(VideoFormat.filenameExtension(ofFileStartingWith: webm) == "webm")
        #expect(VideoFormat.filenameExtension(ofFileStartingWith: mkv) == "mkv")
        #expect(VideoFormat.filenameExtension(ofFileStartingWith: Data("GIF89a".utf8)) == nil)
        #expect(VideoFormat.filenameExtension(ofFileStartingWith: Data([0x00, 0x01])) == nil)
    }

    @Test func isVideoMatchesCommonAndSystemVideoExtensions() {
        for name in ["clip.mp4", "CLIP.MOV", "movie.webm", "talk.mkv", "sample.m4v", "stream.avi"] {
            #expect(VideoFormat.isVideo(fileName: name), "\(name)")
        }
        #expect(VideoFormat.isVideo(filenameExtension: "WEBM"))
        #expect(!VideoFormat.isVideo(fileName: "photo.png"))
        #expect(!VideoFormat.isVideo(fileName: "document.pdf"))
        #expect(!VideoFormat.isVideo(fileName: "README"))
        #expect(!VideoFormat.isVideo(filenameExtension: ""))
    }
}
