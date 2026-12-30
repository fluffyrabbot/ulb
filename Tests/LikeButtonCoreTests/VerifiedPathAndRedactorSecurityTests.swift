// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct VerifiedPathAndRedactorSecurityTests {
    @Test func secretRedactorScrubsStripeSecretKeysWithoutOvermatching() {
        let liveKey = ["sk", "live", String(repeating: "a", count: 24)].joined(separator: "_")
        let testKey = ["sk", "test", String(repeating: "b", count: 24)].joined(separator: "_")
        let liveResult = MCPSecretRedactor.redact("Stripe live: \(liveKey)")
        #expect(liveResult.redactionCount == 1)
        #expect(liveResult.text == "Stripe live: [REDACTED:API_KEY]")

        let testResult = MCPSecretRedactor.redact("Stripe test: \(testKey)")
        #expect(testResult.redactionCount == 1)
        #expect(testResult.text == "Stripe test: [REDACTED:API_KEY]")

        let benign = ["task", "live", String(repeating: "a", count: 24)].joined(separator: "_")
        let benignResult = MCPSecretRedactor.redact(benign)
        #expect(benignResult.redactionCount == 0)
        #expect(benignResult.text == benign)
    }

    #if !os(Windows)
    @Test func verifiedPathRejectsPercentEncodedSlashTraversalAndSymlinkEscape() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(component: "VerifiedPathSec-\(UUID().uuidString)", directoryHint: .isDirectory)
        let base = root.appending(component: "base", directoryHint: .isDirectory)
        let escape = base.appending(component: "escape", directoryHint: .isDirectory)
        let outside = root.appending(component: "outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: escape, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let link = base.appending(component: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        let baseString = URL(fileURLWithPath: base.path, isDirectory: true).absoluteString
        let symlinkEscape = try #require(URL(string: baseString + "link%2Fchild"))
        #expect(throws: (any Error).self) {
            try VerifiedPath.ensureDirectory(symlinkEscape, create: true)
        }
        #expect(!FileManager.default.fileExists(atPath: outside.appending(component: "child").path))

        let dotdotEscape = try #require(URL(string: baseString + "escape%2F..%2F..%2Foutside/pwn.txt"))
        #expect(throws: (any Error).self) {
            try VerifiedPath.write(Data("escaped".utf8), to: dotdotEscape)
        }
        #expect(!FileManager.default.fileExists(atPath: outside.appending(component: "pwn.txt").path))

        let absoluteSegment = try #require(URL(string: baseString + "%2Fetc/hosts"))
        #expect(throws: (any Error).self) { try VerifiedPath.validate(absoluteSegment) }

        let encodedLeaf = try #require(URL(string: baseString + "sub%2Fleaf.txt"))
        #expect(throws: (any Error).self) { try VerifiedPath.validate(encodedLeaf) }

        let nulURL = try #require(URL(string: baseString + "bad%00name.txt"))
        #expect(throws: (any Error).self) { try VerifiedPath.validate(nulURL) }

        // Positive cases: POSIX backslash in filename, literal `%2F` via fileURLWithPath, and directory URLs.
        let backslashFile = base.appending(component: #"a\b.txt"#)
        try VerifiedPath.write(Data("ok".utf8), to: backslashFile)
        #expect(FileManager.default.fileExists(atPath: backslashFile.path))

        let literalPercentFile = URL(fileURLWithPath: base.appending(component: "100%2F.txt").path)
        try VerifiedPath.write(Data("ok".utf8), to: literalPercentFile)
        #expect(FileManager.default.fileExists(atPath: literalPercentFile.path))

        try VerifiedPath.validate(URL(fileURLWithPath: base.path, isDirectory: true))
    }
    #endif
}
