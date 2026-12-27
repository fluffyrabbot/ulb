// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore
@testable import LikeButtonHost

@Suite struct Wave4DoctorAndMCPTests {
    private final class MutableContextPackProvider: ContextPackProviding, @unchecked Sendable {
        private let lock = NSLock()
        private var packsByID: [UUID: MCPContextPack]
        var isAvailable: Bool

        init(packs: [MCPContextPack], isAvailable: Bool = true) {
            self.packsByID = Dictionary(uniqueKeysWithValues: packs.map { ($0.id, $0) })
            self.isAvailable = isAvailable
        }

        func setPacks(_ packs: [MCPContextPack]) {
            lock.withLock {
                packsByID = Dictionary(uniqueKeysWithValues: packs.map { ($0.id, $0) })
            }
        }

        func contextPacks() -> [MCPContextPack] {
            lock.withLock { Array(packsByID.values) }
        }

        func contextPack(named name: String) -> MCPContextPack? {
            let slug = MCPContextPack.normalizedSlug(name)
            return lock.withLock { packsByID.values.first { $0.name == slug } }
        }

        func contextPack(id: UUID) -> MCPContextPack? {
            lock.withLock { packsByID[id] }
        }
    }

    @Test func storeDoctorCLIReturnsExitCodesAndRedactsSavedTitlesAndURLs() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let like = Reaction.standard[0]
        let secretTitle = "TopSecretProjectAlpha999"
        let secretURL = "https://private.example.org/secret-token-xyz"
        _ = try temporary.store.save(
            Capture(content: .link(URL(string: secretURL)!), title: secretTitle),
            reaction: like,
            method: .clipboard
        )

        let bindingStore = RootBindingStore(file: temporary.directory.appending(path: "root-bindings.json"))
        let journal = ReplicaJournalStore(file: temporary.directory.appending(path: "replica-journal.json"))
        let rootDir = temporary.store.rootDirectory

        func runDoctor(_ extraArgs: [String] = []) throws -> (Int32, String) {
            let outPipe = Pipe()
            let errPipe = Pipe()
            let code = StoreCommand.run(
                arguments: ["like-button-host", "doctor"] + extraArgs,
                rootBindingStore: bindingStore,
                replicaJournal: journal,
                storeDirectory: { (rootDir, false) },
                input: Pipe().fileHandleForReading,
                output: outPipe.fileHandleForWriting,
                errorOutput: errPipe.fileHandleForWriting
            )
            try outPipe.fileHandleForWriting.close()
            try errPipe.fileHandleForWriting.close()
            let text = String(decoding: try outPipe.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
            return (code, text)
        }

        // Healthy archive -> exit 0, privacy-safe (no saved title or URL!)
        let (okCode, okText) = try runDoctor()
        #expect(okCode == 0)
        #expect(okText.contains("Universal Like Button Doctor — OK"))
        #expect(!okText.contains(secretTitle))
        #expect(!okText.contains(secretURL))

        // Attach a disconnected mounted library -> exit 2 (error) + JSON decode check
        let missingLib = temporary.directory.appending(path: "UnpluggedLibrary", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: missingLib, withIntermediateDirectories: true)
        let lib = try bindingStore.attachLibrary(
            directory: missingLib,
            to: temporary.store.identity,
            primaryStoreDirectory: temporary.store.rootDirectory,
            projections: [LibraryProjection(scope: .entireTree, reactionID: like.id)]
        )
        defer { RootIOExecutor.shared.retire(bindingID: lib.bindingID) }
        try FileManager.default.removeItem(at: missingLib)

        let (errCode, errJSON) = try runDoctor(["--json"])
        #expect(errCode == 2)
        let decoded = try JSONDecoder().decode(StoreDoctorReport.self, from: Data(errJSON.utf8))
        #expect(decoded.overallSeverity == .error)
        #expect(decoded.checks.contains { $0.id == "mounted-libraries" && $0.severity == .error })
        #expect(!errJSON.contains(secretTitle))
        #expect(!errJSON.contains(secretURL))
    }

    @Test func unifiedLiveUUIDPackResolutionTracksEditsAndFailsClosedOnDeleteEvenIfNameIsReused() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let storeID = try #require(temporary.store.identity)
        let like = Reaction.standard[0]
        let love = Reaction.standard[1]

        _ = try temporary.store.save(Capture(content: .text("Like note"), title: "LikeNote"), reaction: like, method: .clipboard)
        _ = try temporary.store.save(Capture(content: .text("Love note"), title: "LoveNote"), reaction: love, method: .clipboard)

        let packV1 = MCPContextPack(
            name: "work",
            title: "Work",
            allowedReactionIDs: [like.id],
            storeID: storeID
        )
        let provider = MutableContextPackProvider(packs: [packV1])
        let capabilities = ProCapabilities(contextPacks: provider)

        let server = ModelContextServer(
            store: temporary.store,
            version: "0.7.0",
            capabilities: capabilities,
            boundPackID: packV1.id,
            boundPackStoreID: storeID,
            boundPackDisplayName: packV1.name,
            transportLabel: "stdio"
        )

        func callItems() throws -> [String: Any] {
            let req: [String: Any] = [
                "jsonrpc": "2.0",
                "id": 1,
                "method": "tools/call",
                "params": ["name": "items", "arguments": [:]],
            ]
            let data = try JSONSerialization.data(withJSONObject: req)
            let replyData = try #require(server.reply(to: data))
            return try #require(JSONSerialization.jsonObject(with: replyData) as? [String: Any])
        }

