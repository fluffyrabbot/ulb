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
            BrowserRequest.self, from: message(#"{"version":2,"action":"set-reaction-bar-orientation","orientation":"vertical"}"#)
        )
        #expect(try BrowserCapturePlanner.validate(decoded, reactions: []) == .setReactionBarOrientation(.vertical))
        let unsaid = try JSONDecoder().decode(BrowserRequest.self, from: message(#"{"version":2,"action":"set-reaction-bar-orientation"}"#))
        #expect(throws: BrowserRequestError.missingOrientation) { try BrowserCapturePlanner.validate(unsaid, reactions: []) }
        // An orientation no version knows is not a request this one can read.
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(BrowserRequest.self, from: message(#"{"version":2,"action":"set-reaction-bar-orientation","orientation":"diagonal"}"#))
        }
    }

    @Test func everyReplySaysTheOrientationAndTheBrowserCanChangeIt() async throws {
        let temporary = try TemporaryStore()
        let host = host(temporary)
        let listed = await host.reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        #expect(listed.state?.reactionBarOrientation == .horizontal)

        let turned = await host.reply(to: message(#"{"version":2,"action":"set-reaction-bar-orientation","orientation":"vertical"}"#))
        #expect(turned.ok)
        #expect(turned.state?.reactionBarOrientation == .vertical)
        // Another host, as a browser starts one for each request, reads what was kept.
        let again = await self.host(temporary).reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        #expect(again.state?.reactionBarOrientation == .vertical)
        // A refusal says it too.
        let refused = await host.reply(to: message(#"{"version":2,"action":"set-reaction-bar-orientation"}"#))
        #expect(refused.error == BrowserRequestError.missingOrientation.message)
        #expect(refused.state?.reactionBarOrientation == .vertical)
        let encoded = try #require(String(data: JSONEncoder().encode(turned), encoding: .utf8))
        #expect(encoded.contains(#""reactionBarOrientation":"vertical""#))
    }

    @Test func aHostWithNowhereToKeepItSaysARowAndThatTheSettingWasNotKept() async throws {
        let temporary = try TemporaryStore()
        let host = host(temporary, reactionBar: .row)
        let reply = await host.reply(to: message(#"{"version":2,"action":"set-reaction-bar-orientation","orientation":"vertical"}"#))
        #expect(reply.error == BrowserRequestError.settingNotKept.message)
        #expect(reply.state?.reactionBarOrientation == .horizontal)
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
        #expect(written?["version"] as? Int == HostSettings.currentVersion)

        // An orientation this version does not know is a row, and the rest of the file still reads.
        try Data(#"{"version":3,"countsPostsSeen":true,"reactionBarOrientation":"diagonal"}"#.utf8).write(to: file)
        #expect(bar.orientation() == .horizontal)
        #expect(recording.choice().countsPostsSeen)
        // A file from before the choice says a row.
        try Data(#"{"version":2,"recordsExternalReactions":false}"#.utf8).write(to: file)
        #expect(bar.orientation() == .horizontal)
        #expect(!recording.choice().isRecording)
    }

    @Test func theEnvironmentNamesTheFileTheRecordIsKeptIn() throws {
        let temporary = try TemporaryStore()
        let file = settingsFile(temporary)
        let store = HostSettingsStore.resolved(environment: [HostSettingsStore.environmentKey: file.path(percentEncoded: false)])
        try store.reactionBarSetting().setOrientation(.vertical)
        #expect(ReactionBarSetting.file(file).orientation() == .vertical)
    }

    @Test func concurrentSettingsUpdatesSerializeWithoutClobberingOtherKeys() async throws {
        let temporary = try TemporaryStore()
        let store = HostSettingsStore(file: settingsFile(temporary))
        let recording = store.recordingSetting()
        let bar = store.reactionBarSetting()
        let clipboard = store.clipboardOriginSetting()
        let chrome = SourceApplication(identifier: "com.google.Chrome", name: "Google Chrome")
        let contactDate = Date(timeIntervalSince1970: 1_800_000_000)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for iteration in 0..<30 {
                group.addTask {
                    switch iteration % 6 {
                    case 0: try recording.setIncluded(.likeOnX, false)
                    case 1: try recording.setIncluded(.likeOnBluesky, false)
                    case 2: try recording.setCountingPostsSeen(true)
                    case 3: try bar.setOrientation(.vertical)
                    case 4: try clipboard.setNoting(true)
                    default: _ = try store.recordBrowserContact(chrome, at: contactDate)
                    }
                }
            }
            try await group.waitForAll()
        }

        let final = store.read()
        #expect(!final.recordingChoice.includes(.likeOnX))
        #expect(!final.recordingChoice.includes(.likeOnBluesky))
        #expect(final.countsPostsSeen)
        #expect(final.reactionBarOrientation == .vertical)
        #expect(final.notesClipboardOrigin)
        #expect(final.browserContacts["Google Chrome"] == contactDate)
    }

    @Test func browserContactsKeepSeparateEntriesPerBrowserWithoutPingPongWrites() throws {
        let temporary = try TemporaryStore()
        let store = HostSettingsStore(file: settingsFile(temporary))
        let chrome = SourceApplication(identifier: "com.google.Chrome", name: "Google Chrome")
        let brave = SourceApplication(identifier: "com.brave.Browser", name: "Brave Browser")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        #expect(try store.recordBrowserContact(chrome, at: t0) == true)
        let t1 = t0.addingTimeInterval(5)
        #expect(try store.recordBrowserContact(brave, at: t1) == true)
        #expect(try store.recordBrowserContact(chrome, at: t0.addingTimeInterval(10)) == false)
        #expect(try store.recordBrowserContact(brave, at: t1.addingTimeInterval(10)) == false)
        #expect(store.read().browserContacts == ["Google Chrome": t0, "Brave Browser": t1])

        let t2 = t0.addingTimeInterval(HostSettingsStore.browserContactRecordingInterval)
        #expect(try store.recordBrowserContact(chrome, at: t2) == true)
        #expect(store.read().browserContacts == ["Google Chrome": t2, "Brave Browser": t1])
    }

    @Test func corruptSettingsFileReadsDefaultsAndThrowsOnMutateWithoutOverwriting() throws {
        let temporary = try TemporaryStore()
        let file = settingsFile(temporary)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let corrupt = Data("{not valid json".utf8)
        try corrupt.write(to: file)

        let store = HostSettingsStore(file: file)
        #expect(store.read() == HostSettings())
        #expect(throws: (any Error).self) {
            try store.mutate { $0.notesClipboardOrigin = true }
        }
        #expect(try Data(contentsOf: file) == corrupt)
        // A browser reaching the host does not write defaults over it either.
        let chrome = SourceApplication(identifier: "com.google.Chrome", name: "Google Chrome")
        #expect(throws: (any Error).self) { try store.recordBrowserContact(chrome) }
        store.browserContactRecorder()(chrome)
        #expect(try Data(contentsOf: file) == corrupt)
    }
}
