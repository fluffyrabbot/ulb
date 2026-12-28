// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore
@testable import LikeButtonHost
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

@Suite struct ScopedMCPAndLocalhostTests {
    private final class StubContextPackProvider: ContextPackProviding, @unchecked Sendable {
        let isAvailable: Bool
        private let lock = NSLock()
        private var packs: [MCPContextPack]
        private var tokensBySecret: [String: VerifiedMCPClientToken]
        private(set) var auditLog: [MCPAuditEntry] = []

        init(
            isAvailable: Bool = true,
            packs: [MCPContextPack] = [],
            tokensBySecret: [String: VerifiedMCPClientToken] = [:]
        ) {
            self.isAvailable = isAvailable
            self.packs = packs
            self.tokensBySecret = tokensBySecret
        }

        func contextPacks() -> [MCPContextPack] { lock.withLock { packs } }
        func contextPack(named name: String) -> MCPContextPack? {
            let slug = MCPContextPack.normalizedSlug(name)
            return lock.withLock { packs.first { $0.name == slug } }
        }
        func contextPack(id: UUID) -> MCPContextPack? {
            lock.withLock { packs.first { $0.id == id } }
        }
        func replacePacks(_ replacement: [MCPContextPack]) {
            lock.withLock { packs = replacement }
        }
        func verifyBearerToken(_ rawToken: String) -> VerifiedMCPClientToken? {
            lock.withLock { tokensBySecret[rawToken] }
        }
        func recordAuditEntry(_ entry: MCPAuditEntry) {
            lock.withLock { auditLog.append(entry) }
        }
        func recordedAuditEntries(limit: Int) -> [MCPAuditEntry] {
            lock.withLock { Array(auditLog.suffix(limit).reversed()) }
        }
    }

    private func sendRPC(_ server: ModelContextServer, _ payload: [String: Any]) throws -> [String: Any] {
        let requestData = try JSONSerialization.data(withJSONObject: payload)
        let replyData = try #require(server.reply(to: requestData))
        return try #require(try JSONSerialization.jsonObject(with: replyData) as? [String: Any])
    }

    @Test func scopedMCPServerEnforcesDenyByDefaultRedactionMaxCharsResourcesPromptsAndAuditLog() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let love = Reaction.standard[1]
        let now = Date()