        // 1. Initial pack allows `like` only (1 item).
        let r1 = try callItems()
        let result1 = try #require(r1["result"] as? [String: Any])
        #expect(result1["isError"] as? Bool != true)
        let sc1 = try #require(result1["structuredContent"] as? [String: Any])
        #expect(sc1["total"] as? Int == 1)

        // 2. Live edit adding `love` takes effect immediately on the very next request!
        var packV2 = packV1
        packV2.allowedReactionIDs = [like.id, love.id]
        provider.setPacks([packV2])
        let r2 = try callItems()
        let sc2 = try #require((r2["result"] as? [String: Any])?["structuredContent"] as? [String: Any])
        #expect(sc2["total"] as? Int == 2)

        // 3. Delete original pack and create a NEW pack with the SAME name `"work"` -> MUST fail closed!
        let impostor = MCPContextPack(
            id: UUID(),
            name: "work",
            title: "Work Impostor",
            allowedReactionIDs: [like.id, love.id],
            storeID: storeID
        )
        provider.setPacks([impostor])
        let r3 = try callItems()
        let result3 = try #require(r3["result"] as? [String: Any])
        #expect(result3["isError"] as? Bool == true)
    }

    @Test func mcpEvidenceIncompleteFilterSnapshotTokenDriftAndCoverageOnSessionsAndDigest() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let like = Reaction.standard[0]
        let normal = try temporary.store.save(Capture(content: .text("Complete"), title: "Complete"), reaction: like, method: .clipboard)
        let broken = try temporary.store.save(Capture(content: .link(URL(string: "https://example.com/1")!), title: "Broken"), reaction: like, method: .browserExtension)
        let fp = try temporary.store.placeholderFingerprint(of: broken)
        _ = try temporary.store.markMediaNotFetched(
            broken.id,
            reaction: like.id,
            fingerprint: fp,
            addresses: [URL(string: "https://cdn.example.com/missing.jpg")!],
            kinds: ["https://cdn.example.com/missing.jpg": "image"]
        )

        // Attach a disconnected mounted library with allowUnscopedLocalMCP: true so coverage gap surfaces!
        let missingDir = temporary.directory.appending(path: "OfflineMount", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: missingDir, withIntermediateDirectories: true)
        let bindingStore = RootBindingStore(file: temporary.directory.appending(path: "root-bindings.json"))
        let lib = try bindingStore.attachLibrary(
            directory: missingDir,
            to: temporary.store.identity,
            primaryStoreDirectory: temporary.store.rootDirectory,
            projections: [LibraryProjection(scope: .entireTree, reactionID: like.id)],
            allowUnscopedLocalMCP: true
        )
        defer { RootIOExecutor.shared.retire(bindingID: lib.bindingID) }
        try FileManager.default.removeItem(at: missingDir)

        let store = ItemStore(rootDirectory: temporary.store.rootDirectory, rootBindingStore: bindingStore)
        let server = ModelContextServer(store: store, version: "0.7.0")

        func rpc(_ method: String, params: [String: Any]) throws -> [String: Any] {
            let req: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": method, "params": params]
            let replyData = try #require(server.reply(to: try JSONSerialization.data(withJSONObject: req)))
            return try #require(JSONSerialization.jsonObject(with: replyData) as? [String: Any])
        }

        // 1. `incomplete: true` returns ONLY the broken item + snapshotToken!
        let incompleteRes = try rpc("tools/call", params: ["name": "items", "arguments": ["incomplete": true]])
        let incSC = try #require((incompleteRes["result"] as? [String: Any])?["structuredContent"] as? [String: Any])
        #expect(incSC["total"] as? Int == 1)
        let token1 = try #require(incSC["snapshotToken"] as? String)
        #expect(!token1.isEmpty)
        #expect(incSC["snapshotChanged"] == nil)

        // 2. Passing token1 after adding a new item sets `snapshotChanged: true`!
        _ = try store.save(Capture(content: .text("Added mid-pagination"), title: "MidPage"), reaction: like, method: .clipboard)
        let page2Res = try rpc("tools/call", params: ["name": "items", "arguments": ["offset": 1, "snapshotToken": token1]])
        let page2SC = try #require((page2Res["result"] as? [String: Any])?["structuredContent"] as? [String: Any])
        #expect(page2SC["snapshotChanged"] as? Bool == true)

        // 3. `sessions` and `related` surface `incompleteRoots`!
        let sessionsRes = try rpc("tools/call", params: ["name": "sessions", "arguments": [:]])
        let sessionsSC = try #require((sessionsRes["result"] as? [String: Any])?["structuredContent"] as? [String: Any])
        let sessionIncomplete = try #require(sessionsSC["incompleteRoots"] as? [[String: Any]])
        #expect(sessionIncomplete.count == 1)

        let relatedRes = try rpc("tools/call", params: ["name": "related", "arguments": ["id": normal.id.rawValue]])
        let relatedSC = try #require((relatedRes["result"] as? [String: Any])?["structuredContent"] as? [String: Any])
        let relatedIncomplete = try #require(relatedSC["incompleteRoots"] as? [[String: Any]])
        #expect(relatedIncomplete.count == 1)

        // 4. `ulb://digest/weekly` includes coverage notice!
        let digestRes = try rpc("resources/read", params: ["uri": "ulb://digest/weekly"])
        let contents = try #require((digestRes["result"] as? [String: Any])?["contents"] as? [[String: Any]])
        let markdown = try #require(contents.first?["text"] as? String)
        #expect(markdown.contains("Coverage notice:"))
    }
}
