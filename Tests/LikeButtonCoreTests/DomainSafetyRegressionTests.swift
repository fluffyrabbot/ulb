// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct DomainSafetyRegressionTests {
    private static func sanitizedHTML(_ html: String) throws -> String {
        let snapshot = try InertWebArchiveExtractor.sanitizeBoundedHTML(Data(html.utf8))
        return String(decoding: snapshot.sanitizedHTML, as: UTF8.self)
    }

    @Test("Raw-text script/style containing '<' or unclosed comments does not swallow trailing document")
    func rawTextContainersPreserveTrailingDocument() throws {
        let scriptHTML = """
        <html><body>
        <script>if (1 < 2) { for (let i = 0; i<n; i++) { alert("payload"); } }</script>
        <p>Visible after script</p>
        </body></html>
        """
        let extracted = try #require(InertWebArchiveExtractor.extractHTML(data: Data(scriptHTML.utf8)))
        #expect(!extracted.plainText.contains("alert"))
        #expect(extracted.plainText.contains("Visible after script"))
        #expect(!extracted.wasTruncated)

        let sanitized = try Self.sanitizedHTML(scriptHTML)
        #expect(!sanitized.lowercased().contains("<script"))
        #expect(sanitized.contains("Visible after script"))

        let styleHTML = """
        <html><body>
        <style>p { color: red; } /* a < b */</style>
        <p>Visible after style</p>
        </body></html>
        """
        let styleExtracted = try #require(InertWebArchiveExtractor.extractHTML(data: Data(styleHTML.utf8)))
        #expect(styleExtracted.plainText.contains("Visible after style"))
        #expect(!styleExtracted.plainText.contains("color: red"))
        let styleSanitized = try Self.sanitizedHTML(styleHTML)
        #expect(styleSanitized.contains("Visible after style"))
        #expect(styleSanitized.contains(#"\3c "#))

        let commentScriptHTML = "<html><body><script><!-- unclosed comment </script><p>After comment script</p></body></html>"
        let commentExtracted = try #require(InertWebArchiveExtractor.extractHTML(data: Data(commentScriptHTML.utf8)))
        #expect(commentExtracted.plainText.contains("After comment script"))

        let embedHTML = #"<html><body><embed src="https://evil.example/plugin.swf"><p>After void embed</p></body></html>"#
        let embedExtracted = try #require(InertWebArchiveExtractor.extractHTML(data: Data(embedHTML.utf8)))
        #expect(embedExtracted.plainText.contains("After void embed"))
        #expect(embedExtracted.omittedResourceCount >= 1)
        let embedSanitized = try Self.sanitizedHTML(embedHTML)
        #expect(!embedSanitized.lowercased().contains("<embed"))
        #expect(embedSanitized.contains("After void embed"))
    }

    @Test("Slash-separated and combining-mark-adjacent attributes are stripped while preserving unquoted slash values")
    func slashAndCombiningMarkAttributesHandledSafely() throws {
        let payloads = [
            #"<img /onerror="alert(1)" src="https://tracker.example/pixel.png">"#,
            #"<img/onerror="alert(1)" src="https://tracker.example/pixel.png">"#,
            #"<p a/onclick="alert(1)">Text</p>"#,
            "<a title=\"x\"\u{0301} onclick=\"alert(1)\">Text</a>",
        ]
        for payload in payloads {
            let sanitized = try Self.sanitizedHTML("<html><body>\(payload)</body></html>")
            let lower = sanitized.lowercased()
            #expect(!lower.contains("onerror"), "Event handler leaked in: \(sanitized)")
            #expect(!lower.contains("onclick"), "Event handler leaked in: \(sanitized)")
        }

        let slashURI = try Self.sanitizedHTML(#"<html><body><a /href="javascript:alert(1)">Click</a></body></html>"#)
        #expect(!slashURI.lowercased().contains("href="))
        #expect(!slashURI.lowercased().contains("javascript:"))

        let unquotedSlash = try Self.sanitizedHTML(#"<html><body><img src=x/y alt="ok"></body></html>"#)
        #expect(unquotedSlash.contains(#"src="x/y""#))
    }

    @Test("Entity-encoded javascript URIs are stripped while benign query ampersands survive")
    func entityObfuscatedJavascriptURIsStripped() throws {
        let dangerous = [
            #"<a href="&#106;avascript:alert(1)">Click</a>"#,
            #"<a href="&#x6a;avascript:alert(1)">Click</a>"#,
            #"<a href="&#106avascript:alert(1)">Click</a>"#,
            #"<a href="&#0000000000000106;avascript:alert(1)">Click</a>"#,
            #"<a href="javascript&colon;alert(1)">Click</a>"#,
            #"<a href="java&Tab;script:alert(1)">Click</a>"#,
            #"<a href="java&NewLine;script:alert(1)">Click</a>"#,
        ]
        for payload in dangerous {
            let sanitized = try Self.sanitizedHTML("<html><body>\(payload)</body></html>")
            let lower = sanitized.lowercased()
            #expect(!lower.contains("href="), "Dangerous href survived: \(sanitized)")
            #expect(!lower.contains("avascript"), "Dangerous URI text survived: \(sanitized)")
        }

        let benign = try Self.sanitizedHTML(#"<html><body><a href="https://e.example/?a=1&amp;b=2">Link</a></body></html>"#)
        #expect(benign.contains(#"href="https://e.example/?a=1&amp;b=2""#))
    }

    @Test("Tokenizer prevents quote-smuggled scripts, raw-text breakout, bogus declarations, CSP displacement, and meta refresh bypass")
    func tokenizerAndDocumentLevelHardening() throws {
        // S1: Quote outside attribute value & bogus declaration
        let smuggledAttr = try Self.sanitizedHTML(#"<html><body><p x"><script>alert(1)</script>">Safe</p></body></html>"#)
        #expect(!smuggledAttr.lowercased().contains("<script"))
        #expect(smuggledAttr.contains("Safe"))

        let bogusDecl = try Self.sanitizedHTML(#"<!x"><script>alert(1)</script>"><p>Safe</p>"#)
        #expect(!bogusDecl.lowercased().contains("<script"))
        #expect(bogusDecl.contains("Safe"))

        // S2: CSP and utf-8 meta precede all content (except doctype) even with decoy <head> inside <title>
        let decoyHead = try Self.sanitizedHTML("<html><title><head></title><body><p>Body</p></body></html>")
        let cspRange = try #require(decoyHead.range(of: "Content-Security-Policy"))
        let titleRange = try #require(decoyHead.range(of: "<title>"))
        #expect(cspRange.lowerBound < titleRange.lowerBound)
        #expect(decoyHead.contains(#"<meta charset="utf-8">"#))

        let withDoctype = try Self.sanitizedHTML("<!DOCTYPE html><html><body><p>Ok</p></body></html>")
        #expect(withDoctype.hasPrefix("<!DOCTYPE html>\n<meta charset=\"utf-8\">\n<meta http-equiv=\"Content-Security-Policy\""))

        // S3: Raw-text breakout via attribute quote inside <style>
        let styleBreakout = try Self.sanitizedHTML(#"<html><body><style><a title="</style><img src=x onerror=alert(1)>"></body></html>"#)
        #expect(!styleBreakout.lowercased().contains("onerror"))

        // S7: Entity-obfuscated meta refresh and foreign charset stripped
        let metaBypass = try Self.sanitizedHTML(
            #"<html><head><meta charset="iso-8859-1"><meta http-equiv="&#114;efresh" content="0;url=https://evil.example"></head><body><p>Hi</p></body></html>"#
        )
        #expect(!metaBypass.lowercased().contains("iso-8859-1"))
        #expect(!metaBypass.lowercased().contains("efresh"))

        // S8: SVG animate/set stripped
        let svgAnimate = try Self.sanitizedHTML(#"<svg><a href="https://example.com"><animate attributeName="href" to="javascript:alert(1)"/><set attributeName="href" to="javascript:alert(1)"/></a></svg>"#)
        #expect(!svgAnimate.lowercased().contains("<animate"))
        #expect(!svgAnimate.lowercased().contains("<set"))

        // S9: Literal '<' in text preserved cleanly
        let literalLT = "<p>1 < 2 and 3 > 2</p>"
        let ltExtracted = try #require(InertWebArchiveExtractor.extractHTML(data: Data(literalLT.utf8)))
        #expect(ltExtracted.plainText == "1 < 2 and 3 > 2")
        let ltSanitized = try Self.sanitizedHTML(literalLT)
        #expect(ltSanitized.contains("1 &lt; 2"))

        // S10: Video with only external poster is counted
        let videoPoster = #"<video poster="https://cdn.example/thumb.jpg"></video>"#
        let posterExtracted = try #require(InertWebArchiveExtractor.extractHTML(data: Data(videoPoster.utf8)))
        #expect(posterExtracted.omittedResourceCount >= 1)
    }

    @Test("ProductURLCanonicalizer and WebURL normalize trailing-dot hosts and dot-segment paths")
    func hostAndPathNormalizationGuards() throws {
        #expect(ProductURLCanonicalizer.isCheckoutOrPaymentURL(try #require(URL(string: "https://www.paypal.com./checkoutnow?token=abc"))))
        #expect(ProductURLCanonicalizer.isCheckoutOrPaymentURL(try #require(URL(string: "https://checkout.stripe.com./c/pay/cs_123"))))
        #expect(ProductURLCanonicalizer.isCheckoutOrPaymentURL(try #require(URL(string: "https://www.amazon.com./gp/buy/spc/handlers/display.html"))))
        #expect(ProductURLCanonicalizer.isCheckoutOrPaymentURL(try #require(URL(string: "https://shop.example/products/../checkout"))))
        #expect(!ProductURLCanonicalizer.isCheckoutOrPaymentURL(try #require(URL(string: "https://shop.example/checkout/../products/x"))))
        #expect(ProductURLCanonicalizer.isRetailShortlink(try #require(URL(string: "https://a.co./d/2abcXYZ"))))
        #expect(WebURL.normalizeSiteHost("www.Example.COM.") == "example.com")
        #expect(WebURL.canonicalSiteHost("example.com.") == "example.com")
    }

    @Test("PortableFileName strips alternating leading dots/spaces and escapes Windows device names")
    func portableFileNameLeadingDotsSpacesAndDeviceNames() {
        #expect(PortableFileName.safe(". hidden", maximumLength: 80) == "hidden")
        #expect(PortableFileName.safe(". .hidden", maximumLength: 80) == "hidden")
        #expect(PortableFileName.safe(". ", maximumLength: 80) == "")
        #expect(PortableFileName.name(stem: "NUL", fileExtension: "txt") == "NUL_.txt")
        #expect(PortableFileName.name(stem: "CON", fileExtension: "") == "CON_")
        #expect(PortableFileName.name(stem: "COM1.backup", fileExtension: "txt") == "COM1_.backup.txt")
        #expect(!PortableFileName.isDeviceName(PortableFileName.name(stem: "NUL", fileExtension: "txt")))
    }
}