        let allowedItem = try temporary.store.save(
            Capture(
                content: .text("Swift compiler notes for alice@example.org using key sk-proj-abcdefghijklmnopqrstuvwxyz123456"),
                sourceURL: URL(string: "https://github.com/apple/swift"),
                title: "Swift Compiler Secret Notes"
            ),
            reaction: like, method: .clipboard, date: now.addingTimeInterval(-600)
        )
        let deniedReactionItem = try temporary.store.save(
            Capture(content: .text("Private journal entry"), title: "Private Diary"),
            reaction: love, method: .clipboard, date: now.addingTimeInterval(-300)
        )
        let deniedReceiptItem = try temporary.store.save(
            Capture(
                content: .link(try #require(URL(string: "https://github.com/orders/receipt/42"))),
                title: "Order Confirmation #42"
            ),
            reaction: like, method: .browserExtension, date: now.addingTimeInterval(-120)
        )

        let pack = MCPContextPack(
            name: "engineering",
            title: "Engineering",
            allowedReactionIDs: [like.id],
            excludeDiscordDirectMessages: true,
            excludeReceiptsAndOrders: true,
            redactSecretsAndPII: true,
            allowInlineImages: false,
            defaultMaxChars: 24_000,
            storeID: try #require(try temporary.store.establishIdentity())
        )
        let provider = StubContextPackProvider(isAvailable: true, packs: [pack])
        let server = ModelContextServer(
            store: temporary.store,
            version: "2.0.0",
            capabilities: ProCapabilities(contextPacks: provider),
            activePack: pack,
            transportLabel: "stdio",
            clientLabel: "test-client"
        )

        // 1. Initialize advertises tools, resources, and prompts.
        let initResp = try sendRPC(server, [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2025-11-25"],
        ])
        let caps = try #require((initResp["result"] as? [String: Any])?["capabilities"] as? [String: Any])
        #expect(caps["tools"] != nil)
        #expect(caps["resources"] != nil)
        #expect(caps["prompts"] != nil)

        // 2. reactions lists strictly allowlisted reaction(s).
        let reactionsResp = try sendRPC(server, [
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": ["name": "reactions", "arguments": [:]],
        ])
        let reactionsStruct = try #require((reactionsResp["result"] as? [String: Any])?["structuredContent"] as? [String: Any])
        let reactionList = try #require(reactionsStruct["reactions"] as? [[String: Any]])
        #expect(reactionList.count == 1)
        #expect(reactionList.first?["identifier"] as? String == like.id.rawValue)
        #expect(reactionList.first?["itemCount"] as? Int == 1) // receipt excluded!

        // 3. items returns only allowedItem and redacts email + API key!
        let itemsResp = try sendRPC(server, [
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": ["name": "items", "arguments": ["maxChars": 2000]],
        ])
        let itemsText = try #require(((itemsResp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String)
        #expect(itemsText.contains(allowedItem.id.rawValue))
        #expect(!itemsText.contains(deniedReactionItem.id.rawValue))
        #expect(!itemsText.contains(deniedReceiptItem.id.rawValue))
        #expect(!itemsText.contains("alice@example.org"))
        #expect(!itemsText.contains("sk-proj-"))
        #expect(itemsText.contains("[REDACTED:EMAIL]"))
        #expect(itemsText.contains("[REDACTED:API_KEY]"))

        // 4. Direct item call on denied item returns generic missing-item error (zero existence oracle).
        let deniedCall = try sendRPC(server, [
            "jsonrpc": "2.0", "id": 4, "method": "tools/call",
            "params": ["name": "item", "arguments": ["id": deniedReactionItem.id.rawValue]],
        ])
        let deniedResult = try #require(deniedCall["result"] as? [String: Any])
        #expect(deniedResult["isError"] as? Bool == true)
        let deniedText = try #require((deniedResult["content"] as? [[String: Any]])?.first?["text"] as? String)
        #expect(deniedText.contains("No item has the id"))

        // 5. resources/list & resources/read (`ulb://digest/weekly` and `ulb://item/{id}`) respect pack & redaction!
        let resList = try sendRPC(server, ["jsonrpc": "2.0", "id": 5, "method": "resources/list"])
        let resources = try #require((resList["result"] as? [String: Any])?["resources"] as? [[String: Any]])
        #expect(resources.compactMap { $0["uri"] as? String }.contains("ulb://digest/weekly"))

        let resRead = try sendRPC(server, [
            "jsonrpc": "2.0", "id": 6, "method": "resources/read",
            "params": ["uri": "ulb://digest/weekly"],
        ])
        let digestContent = try #require(((resRead["result"] as? [String: Any])?["contents"] as? [[String: Any]])?.first?["text"] as? String)
        #expect(digestContent.contains("# Weekly Archive Digest"))
        #expect(!digestContent.contains("Private Diary"))

        // 6. prompts/list & prompts/get (`research_brief_on_topic`) return scoped grounded prompt!
        let promptsResp = try sendRPC(server, [
            "jsonrpc": "2.0", "id": 7, "method": "prompts/get",
            "params": ["name": "research_brief_on_topic", "arguments": ["topic": "Swift"]],
        ])
        let promptMsg = try #require((((promptsResp["result"] as? [String: Any])?["messages"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["text"] as? String)
        #expect(promptMsg.contains(allowedItem.id.rawValue))
        #expect(!promptMsg.contains("sk-proj-"))

        // 7. Audit log recorded every read, redaction count, and denial!
        let entries = provider.recordedAuditEntries(limit: 20)
        #expect(entries.count >= 5)
        #expect(entries.contains { $0.target == "items" && $0.redactionCount >= 2 && !$0.wasDenied })
        #expect(entries.contains { $0.target == "item" && $0.wasDenied })
        #expect(entries.contains { $0.method == "resources/read" && $0.target == "ulb://digest/weekly" })
        #expect(entries.contains { $0.method == "prompts/get" && $0.target == "research_brief_on_topic" })
    }

    /// The store a server reads, which can change between requests as switching vaults
    /// changes the store the warm server finds in the settings.
    private final class OpenStore: @unchecked Sendable {
        private let lock = NSLock()
        private var current: ItemStore
        init(_ store: ItemStore) { current = store }
        var store: ItemStore {
            get { lock.withLock { current } }
            set { lock.withLock { current = newValue } }
        }
    }

