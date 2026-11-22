import Foundation
import Testing
import LikeButtonCore
@testable import LikeButtonHost

/// The orientation of the reaction bar: asked for by the browser, kept by the host where
/// the application's settings are, and said in every reply.
@Suite struct ReactionBarSettingTests {
    private func settingsFile(_ temporary: TemporaryStore) -> URL {
        temporary.directory.appending(path: "settings/settings.json")
    }

    private func host(_ temporary: TemporaryStore, reactionBar: ReactionBarSetting? = nil) -> NativeMessagingHost {
        let file = settingsFile(temporary)
        return NativeMessagingHost(
            store: temporary.store,
            symbolStyle: { .emoji },
            recording: .file(file),
            reactionBar: reactionBar ?? .file(file),
            downloader: MediaDownloader(fetch: { _ in nil }),
            rates: ReactionRateFile(url: temporary.directory.appending(path: "settings/reaction-rates.json")),
            application: nil,
            itemsDidChange: { _ in }
        )
    }

    private func message(_ json: String) -> Data { Data(json.utf8) }

    @Test func aRequestNamesTheOrientationAndOneThatDoesNotIsRefused() throws {
        let decoded = try JSONDecoder().decode(
            BrowserRequest.self, from: message(#"{"version":1,"action":"set-reaction-bar-orientation","orientation":"vertical"}"#)
        )
        #expect(try BrowserCapturePlanner.validate(decoded, reactions: []) == .setReactionBarOrientation(.vertical))
        let unsaid = try JSONDecoder().decode(BrowserRequest.self, from: message(#"{"version":1,"action":"set-reaction-bar-orientation"}"#))
        #expect(throws: BrowserRequestError.missingOrientation) { try BrowserCapturePlanner.validate(unsaid, reactions: []) }
        // An orientation no version knows is not a request this one can read.
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(BrowserRequest.self, from: message(#"{"version":1,"action":"set-reaction-bar-orientation","orientation":"diagonal"}"#))
        }
    }

    @Test func everyReplySaysTheOrientationAndTheBrowserCanChangeIt() async throws {
        let temporary = try TemporaryStore()
        let host = host(temporary)
        let listed = await host.reply(to: message(#"{"version":1,"action":"list-reactions"}"#))
        #expect(listed.reactionBarOrientation == .horizontal)

        let turned = await host.reply(to: message(#"{"version":1,"action":"set-reaction-bar-orientation","orientation":"vertical"}"#))
        #expect(turned.ok)
        #expect(turned.reactionBarOrientation == .vertical)
        // Another host, as a browser starts one for each request, reads what was kept.
        let again = await self.host(temporary).reply(to: message(#"{"version":1,"action":"list-reactions"}"#))
        #expect(again.reactionBarOrientation == .vertical)
        // A refusal says it too.
        let refused = await host.reply(to: message(#"{"version":1,"action":"set-reaction-bar-orientation"}"#))
        #expect(refused.error == BrowserRequestError.missingOrientation.message)
        #expect(refused.reactionBarOrientation == .vertical)
        let encoded = try #require(String(data: JSONEncoder().encode(turned), encoding: .utf8))
        #expect(encoded.contains(#""reactionBarOrientation":"vertical""#))
    }

    @Test func aHostWithNowhereToKeepItSaysARowAndThatTheSettingWasNotKept() async throws {
        let temporary = try TemporaryStore()
        let host = host(temporary, reactionBar: .row)
        let reply = await host.reply(to: message(#"{"version":1,"action":"set-reaction-bar-orientation","orientation":"vertical"}"#))
        #expect(reply.error == BrowserRequestError.settingNotKept.message)
        #expect(reply.reactionBarOrientation == .horizontal)
    }

    @Test func theOrientationAndTheRecordShareTheSettingsFileAndEachKeepsTheOther() throws {
        let temporary = try TemporaryStore()
        let file = settingsFile(temporary)
        let bar = ReactionBarSetting.file(file)
        let recording = RecordingSetting.file(file)
        #expect(bar.orientation() == .horizontal)

        try recording.setCountingPostsSeen(true)
        try bar.setOrientation(.vertical)
        try recording.setIncluded(.likeOnX, false)
        #expect(bar.orientation() == .vertical)
        #expect(recording.choice().countsPostsSeen)
        #expect(!recording.choice().included.contains(.likeOnX))
        let written = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        #expect(written?["reactionBarOrientation"] as? String == "vertical")
        #expect(written?["version"] as? Int == 2)

        // An orientation this version does not know is a row, and the rest of the file still reads.
        try Data(#"{"version":2,"countsPostsSeen":true,"reactionBarOrientation":"diagonal"}"#.utf8).write(to: file)
        #expect(bar.orientation() == .horizontal)
        #expect(recording.choice().countsPostsSeen)
        // A file from before the choice says a row.
        try Data(#"{"version":2,"recordsExternalReactions":false}"#.utf8).write(to: file)
        #expect(bar.orientation() == .horizontal)
        #expect(!recording.choice().isRecording)
    }

    @Test func theEnvironmentNamesTheFileTheRecordIsKeptIn() throws {
        let temporary = try TemporaryStore()
        #expect(ReactionBarSetting.replaced(environment: [:]) == nil)
        #expect(ReactionBarSetting.replaced(environment: [RecordingSetting.environmentKey: ""]) == nil)
        let file = settingsFile(temporary)
        let replaced = try #require(ReactionBarSetting.replaced(environment: [RecordingSetting.environmentKey: file.path(percentEncoded: false)]))
        try replaced.setOrientation(.vertical)
        #expect(ReactionBarSetting.file(file).orientation() == .vertical)
    }
}
