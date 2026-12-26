// SPDX-License-Identifier: MIT

import Foundation
#if os(macOS)
import Darwin
#endif
import LikeButtonCore
import SafariBridgeTransport
import Testing
@testable import LikeButtonHost

@Suite struct SafariWebExtensionBridgeTests {
    @Test func listsReactionsAndHostStateWithTheRequestIdentifier() async throws {
        let temporary = try TemporaryStore()
        let settings = try configuredSettings(in: temporary)
        let bridge = SafariWebExtensionBridge(settingsFile: settings.file)
        let reply = await bridge.handle(message: NSDictionary(dictionary: [
            "version": 2, "action": "list-reactions", "requestId": "safari-list"
        ]))

        #expect(reply["ok"] as? Bool == true)
        #expect(reply["requestId"] as? String == "safari-list")
        let reactions = try #require(reply["reactions"] as? [[String: Any]])
        #expect(reactions.compactMap { $0["id"] as? String } == Reaction.standard.map(\.id.rawValue))
        let state = try #require(reply["state"] as? [String: Any])
        #expect(state["recordsExternalReactions"] as? Bool == true)
        #expect(state["revision"] is String)
    }

    @Test func savesTextAndLinksInTheConfiguredStore() async throws {
        let temporary = try TemporaryStore()
        let settings = try configuredSettings(in: temporary)
        let bridge = SafariWebExtensionBridge(settingsFile: settings.file)
        let address = try #require(URL(string: "https://example.com/saved"))

        let text = await bridge.handle(message: [
            "version": 2, "action": "save", "reaction": "heart", "kind": "text", "text": "Saved from Safari"
        ])
        let link = await bridge.handle(message: [
            "version": 2, "action": "save", "reaction": "heart", "kind": "link", "url": address.absoluteString
        ])

        #expect(text["ok"] as? Bool == true)
        #expect(link["ok"] as? Bool == true)
        let items = try temporary.store.items()
        #expect(items.count == 2)
        #expect(items.contains { $0.payload == .text("Saved from Safari") })
        #expect(items.contains { $0.payload == .link(address) })
        #expect(items.allSatisfy { $0.provenance.application?.identifier == "com.apple.Safari" })
    }

    @Test func recordsAndWithdrawsAnExternalReaction() async throws {
        let temporary = try TemporaryStore()
        let settings = try configuredSettings(in: temporary)
        let dispatcher = BrowserRequestDispatcher(
            store: temporary.store,
            settings: settings,
            downloader: MediaDownloader(fetch: { _ in nil }),
            rates: ReactionRateFile(url: temporary.directory.appending(path: "reaction-rates.json")),
            application: nil
        )
        let bridge = SafariWebExtensionBridge(dispatcher: dispatcher)
        var event: [String: Any] = [
            "version": 2, "action": "record-external-reaction", "requestId": "record",
            "externalReaction": "x-like", "url": "https://x.com/ada/status/100", "text": "A post"
        ]
        let recorded = await bridge.handle(message: event)
        #expect(recorded["ok"] as? Bool == true)
        #expect(recorded["requestId"] as? String == "record")
        #expect(recorded["saved"] as? String == "text")
        #expect(try temporary.store.items().map(\.payload) == [.text("A post")])

        event["action"] = "withdraw-external-reaction"
        event["requestId"] = "withdraw"
        event.removeValue(forKey: "text")
        let withdrawn = await bridge.handle(message: event)
        #expect(withdrawn["ok"] as? Bool == true)
        #expect(withdrawn["requestId"] as? String == "withdraw")
        #expect(withdrawn["removed"] as? Int == 1)
        #expect(try temporary.store.items().isEmpty)
    }