    @Test func aContextPackIsRefusedWhileAnotherStoreIsOpen() throws {
        let work = try TemporaryStore()
        let personal = try TemporaryStore()
        let love = Reaction.standard[1]
        let workItem = try work.store.save(
            Capture(content: .text("Design review notes"), title: "Design Review"),
            reaction: love, method: .clipboard
        )
        let personalItem = try personal.store.save(
            Capture(content: .text("Private journal entry"), title: "Diary"),
            reaction: love, method: .clipboard
        )
        let pack = MCPContextPack(
            name: "assistant", title: "Assistant", allowedReactionIDs: [love.id],
            storeID: try #require(try work.store.establishIdentity())
        )
        try personal.store.establishIdentity()
        let provider = StubContextPackProvider(packs: [pack])
        let open = OpenStore(work.store)
        let server = ModelContextServer(
            resolveStore: { (open.store, false) },
            version: "2.0.0",
            capabilities: ProCapabilities(contextPacks: provider),
            activePack: pack,
            transportLabel: "http-localhost",
            clientLabel: "assistant"
        )
        func call(_ tool: String) throws -> (isError: Bool, text: String) {
            let reply = try sendRPC(server, [
                "jsonrpc": "2.0", "id": 1, "method": "tools/call",
                "params": ["name": tool, "arguments": [:]],
            ])
            let result = try #require(reply["result"] as? [String: Any])
            let text = (result["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined() ?? ""
            return (result["isError"] as? Bool == true, text)
        }

        let fromWork = try call("items")
        #expect(!fromWork.isError)
        #expect(fromWork.text.contains(workItem.id.rawValue))

        // The person switches to their personal vault; the client keeps its token.
        open.store = personal.store
        for tool in ["items", "reactions", "sessions"] {
            let fromPersonal = try call(tool)
            #expect(fromPersonal.isError, "\(tool) answered from another store")
            #expect(!fromPersonal.text.contains(personalItem.id.rawValue))
            #expect(!fromPersonal.text.contains("Private journal entry"))
        }
        let resource = try sendRPC(server, [
            "jsonrpc": "2.0", "id": 2, "method": "resources/read",
            "params": ["uri": "ulb://reactions"],
        ])
        #expect(resource["error"] != nil)
        #expect(provider.recordedAuditEntries(limit: 1).first?.wasDenied == true)
    }

    #if !os(Windows)
    @Test func localhostMCPServerRejectsDNSRebindingBadOriginBadBearerAndServesAuthenticatedPack() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        _ = try temporary.store.save(
            Capture(content: .text("Authenticated MCP item"), title: "Scoped Item"),
            reaction: like, method: .clipboard
        )

        let pack = MCPContextPack(
            name: "eng", title: "Eng", allowedReactionIDs: [like.id],
            storeID: try #require(try temporary.store.establishIdentity())
        )
        let validToken = "ulb_mcp_test_secret_token_1234567890"
        let provider = StubContextPackProvider(
            isAvailable: true,
            packs: [pack],
            tokensBySecret: [
                validToken: VerifiedMCPClientToken(
                    tokenID: UUID(), clientLabel: "Cursor", packName: "eng",
                    packID: pack.id, storeID: try #require(pack.storeID)
                ),
            ]
        )

        let store = temporary.store
        let server = LocalhostMCPServer(
            resolveStore: { (store, false) },
            version: "2.0.0",
            capabilities: ProCapabilities(contextPacks: provider),
            port: 0 // Ephemeral 127.0.0.1 port
        )
        try server.start()
        defer { server.stop() }
        let port = server.boundPort
        #expect(port > 0)

        let pingJSON = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"reactions","arguments":{}}}"#

        // 1. DNS-rebinding attack (foreign Host header) -> 403 Forbidden.
        let badHost = try sendRawHTTP(
            port: port,
            rawRequest: "POST /mcp HTTP/1.1\r\nHost: evil.example.com:\(port)\r\nAuthorization: Bearer \(validToken)\r\nContent-Length: \(pingJSON.utf8.count)\r\n\r\n\(pingJSON)"
        )
        #expect(badHost.statusLine.contains("403"))

        // 2. Cross-origin browser CSRF (foreign Origin header) -> 403 Forbidden.
        let badOrigin = try sendRawHTTP(
            port: port,
            rawRequest: "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nOrigin: https://attacker.example\r\nAuthorization: Bearer \(validToken)\r\nContent-Length: \(pingJSON.utf8.count)\r\n\r\n\(pingJSON)"
        )
        #expect(badOrigin.statusLine.contains("403"))

