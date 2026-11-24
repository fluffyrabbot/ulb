import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct CoreDomainTests {
    @Test func typedIdentifiersSerializeAsBareJSONStringsAndDictionaryKeys() throws {
        let reactionID: ReactionID = "heart"
        let itemID: ItemID = "❤️ Love/note.txt"
        let groupID: ReactionGroupID = "group-1"

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        struct Payload: Codable, Equatable {
            let reaction: ReactionID
            let item: ItemID
            let group: ReactionGroupID
        }

        let payload = Payload(reaction: reactionID, item: itemID, group: groupID)
        let data = try encoder.encode(payload)
        let jsonObject = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(jsonObject["reaction"] as? String == "heart")
        #expect(jsonObject["item"] as? String == "❤️ Love/note.txt")
        #expect(jsonObject["group"] as? String == "group-1")
        #expect(try decoder.decode(Payload.self, from: data) == payload)

        let counts: [ReactionID: Int] = ["heart": 2]
        let dictData = try encoder.encode(counts)
        let dictJSON = try #require(try JSONSerialization.jsonObject(with: dictData) as? [String: Int])
        #expect(dictJSON == ["heart": 2])
        #expect(try decoder.decode([ReactionID: Int].self, from: dictData) == counts)

        #expect(ReactionID("alpha") < ReactionID("beta"))
        #expect(ItemID("a/1") < ItemID("b/1"))
        #expect(ReactionGroupID("g1") < ReactionGroupID("g2"))
    }

    @Test func webURLValidatesSchemesHostsByteLimitsWhitespaceAndSiteNormalization() {
        #expect(WebURL(string: "https://WWW.Example.COM/path")?.normalizedSite == "example.com")
        #expect(WebURL(string: "http://example.org")?.scheme == "http")
        #expect(WebURL(string: "  https://example.com/trimmed\n", trimWhitespace: true)?.url.absoluteString == "https://example.com/trimmed")
        #expect(WebURL(string: "https://example.com/has space", trimWhitespace: true) == nil)
        #expect(WebURL(string: "ftp://example.com/file") == nil)
        #expect(WebURL(string: "file:///tmp/file") == nil)
        #expect(WebURL(string: "https:///no-host") == nil)
        #expect(WebURL(string: "https://example.com", maximumByteLength: 10) == nil)
        #expect(WebURL.normalizeSiteHost("WWW.GitHub.com") == "github.com")
    }

    @Test func iniParserHandlesSectionsCaseInsensitivityWhitespaceAndEmptyValues() {
        let crlf = "[Other]\r\nURL=https://wrong.example\r\n[internetshortcut]\r\n  url =  https://right.example/path  \r\n"
        #expect(INIParser.value(forKey: "URL", inSection: "InternetShortcut", of: crlf) == "https://right.example/path")

        let lf = "[ZoneTransfer]\nZoneId=3\nEmptyKey=   \nReferrerUrl=https://page.example\n"
        #expect(INIParser.value(forKey: "emptykey", inSection: "ZoneTransfer", of: lf) == nil)
        #expect(INIParser.value(forKey: "referrerurl", inSection: "zonetransfer", of: lf) == "https://page.example")
        #expect(INIParser.value(forKey: "URL", inSection: "Missing", of: crlf) == nil)
    }

    @Test func portableFileNameEnforcesDeviceNamesAndUTF8ByteBoundsPreservingSuffix() {
        #expect(PortableFileName.isDeviceName("COM0"))
        #expect(PortableFileName.isDeviceName("lpt0.txt"))
        #expect(PortableFileName.isDeviceName("COM9"))
        #expect(PortableFileName.isDeviceName("LPT9"))
        #expect(PortableFileName.isDeviceName("NUL"))
        #expect(!PortableFileName.isDeviceName("Notebook"))

        // 80 four-byte emoji (320 UTF-8 bytes) exceeds the 255-byte component ceiling.
        let emojiStem = String(repeating: "🔥", count: 80)
        let first = UniqueNameAllocator.fileName(stem: emojiStem, copyNumber: 1, fileExtension: "png")
        let second = UniqueNameAllocator.fileName(stem: emojiStem, copyNumber: 2, fileExtension: "png")
        #expect(first.utf8.count <= PortableFileName.maximumFileNameUTF8Bytes)
        #expect(second.utf8.count <= PortableFileName.maximumFileNameUTF8Bytes)
        #expect(first.hasSuffix(".png"))
        #expect(second.hasSuffix(" 2.png"))
        #expect(first != second)
        #expect(String(decoding: Data(second.utf8), as: UTF8.self) == second)

        // CJK 3-byte characters without extension also preserve collision suffix and never end cleanly in dot/space.
        let cjkStem = String(repeating: "漢", count: 100)
        let secondNoExt = UniqueNameAllocator.fileName(stem: cjkStem, copyNumber: 2, fileExtension: "")
        #expect(secondNoExt.utf8.count <= PortableFileName.maximumFileNameUTF8Bytes)
        #expect(secondNoExt.hasSuffix(" 2"))
    }

    @Test func svgEscapesAttributeCharactersAndResourceDirectoriesAreNonNil() throws {
        #expect(TablerIconSet.directory != nil)
        #expect(FluentEmojiSet.directory != nil)
        #expect(SVGFormat.escapeAttribute(#"a&b"c'd<e>f"#) == "a&amp;b&quot;c&#39;d&lt;e&gt;f")

        let injectedFill = #"#FF0000" onload="alert('xss')"#
        let tablerSVG = try #require(TablerIconSet.svg(named: "heart", fill: injectedFill))
        #expect(tablerSVG.contains(##"fill="#FF0000&quot; onload=&quot;alert(&#39;xss&#39;)""##))
        #expect(!tablerSVG.contains(#"onload="alert"#))

        let fluentSVG = try #require(FluentEmojiSet.svg(named: "fluent-fox", fill: injectedFill))
        #expect(fluentSVG.contains(##"fill="#FF0000&quot; onload=&quot;alert(&#39;xss&#39;)""##))
        #expect(!fluentSVG.contains(#"onload="alert"#))
    }

    @Test func streamingItemExportMatchesSnapshotLinesIncludingLongTextItems() throws {
        let temporary = try TemporaryStore()
        let reaction = try #require(temporary.store.reactions().first)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let longBody = String(repeating: "a", count: ItemStore.textPreviewByteLimit) + " beyond-preview-marker"
        _ = try temporary.store.save(Capture(content: .text(longBody), title: "Long note"), reaction: reaction, method: .clipboard, date: date)
        _ = try temporary.store.save(
            Capture(content: .link(URL(string: "https://example.com/item")!), title: "Link item"),
            reaction: reaction, method: .drop, date: date.addingTimeInterval(60)
        )

        let outFile = temporary.directory.appending(path: "stream.jsonl")
        FileManager.default.createFile(atPath: outFile.path(percentEncoded: false), contents: nil)
        let handle = try FileHandle(forWritingTo: outFile)
        let count = try ItemExport.write(temporary.store, to: handle)
        try handle.close()

        #expect(count == 2)
        let streamedData = try Data(contentsOf: outFile)
        let expectedData = Data(ItemExport.lines(of: temporary.store.snapshot(), store: temporary.store).joined())
        #expect(streamedData == expectedData)
        let streamedText = String(decoding: streamedData, as: UTF8.self)
        #expect(streamedText.contains("beyond-preview-marker"))
    }
}