    @Test func persistsRecordingChangesAcrossRequests() async throws {
        let temporary = try TemporaryStore()
        let settings = try configuredSettings(in: temporary)
        let bridge = SafariWebExtensionBridge(settingsFile: settings.file)
        let replyData = await bridge.handle(data: Data(#"{"version":2,"action":"set-recording","recorded":false}"#.utf8))
        let setReply = try JSONDecoder().decode(BrowserReply.self, from: replyData)
        #expect(setReply.ok)
        #expect(setReply.state?.recordsExternalReactions == false)
        #expect(try settings.readForMutation().recordsExternalReactions == false)

        let reply = await bridge.handle(message: ["version": 2, "action": "list-reactions"])
        let state = try #require(reply["state"] as? [String: Any])
        #expect(state["recordsExternalReactions"] as? Bool == false)
    }

    @Test func rejectsInvalidMessagesAndPreservesIdentifiersForInvalidProtocolRequests() async throws {
        let temporary = try TemporaryStore()
        let settings = try configuredSettings(in: temporary)
        let bridge = SafariWebExtensionBridge(settingsFile: settings.file)
        let invalid: [Any?] = [nil, NSNull(), 1, ["list-reactions"], [1: "value"], ["value": Date()], ["value": Double.nan]]
        for message in invalid {
            let reply = await bridge.handle(message: message)
            #expect(reply["ok"] as? Bool == false)
            #expect(reply["error"] as? String == BrowserRequestError.unreadable.message)
        }
        let malformedRequest = await bridge.handle(message: ["version": 2, "action": "unknown", "requestId": "invalid"])
        #expect(malformedRequest["ok"] as? Bool == false)
        #expect(malformedRequest["requestId"] as? String == "invalid")

        let invalidData = await bridge.handle(data: Data("not JSON".utf8))
        #expect(try !JSONDecoder().decode(BrowserReply.self, from: invalidData).ok)
        let oversized = await bridge.handle(data: Data(count: NativeMessageFraming.maximumMessageSize + 1))
        #expect(try !JSONDecoder().decode(BrowserReply.self, from: oversized).ok)
    }

    #if os(macOS)
    @Test func transportClientRejectsUnreadableRequestsWithTheHostMessageBeforeConnecting() async throws {
        let socketURL = FileManager.default.temporaryDirectory
            .appending(path: "ulb-sock-unread-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
            .appending(path: SafariBridgeLocation.socketFileName)
        let client = SafariBridgeClient(socketURL: socketURL, timeoutSeconds: 1)

        let notAnObject = await client.send(message: "not a dictionary")
        #expect(notAnObject["ok"] as? Bool == false)
        #expect(notAnObject["notConnected"] == nil)
        #expect(notAnObject["error"] as? String == BrowserRequestError.unreadable.message)

        for data in [Data(), Data(count: NativeMessageFraming.maximumMessageSize + 1)] {
            let reply = try JSONDecoder().decode(BrowserReply.self, from: await client.send(data: data))
            #expect(!reply.ok)
            #expect(reply.error == BrowserRequestError.unreadable.message)
        }
        #expect(NativeMessageFraming.maximumMessageSize == NativeMessageTransport.maximumMessageSize)
        #expect(NativeMessageFraming.maximumReplySize == NativeMessageTransport.maximumReplySize)
    }

    @Test func socketBridgeForwardsSaveWithdrawAndReportsAppUnavailableWhenStopped() async throws {
        let temporary = try TemporaryStore()
        let settings = try configuredSettings(in: temporary)
        let bridge = SafariWebExtensionBridge(settingsFile: settings.file)
        let socketDirectory = FileManager.default.temporaryDirectory
            .appending(path: "ulb-sock-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: socketDirectory) }
        let socketURL = socketDirectory.appending(path: SafariBridgeLocation.socketFileName)

        let client = SafariBridgeClient(socketURL: socketURL, timeoutSeconds: 5)
        let beforeStart = await client.send(message: ["version": 2, "action": "list-reactions"])
        #expect(beforeStart["ok"] as? Bool == false)
        #expect(beforeStart["notConnected"] as? Bool == true)
        #expect(beforeStart["error"] as? String == SafariBridgeClient.appUnavailableMessage)

        let server = SafariBridgeServer(socketURL: socketURL, bridge: bridge)
        try server.start()
        defer { server.stop() }

        let listReply = await client.send(message: [
            "version": 2, "action": "list-reactions", "requestId": "sock-list"
        ])
        #expect(listReply["ok"] as? Bool == true)
        #expect(listReply["requestId"] as? String == "sock-list")

        let saveReply = await client.send(message: [
            "version": 2, "action": "save", "reaction": "heart", "kind": "link",
            "url": "https://example.com/safari-socket", "title": "Safari Socket"
        ])
        #expect(saveReply["ok"] as? Bool == true)
        #expect(try temporary.store.items().count == 1)

        server.stop()
        #expect(!FileManager.default.fileExists(atPath: socketURL.path(percentEncoded: false)))
    }

    @Test func socketBridgeReportsOutcomeUnknownWhenPeerTimesOut() async throws {
        let socketDirectory = FileManager.default.temporaryDirectory
            .appending(path: "ulb-sock-timeout-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: socketDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: socketDirectory) }
        let socketURL = socketDirectory.appending(path: SafariBridgeLocation.socketFileName)

        var address = try #require(SafariBridgeLocation.unixSocketAddress(for: socketURL))
        let listenFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        #expect(listenFD >= 0)
        defer { Darwin.close(listenFD) }
        let bound = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(listenFD, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        #expect(bound == 0)
        #expect(Darwin.listen(listenFD, 4) == 0)

        let (acceptedStream, acceptedContinuation) = AsyncStream<Bool>.makeStream()
        let holdPeer = DispatchSemaphore(value: 0)
        let thread = Thread {
            let peerFD = Darwin.accept(listenFD, nil, nil)
            acceptedContinuation.yield(peerFD >= 0)
            acceptedContinuation.finish()
            if peerFD >= 0 {
                holdPeer.wait()
                Darwin.close(peerFD)
            }
        }
        thread.start()
        defer {
            holdPeer.signal()
            _ = Darwin.shutdown(listenFD, SHUT_RDWR)
        }

        let client = SafariBridgeClient(socketURL: socketURL, timeoutSeconds: 1)
        let reply = await client.send(message: ["version": 2, "action": "list-reactions"])
        var iterator = acceptedStream.makeAsyncIterator()
        #expect(await iterator.next() == true)

        #expect(reply["ok"] as? Bool == false)
        #expect(reply["outcomeUnknown"] as? Bool == true)
        #expect(reply["notConnected"] == nil)
        #expect(reply["error"] as? String == SafariBridgeClient.timedOutMessage)
        #expect(SafariBridgeClient.defaultTimeoutSeconds > 60)
    }
    #endif

    private func configuredSettings(in temporary: TemporaryStore) throws -> HostSettingsStore {
        let settings = HostSettingsStore(file: temporary.directory.appending(path: "settings/settings.json"))
        try settings.mutate {
            $0.storeDirectory = temporary.store.rootDirectory.nativePath
            $0.recordsExternalReactions = true
        }
        return settings
    }
}
