import Foundation
import Testing
import LikeButtonCore
@testable import LikeButtonHost

@Suite struct ReactionBarSettingTests {
    private func settingsFile(_ temporary: TemporaryStore) -> URL {
        temporary.directory.appending(path: "settings/settings.json")
    }

    private func host(_ temporary: TemporaryStore) -> NativeMessagingHost {
        let file = settingsFile(temporary)
        return NativeMessagingHost(
            store: temporary.store,
            settings: HostSettingsStore(file: file),
            symbolStyle: { .emoji },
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
        let again = await self.host(temporary).reply(to: message(#"{"version":2,"action":"list-reactions"}"#))
        #expect(again.state?.reactionBarOrientation == .vertical)
        let refused = await host.reply(to: message(#"{"version":2,"action":"set-reaction-bar-orientation"}"#))
        #expect(refused.error == BrowserRequestError.missingOrientation.message)
        #expect(refused.state?.reactionBarOrientation == .vertical)
        let encoded = try #require(String(data: JSONEncoder().encode(turned), encoding: .utf8))
        #expect(encoded.contains(#""reactionBarOrientation":"vertical""#))
    }

    @Test func unwritableSettingsDirectoryReturnsSettingNotKeptAndPreservesHorizontalDefault() async throws {
        let temporary = try TemporaryStore()
        try Data().write(to: settingsFile(temporary).deletingLastPathComponent())
        let reply = await host(temporary).reply(to: message(#"{"version":2,"action":"set-reaction-bar-orientation","orientation":"vertical"}"#))
        #expect(reply.error == BrowserRequestError.settingNotKept.message)
        #expect(reply.state?.reactionBarOrientation == .horizontal)
    }

    @Test func orientationAndRecordingShareSettingsFileWithoutClobbering() throws {
        let temporary = try TemporaryStore()
        let file = settingsFile(temporary)
        let store = HostSettingsStore(file: file)
        #expect(store.read().reactionBarOrientation == .horizontal)

        try store.mutate { $0.countsPostsSeen = true }
        try store.mutate { $0.reactionBarOrientation = .vertical }
        try store.mutate { $0.recordingChoice.setIncluded(.likeOnX, false) }
        #expect(store.read().reactionBarOrientation == .vertical)
        #expect(store.read().countsPostsSeen)
        #expect(!store.read().recordingChoice.included.contains(.likeOnX))
        let written = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        #expect(written?["reactionBarOrientation"] as? String == "vertical")
        #expect(written?["version"] as? Int == HostSettings.currentVersion)

        try Data(#"{"version":3,"countsPostsSeen":true,"reactionBarOrientation":"diagonal"}"#.utf8).write(to: file)
        #expect(store.read().reactionBarOrientation == .horizontal)
        #expect(store.read().countsPostsSeen)
        try Data(#"{"version":2,"recordsExternalReactions":false}"#.utf8).write(to: file)
        #expect(store.read().reactionBarOrientation == .horizontal)
        #expect(!store.read().recordingChoice.isRecording)
    }

    @Test func environmentOverridesSettingsFilePath() throws {
        let temporary = try TemporaryStore()
        let file = settingsFile(temporary)
        let store = HostSettingsStore.resolved(environment: [HostSettingsStore.environmentKey: file.path(percentEncoded: false)])
        try store.mutate { $0.reactionBarOrientation = .vertical }
        #expect(HostSettingsStore(file: file).read().reactionBarOrientation == .vertical)
    }

    @Test func concurrentSettingsAndBrowserContactsSerializeWithoutContentionOrClobbering() async throws {
        let temporary = try TemporaryStore()
        let store = HostSettingsStore(file: settingsFile(temporary))
        let chrome = SourceApplication(identifier: "com.google.Chrome", name: "Google Chrome")
        let contactDate = Date(timeIntervalSince1970: 1_800_000_000)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for iteration in 0..<30 {
                group.addTask {
                    switch iteration % 6 {
                    case 0: try store.mutate { $0.recordingChoice.setIncluded(.likeOnX, false) }
                    case 1: try store.mutate { $0.recordingChoice.setIncluded(.likeOnBluesky, false) }
                    case 2: try store.mutate { $0.countsPostsSeen = true }
                    case 3: try store.mutate { $0.reactionBarOrientation = .vertical }
                    case 4: try store.mutate { $0.notesClipboardOrigin = true }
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
        #expect(store.browserContacts()["Google Chrome"] == contactDate)
    }

    @Test func browserContactsAreStoredSeparatelyFromSettingsWithoutPingPongWrites() throws {
        let temporary = try TemporaryStore()
        let store = HostSettingsStore(file: settingsFile(temporary))
        let chrome = SourceApplication(identifier: "com.google.Chrome", name: "Google Chrome")
        let brave = SourceApplication(identifier: "com.brave.Browser", name: "Brave Browser")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        #expect(try store.recordBrowserContact(chrome, at: t0) == true)
        #expect(!FileManager.default.fileExists(atPath: store.file.path(percentEncoded: false)))
        let t1 = t0.addingTimeInterval(5)
        #expect(try store.recordBrowserContact(brave, at: t1) == true)
        #expect(try store.recordBrowserContact(chrome, at: t0.addingTimeInterval(10)) == false)
        #expect(try store.recordBrowserContact(brave, at: t1.addingTimeInterval(10)) == false)
        #expect(store.browserContacts() == ["Google Chrome": t0, "Brave Browser": t1])

        let t2 = t0.addingTimeInterval(HostSettingsStore.browserContactRecordingInterval)
        #expect(try store.recordBrowserContact(chrome, at: t2) == true)
        #expect(store.browserContacts() == ["Google Chrome": t2, "Brave Browser": t1])
    }

    @Test func corruptFilesReadDefaultsAndThrowOnMutateWithoutOverwriting() throws {
        let temporary = try TemporaryStore()
        let file = settingsFile(temporary)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let corrupt = Data("{not valid json".utf8)
        try corrupt.write(to: file)

        let store = HostSettingsStore(file: file)
        try corrupt.write(to: store.contactsFile)
        #expect(store.read() == HostSettings())
        #expect(store.browserContacts().isEmpty)
        #expect(throws: (any Error).self) {
            try store.mutate { $0.notesClipboardOrigin = true }
        }
        #expect(try Data(contentsOf: file) == corrupt)
        let chrome = SourceApplication(identifier: "com.google.Chrome", name: "Google Chrome")
        #expect(throws: (any Error).self) { try store.recordBrowserContact(chrome) }
        store.browserContactRecorder()(chrome)
        #expect(try Data(contentsOf: store.contactsFile) == corrupt)
    }
}
