import CryptoKit
import Foundation
import Testing
@testable import LikeButtonMacOS

@Suite struct BrowserIntegrationTests {
    /// `BrowserExtension/` at the root of the repository.
    private var extensionDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "BrowserExtension", directoryHint: .isDirectory)
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "LikeButtonTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// The Swift constants must name the extension and host the extension's own files define.
    @Test func constantsMatchTheExtensionsFiles() throws {
        let manifestData = try Data(contentsOf: extensionDirectory.appending(path: "manifest.json"))
        let manifest = try #require(JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        let encodedKey = try #require(manifest["key"] as? String)
        let key = try #require(Data(base64Encoded: encodedKey))
        let identifier = SHA256.hash(data: key).prefix(16)
            .flatMap { [$0 >> 4, $0 & 0x0F] }
            .map { String(UnicodeScalar(UInt8(ascii: "a") + $0)) }
            .joined()
        #expect(identifier == BrowserIntegration.extensionIdentifier)

        let protocolSource = try String(contentsOf: extensionDirectory.appending(path: "protocol.js"), encoding: .utf8)
        #expect(protocolSource.contains(#"export const HOST_NAME = "\#(BrowserIntegration.hostName)";"#))
        #expect(BrowserIntegration.hostName.wholeMatch(of: /[a-z0-9_]+(\.[a-z0-9_]+)*/) != nil)
    }

    @Test func manifestAllowsOnlyThisExtension() throws {
        let path = "/Applications/Universal Like Button.app/Contents/MacOS/Universal Like Button"
        let data = try BrowserIntegration.hostManifest(executablePath: path)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(manifest["name"] as? String == BrowserIntegration.hostName)
        #expect(manifest["path"] as? String == path)
        #expect(manifest["type"] as? String == "stdio")
        #expect(manifest["allowed_origins"] as? [String] == ["chrome-extension://\(BrowserIntegration.extensionIdentifier)/"])
    }

    @Test func manifestIsWrittenOnlyForBrowsersInUse() throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        for profile in ["Google/Chrome", "BraveSoftware/Brave-Browser"] {
            try FileManager.default.createDirectory(
                at: support.appending(path: profile, directoryHint: .isDirectory), withIntermediateDirectories: true
            )
        }

        let installation = try BrowserIntegration.install(executablePath: "/tmp/host", applicationSupportDirectory: support)

        #expect(installation.browserNames == ["Google Chrome", "Brave"])
        let fileName = "\(BrowserIntegration.hostName).json"
        let expected = [
            "Google/Chrome/NativeMessagingHosts/\(fileName)",
            "BraveSoftware/Brave-Browser/NativeMessagingHosts/\(fileName)",
        ]
        #expect(installation.files.map { $0.path(percentEncoded: false) } == expected.map {
            support.appending(path: $0).path(percentEncoded: false)
        })
        for file in installation.files {
            #expect(try Data(contentsOf: file) == BrowserIntegration.hostManifest(executablePath: "/tmp/host"))
        }
        for absent in ["Chromium", "Microsoft Edge"] {
            #expect(!FileManager.default.fileExists(atPath: support.appending(path: absent).path(percentEncoded: false)))
        }
    }

    @Test func braveAloneIsRegisteredThroughChromesDirectoryToo() throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        try FileManager.default.createDirectory(
            at: support.appending(path: "BraveSoftware/Brave-Browser", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        let installation = try BrowserIntegration.install(executablePath: "/tmp/host", applicationSupportDirectory: support)
        #expect(installation.browserNames == ["Brave"])
        #expect(installation.files.count == 2)
        #expect(installation.files.allSatisfy { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })
    }

    @Test func nothingIsWrittenWhenNoBrowserIsInUse() throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        let installation = try BrowserIntegration.install(executablePath: "/tmp/host", applicationSupportDirectory: support)
        #expect(installation == BrowserIntegration.Installation())
        #expect(try FileManager.default.contentsOfDirectory(atPath: support.path(percentEncoded: false)).isEmpty)
    }

    @Test func reinstallingReplacesAStaleExecutablePath() throws {
        let support = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: support) }
        try FileManager.default.createDirectory(
            at: support.appending(path: "Chromium", directoryHint: .isDirectory), withIntermediateDirectories: true
        )
        _ = try BrowserIntegration.install(executablePath: "/old/host", applicationSupportDirectory: support)
        let installation = try BrowserIntegration.install(executablePath: "/new/host", applicationSupportDirectory: support)
        let file = try #require(installation.files.first)
        let manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(manifest["path"] as? String == "/new/host")
    }

    @Test func announcementSurvivesItsUserInfoForm() {
        let announcement = NativeMessagingHost.Announcement(reactionIdentifier: "heart", storePath: "/tmp/store/")
        #expect(NativeMessagingHost.Announcement(userInfo: announcement.userInfo) == announcement)
        #expect(NativeMessagingHost.Announcement(userInfo: nil) == nil)
        #expect(NativeMessagingHost.Announcement(userInfo: ["reaction": "heart"]) == nil)
        #expect(NativeMessagingHost.storePath(of: URL(fileURLWithPath: "/tmp/a/../store", isDirectory: true)) == "/tmp/store/")
    }
}