        // 3. Missing or invalid Bearer token -> 401 Unauthorized + audit denial logged.
        let badBearer = try sendRawHTTP(
            port: port,
            rawRequest: "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer wrong-token\r\nContent-Length: \(pingJSON.utf8.count)\r\n\r\n\(pingJSON)"
        )
        #expect(badBearer.statusLine.contains("401"))

        // 4. Valid loopback Host + valid Bearer token -> 200 OK serving pack-scoped JSON-RPC!
        let validResp = try sendRawHTTP(
            port: port,
            rawRequest: "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(validToken)\r\nContent-Type: application/json\r\nContent-Length: \(pingJSON.utf8.count)\r\n\r\n\(pingJSON)"
        )
        #expect(validResp.statusLine.contains("200 OK"))
        #expect(validResp.body.contains(like.id.rawValue))

        // Audit log captured both the 401 denial and the authorized "Cursor" read!
        let audit = provider.recordedAuditEntries(limit: 10)
        #expect(audit.contains { $0.wasDenied && $0.method == "http/auth" })
        #expect(audit.contains { !$0.wasDenied && $0.clientLabel == "Cursor" && $0.packName == "eng" })
    }

    /// A token is bound to the pack it was minted for by identifier and store, never by name:
    /// once that pack is deleted, renamed or moved to another store, another pack given its
    /// name (in this store or another) is never served to the old token.
    @Test func localhostMCPServerResolvesTokensByPackIdentifierAndStoreNeverByName() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        _ = try temporary.store.save(
            Capture(content: .text("Vault one item"), title: "Vault One"),
            reaction: like, method: .clipboard
        )
        let thisStore = try #require(try temporary.store.establishIdentity())
        let original = MCPContextPack(name: "work", title: "Work", allowedReactionIDs: [like.id], storeID: thisStore)
        let token = "ulb_mcp_bound_token_abcdefghijklmnop"
        let provider = StubContextPackProvider(
            packs: [original],
            tokensBySecret: [
                token: VerifiedMCPClientToken(
                    tokenID: UUID(), clientLabel: "Cursor", packName: "work",
                    packID: original.id, storeID: thisStore
                ),
            ]
        )
        let store = temporary.store
        let server = LocalhostMCPServer(
            resolveStore: { (store, false) },
            version: "2.0.0",
            capabilities: ProCapabilities(contextPacks: provider),
            port: 0
        )
        try server.start()
        defer { server.stop() }
        let port = server.boundPort
        let rpc = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"reactions","arguments":{}}}"#
        func post() throws -> String {
            try sendRawHTTP(
                port: port,
                rawRequest: "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(token)\r\nContent-Length: \(rpc.utf8.count)\r\n\r\n\(rpc)"
            ).statusLine
        }
        #expect(try post().contains("200 OK"))

        // Deleted, and a new pack of the same name made for this same store: refused.
        provider.replacePacks([MCPContextPack(name: "work", title: "New Work", allowedReactionIDs: [like.id], storeID: thisStore)])
        #expect(try post().contains("403"))

        // Deleted, and a pack of the same name made for another vault: refused.
        provider.replacePacks([MCPContextPack(name: "work", title: "Other Vault", allowedReactionIDs: [like.id], storeID: StoreID(UUID()))])
        #expect(try post().contains("403"))

        // Renamed, and a new pack takes the old name: the token still reaches only its own pack.
        var renamed = original
        renamed.name = "archive"
        let squatter = MCPContextPack(name: "work", title: "Squatter", allowedReactionIDs: [like.id], storeID: thisStore)
        provider.replacePacks([squatter, renamed])
        #expect(try post().contains("200 OK"))
        #expect(provider.contextPack(id: original.id)?.name == "archive")

        // The token's own pack moved to another store (same identifier): refused.
        var moved = original
        moved.storeID = StoreID(UUID())
        provider.replacePacks([moved])
        #expect(try post().contains("403"))

        let denials = provider.recordedAuditEntries(limit: 20).filter { $0.wasDenied && $0.method == "http/auth" }
        #expect(denials.count == 3)
    }

    @Test func localhostMCPServerHandlesConcurrentRequestsWithoutAcceptLoopBlocking() throws {
        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        _ = try temporary.store.save(
            Capture(content: .text("Concurrent MCP item"), title: "Concurrent"),
            reaction: like, method: .clipboard
        )
        let storeID = try #require(try temporary.store.establishIdentity())
        let pack = MCPContextPack(name: "concurrent", title: "Concurrent", allowedReactionIDs: [like.id], storeID: storeID)
        let token = "ulb_mcp_concurrent_token_1234567890"
        let provider = StubContextPackProvider(
            packs: [pack],
            tokensBySecret: [
                token: VerifiedMCPClientToken(
                    tokenID: UUID(), clientLabel: "ConcurrentClient", packName: "concurrent",
                    packID: pack.id, storeID: storeID
                ),
            ]
        )
        let store = temporary.store
        let server = LocalhostMCPServer(
            resolveStore: { (store, false) },
            version: "2.0.0",
            capabilities: ProCapabilities(contextPacks: provider),
            port: 0
        )
        try server.start()
        defer { server.stop() }
        let port = server.boundPort

        // Open a stalled TCP connection sending only a partial header and holding the socket open.
        let stalledFD = socket(AF_INET, streamSocketType, 0)
        #expect(stalledFD >= 0)
        defer { close(stalledFD) }
        var addr = sockaddr_in()
        #if canImport(Darwin)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)
        let stalledConnected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(stalledFD, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        #expect(stalledConnected == 0)
        let partial = Data("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n".utf8)
        partial.withUnsafeBytes { raw in
            if let base = raw.baseAddress { _ = send(stalledFD, base, raw.count, 0) }
        }

        // Dispatch 4 concurrent valid requests while the stalled client stays open: all must finish promptly!
        let rpc = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"items","arguments":{}}}"#
        let rawRequest = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(token)\r\nContent-Length: \(rpc.utf8.count)\r\n\r\n\(rpc)"

        final class StatusCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [String] = []
            func append(_ status: String) { lock.withLock { values.append(status) } }
            var all: [String] { lock.withLock { values } }
        }
        let group = DispatchGroup()
        let collector = StatusCollector()
        let clock = ContinuousClock()
        let start = clock.now
        for _ in 0..<4 {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                if let resp = try? self.sendRawHTTP(port: port, rawRequest: rawRequest) {
                    collector.append(resp.statusLine)
                }
            }
        }
        #expect(group.wait(timeout: .now() + 2.0) == .success)
        let elapsed = clock.now - start
        let statuses = collector.all
        #expect(statuses.count == 4)
        #expect(statuses.allSatisfy { $0.contains("200 OK") })
        #expect(elapsed < .seconds(2))
    }

    private func sendRawHTTP(port: UInt16, rawRequest: String) throws -> (statusLine: String, body: String) {
        let fd = socket(AF_INET, streamSocketType, 0)
        #expect(fd >= 0)
        defer { close(fd) }

        var addr = sockaddr_in()
        #if canImport(Darwin)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)

        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        #expect(connected == 0)

        let data = Data(rawRequest.utf8)
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            _ = send(fd, base, rawBuffer.count, 0)
        }

        var response = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { break }
            response.append(contentsOf: chunk[0..<n])
        }
        let text = String(decoding: response, as: UTF8.self)
        let parts = text.components(separatedBy: "\r\n\r\n")
        let statusLine = parts.first?.components(separatedBy: "\r\n").first ?? ""
        let body = parts.dropFirst().joined(separator: "\r\n\r\n")
        return (statusLine, body)
    }
    #endif

    @Test func serveMCPWillNotStartWithAPackMadeForAnotherStore() throws {
        let work = try TemporaryStore()
        let personal = try TemporaryStore()
        let pack = MCPContextPack(
            name: "assistant", title: "Assistant", allowedReactionIDs: [Reaction.standard[1].id],
            storeID: try #require(try work.store.establishIdentity())
        )
        try personal.store.establishIdentity()
        let personalDirectory = personal.store.rootDirectory
        let errors = Pipe()
        let status = StoreCommand.run(
            arguments: ["like-button-host", "serve-mcp", "--pack", "assistant"],
            capabilities: ProCapabilities(contextPacks: StubContextPackProvider(packs: [pack])),
            storeDirectory: { (personalDirectory, false) },
            input: Pipe().fileHandleForReading,
            output: Pipe().fileHandleForWriting,
            errorOutput: errors.fileHandleForWriting
        )
        try errors.fileHandleForWriting.close()
        let message = String(decoding: try errors.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        #expect(status == 1)
        #expect(message.contains("was made for another store than the one at"))
    }

    @Test func aContextPackFollowsItsStoreToAnotherFolderButNotToACopy() throws {
        let temporary = try TemporaryStore()
        let known = KnownStores(file: temporary.directory.appending(path: "known-stores.json"))
        let love = Reaction.standard[1]
        let item = try temporary.store.save(
            Capture(content: .text("Design review notes"), title: "Design Review"),
            reaction: love, method: .clipboard
        )
        let original = ItemStore(rootDirectory: temporary.store.rootDirectory, catalogCacheDirectory: nil, knownStores: known)
        let pack = MCPContextPack(
            name: "assistant", title: "Assistant", allowedReactionIDs: [love.id],
            storeID: try #require(try original.establishIdentity())
        )
        let provider = StubContextPackProvider(packs: [pack])
        // The person moves the store to another folder in Finder; the server, which only
        // reads, finds it there, and so does the application when it opens it.
        let moved = temporary.directory.appending(path: "Moved Store", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: original.rootDirectory, to: moved)
        let open = OpenStore(ItemStore(rootDirectory: moved, catalogCacheDirectory: nil, knownStores: known))
        #expect(open.store.identity == pack.storeID)
        let server = ModelContextServer(
            resolveStore: { (open.store, false) },
            version: "2.0.0",
            capabilities: ProCapabilities(contextPacks: provider),
            activePack: pack
        )
        func items() throws -> (isError: Bool, text: String) {
            let reply = try sendRPC(server, [
                "jsonrpc": "2.0", "id": 1, "method": "tools/call",
                "params": ["name": "items", "arguments": [:]],
            ])
            let result = try #require(reply["result"] as? [String: Any])
            let text = (result["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined() ?? ""
            return (result["isError"] as? Bool == true, text)
        }
        let fromMoved = try items()
        #expect(!fromMoved.isError)
        #expect(fromMoved.text.contains(item.id.rawValue))
        #expect(try open.store.establishIdentity() == pack.storeID)

        // A copy made in Finder holds the same identifier while the store is still here.
        let duplicate = temporary.directory.appending(path: "Moved Store copy", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: moved, to: duplicate)
        open.store = ItemStore(rootDirectory: duplicate, catalogCacheDirectory: nil, knownStores: known)
        let fromCopy = try items()
        #expect(fromCopy.isError)
        #expect(!fromCopy.text.contains(item.id.rawValue))
    }

    @Test func storeCommandServeMCPGatesPackAndHTTPBehindV2() throws {
        let temporary = try TemporaryStore()
        let rootDirectory = temporary.store.rootDirectory
        let stderrPipe = Pipe()
        let statusPack = StoreCommand.run(
            arguments: ["like-button-host", "serve-mcp", "--pack", "engineering"],
            capabilities: .openSource,
            storeDirectory: { (rootDirectory, false) },
            input: Pipe().fileHandleForReading,
            output: Pipe().fileHandleForWriting,
            errorOutput: stderrPipe.fileHandleForWriting
        )
        try stderrPipe.fileHandleForWriting.close()
        let packErr = String(decoding: try stderrPipe.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        #expect(statusPack == 1)
        #expect(packErr.contains("active Pro license"))
        #expect(!packErr.contains("Pro v2"))

        let httpErrPipe = Pipe()
        let statusHTTP = StoreCommand.run(
            arguments: ["like-button-host", "serve-mcp", "--http", "--port", "48175"],
            capabilities: .openSource,
            storeDirectory: { (rootDirectory, false) },
            input: Pipe().fileHandleForReading,
            output: Pipe().fileHandleForWriting,
            errorOutput: httpErrPipe.fileHandleForWriting
        )
        try httpErrPipe.fileHandleForWriting.close()
        let httpErr = String(decoding: try httpErrPipe.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        #expect(statusHTTP == 1)
        #expect(httpErr.contains("active Pro license"))
        #expect(!httpErr.contains("Pro v2"))

        // Verify explicitStoreDirectory works alongside --pack and --port.
        #expect(StoreCommand.explicitStoreDirectory(
            in: ["like-button-host", "serve-mcp", "--pack", "eng", "--port", "48175", "--store", temporary.store.rootDirectory.path(percentEncoded: false)]
        )?.standardizedFileURL == temporary.store.rootDirectory.standardizedFileURL)
    }

    @Test func receiptExclusionInspectsOCRLinkAndTranscriptTogetherWithoutMasking() throws {
        struct StubEnrichment: EnrichmentReading {
            let texts: [ItemID: EnrichmentTexts]
            func ocrText(for itemID: ItemID) -> String? { texts[itemID]?.ocrText }
            func linkText(for itemID: ItemID) -> String? { texts[itemID]?.linkText }
            func transcriptText(for itemID: ItemID) -> String? { texts[itemID]?.transcriptText }
            func matchingItemIDs(forWords words: [String]) -> Set<ItemID> { [] }
        }

        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let benign = try temporary.store.save(
            Capture(content: .text("Architecture sketch"), title: "Sketch"),
            reaction: like, method: .clipboard
        )
        let receiptInLink = try temporary.store.save(
            Capture(content: .link(try #require(URL(string: "https://example.com/doc"))), title: "Doc"),
            reaction: like, method: .clipboard
        )
        let receiptInTranscript = try temporary.store.save(
            Capture(content: .text("Voice memo"), title: "Memo"),
            reaction: like, method: .clipboard
        )
        let pack = MCPContextPack(
            name: "safe",
            title: "Safe",
            allowedReactionIDs: [like.id],
            excludeReceiptsAndOrders: true,
            storeID: try #require(try temporary.store.establishIdentity())
        )
        let enrichment = StubEnrichment(texts: [
            benign.id: EnrichmentTexts(ocrText: "Diagram boxes", linkText: "Design overview", transcriptText: "Notes"),
            receiptInLink.id: EnrichmentTexts(ocrText: "Logo banner", linkText: "Order confirmation #9910 total paid $42.00"),
            receiptInTranscript.id: EnrichmentTexts(ocrText: "Thumbnail caption", linkText: "Support page", transcriptText: "Payment receipt for invoice #8821"),
        ])
        let server = ModelContextServer(
            store: temporary.store,
            version: "0.5.1",
            capabilities: ProCapabilities(enrichment: enrichment, contextPacks: StubContextPackProvider(packs: [pack])),
            activePack: pack
        )

        let itemsReply = try sendRPC(server, [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": "items", "arguments": [:]],
        ])
        let itemsText = try #require(((itemsReply["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String)
        #expect(itemsText.contains(benign.id.rawValue))
        #expect(!itemsText.contains(receiptInLink.id.rawValue))
        #expect(!itemsText.contains(receiptInTranscript.id.rawValue))

        for maskedID in [receiptInLink.id.rawValue, receiptInTranscript.id.rawValue] {
            let itemReply = try sendRPC(server, [
                "jsonrpc": "2.0", "id": 2, "method": "tools/call",
                "params": ["name": "item", "arguments": ["id": maskedID]],
            ])
            let result = try #require(itemReply["result"] as? [String: Any])
            #expect(result["isError"] as? Bool == true)
            let message = try #require((result["content"] as? [[String: Any]])?.first?["text"] as? String)
            #expect(message.contains("No item has the id"))
        }
    }

    @Test func getPromptRefusesWhileStoreIsBeingMoved() throws {
        let temporary = try TemporaryStore()
        _ = try temporary.store.save(
            Capture(content: .text("Note"), title: "Note"),
            reaction: Reaction.standard[0], method: .clipboard
        )
        let marker = temporary.store.rootDirectory.appending(path: ".moving")
        try Data("moving\n".utf8).write(to: marker)
        defer { try? FileManager.default.removeItem(at: marker) }

        let server = ModelContextServer(store: temporary.store, version: "0.5.1")
        let reply = try sendRPC(server, [
            "jsonrpc": "2.0", "id": 1, "method": "prompts/get",
            "params": ["name": "synthesize_recent_sittings", "arguments": [:]],
        ])
        let error = try #require(reply["error"] as? [String: Any])
        let message = try #require(error["message"] as? String)
        #expect(message.lowercased().contains("being moved"))
    }

    @Test func serveMCPItemsAndItemSurfaceHonestSearchCoverageWithoutPackLeaks() throws {
        struct CoverageEnrichment: EnrichmentReading {
            let coverages: [ItemID: EnrichmentCoverage]
            let indexStatus: StoreIndexStatus?
            func ocrText(for itemID: ItemID) -> String? { nil }
            func matchingItemIDs(forWords words: [String]) -> Set<ItemID> { [] }
            func coverage(for itemID: ItemID) -> EnrichmentCoverage? { coverages[itemID] }
        }

        let temporary = try TemporaryStore()
        let like = Reaction.standard[0]
        let love = Reaction.standard[1]
        let reportURL = temporary.directory.appending(path: "receipt.pdf")
        let secretURL = temporary.directory.appending(path: "secret.pdf")
        try Data("%PDF-1.4\n".utf8).write(to: reportURL)
        try Data("%PDF-1.4\n".utf8).write(to: secretURL)
        let pdfItem = try temporary.store.save(
            Capture(content: .file(reportURL), title: "Report"),
            reaction: like, method: .clipboard
        )
        let outsideItem = try temporary.store.save(
            Capture(content: .file(secretURL), title: "Secret"),
            reaction: love, method: .clipboard
        )

        // Complete open-source response omits coverage.
        let cleanServer = ModelContextServer(store: temporary.store, version: "0.5.1")
        let cleanReply = try sendRPC(cleanServer, [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": "items", "arguments": [:]],
        ])
        let cleanStruct = try #require((cleanReply["result"] as? [String: Any])?["structuredContent"] as? [String: Any])
        #expect(cleanStruct["coverage"] == nil)

        // Unscoped Pro response surfaces cloud-only, truncated PDF, unindexed count, and indexing progress.
        let enrichment = CoverageEnrichment(
            coverages: [
                pdfItem.id: EnrichmentCoverage(pagesTotal: 20, pagesInspected: 8, truncatedByPageLimit: true),
                outsideItem.id: EnrichmentCoverage(pagesTotal: 12, pagesInspected: 4, truncatedByPageLimit: true),
            ],
            indexStatus: StoreIndexStatus(isIndexing: true, pendingOCRCount: 3, pendingTranscriptCount: 1, truncatedPDFItemCount: 2)
        )
        let unscoped = ModelContextServer(
            store: temporary.store,
            version: "0.5.1",
            capabilities: ProCapabilities(enrichment: enrichment)
        )
        let unscopedReply = try sendRPC(unscoped, [
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": ["name": "items", "arguments": [:]],
        ])
        let unscopedStruct = try #require((unscopedReply["result"] as? [String: Any])?["structuredContent"] as? [String: Any])
        let coverage = try #require(unscopedStruct["coverage"] as? [String: Any])
        #expect(coverage["cloudOnlyItemCount"] as? Int == 0)
        #expect(coverage["truncatedPDFItemCount"] as? Int == 2)
        #expect(coverage["unindexedItemCount"] as? Int == 4)
        #expect(coverage["isIndexingInProgress"] as? Bool == true)

        let itemReply = try sendRPC(unscoped, [
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": ["name": "item", "arguments": ["id": pdfItem.id.rawValue]],
        ])
        let itemStruct = try #require((itemReply["result"] as? [String: Any])?["structuredContent"] as? [String: Any])
        let itemCoverage = try #require(itemStruct["coverage"] as? [String: Any])
        #expect(itemCoverage["pagesTotal"] as? Int == 20)
        #expect(itemCoverage["pagesInspected"] as? Int == 8)
        #expect(itemCoverage["truncatedByPageLimit"] as? Bool == true)

        // Context Pack never leaks unscoped backlog counts or outside truncated PDF counts.
        let pack = MCPContextPack(
            name: "scoped",
            title: "Scoped",
            allowedReactionIDs: [like.id],
            excludeReceiptsAndOrders: false,
            storeID: try #require(try temporary.store.establishIdentity())
        )
        let scoped = ModelContextServer(
            store: temporary.store,
            version: "0.5.1",
            capabilities: ProCapabilities(enrichment: enrichment, contextPacks: StubContextPackProvider(packs: [pack])),
            activePack: pack
        )
        let scopedReply = try sendRPC(scoped, [
            "jsonrpc": "2.0", "id": 4, "method": "tools/call",
            "params": ["name": "items", "arguments": [:]],
        ])
        let scopedStruct = try #require((scopedReply["result"] as? [String: Any])?["structuredContent"] as? [String: Any])
        let scopedCoverage = try #require(scopedStruct["coverage"] as? [String: Any])
        #expect(scopedCoverage["truncatedPDFItemCount"] as? Int == 1)
        #expect(scopedCoverage["unindexedItemCount"] as? Int == 0)
        #expect(scopedCoverage["isIndexingInProgress"] as? Bool == false)
    }
}
