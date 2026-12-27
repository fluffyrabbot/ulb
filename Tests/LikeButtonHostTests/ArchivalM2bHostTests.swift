// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
@testable import LikeButtonHost
import Testing

/// M2b Host, MCP & Custody tests:
/// - Unscoped local `serve-mcp` excludes mounted library roots unless `allowUnscopedLocalMCP == true`
/// - Context Pack `item(id:)` single-item lookup enforces explicit per-root consent & generation match
/// - `StoreCustodyBuilder` reports `root-bindings.json` and mounted read-only external libraries
@Suite struct ArchivalM2bHostTests {
    @Test func modelContextServerEnforcesUnscopedLocalMCPOptInAndContextPackPerRootConsent() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let storeID = try #require(temporary.store.identity)
        let like = try #require(temporary.store.reactions().first)
        _ = try temporary.store.save(Capture(content: .text("Primary note")), reaction: like, method: .clipboard)

        let libRoot = temporary.directory.appending(path: "AdoptedDocs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: libRoot, withIntermediateDirectories: true)
        try Data("Private external library document".utf8).write(to: libRoot.appending(path: "doc.txt"))

        let bindingStore = RootBindingStore(file: temporary.directory.appending(path: "root-bindings.json"))
        let record = try bindingStore.attachLibrary(
            directory: libRoot,
            to: storeID,
            primaryStoreDirectory: temporary.store.rootDirectory,
            projections: [LibraryProjection(scope: .entireTree, reactionID: like.id)],
            allowUnscopedLocalMCP: false
        )

        let store = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            catalogCacheDirectory: nil,
            rootBindingStore: bindingStore
        )
        let fullSnapshot = store.snapshot()
        let mountedItem = try #require(fullSnapshot.items.first { ItemLocator(itemID: $0.id)?.isMounted == true })

        func callTool(_ server: ModelContextServer, name: String, arguments: [String: Any] = [:]) throws -> [String: Any] {
            let payload: [String: Any] = [
                "jsonrpc": "2.0",
                "id": 1,
                "method": "tools/call",
                "params": ["name": name, "arguments": arguments],
            ]
            let requestData = try JSONSerialization.data(withJSONObject: payload)
            let replyData = try #require(server.reply(to: requestData))
            let envelope = try #require(JSONSerialization.jsonObject(with: replyData) as? [String: Any])
            return try #require(envelope["result"] as? [String: Any])
        }

        // 1. Unscoped local MCP (default allowUnscopedLocalMCP == false) must hide mounted items everywhere.
        let unscopedServer = ModelContextServer(store: store, version: "1.0.0")
        let itemsResult = try callTool(unscopedServer, name: "items")
        let structuredItems = try #require(itemsResult["structuredContent"] as? [String: Any])
        let listedItems = try #require(structuredItems["items"] as? [[String: Any]])
        #expect(listedItems.count == 1)
        #expect(!listedItems.contains { ($0["id"] as? String) == mountedItem.id.rawValue })

        // Single-item lookup must also deny unconsented mounted item cleanly.
        let deniedSingle = try callTool(unscopedServer, name: "item", arguments: ["id": mountedItem.id.rawValue])
        #expect(deniedSingle["isError"] as? Bool == true)

        // 2. Enabling allowUnscopedLocalMCP exposes the mounted library to unscoped local MCP.
        let optedIn = try bindingStore.updateLibrary(bindingID: record.bindingID, allowUnscopedLocalMCP: true)
        let optedInItems = try callTool(unscopedServer, name: "items")
        let optedInStructured = try #require(optedInItems["structuredContent"] as? [String: Any])
        let optedInList = try #require(optedInStructured["items"] as? [[String: Any]])
        #expect(optedInList.count == 2)

        // 3. Even when allowUnscopedLocalMCP == true, an existing Context Pack WITHOUT explicit consent
        //    must deny mounted items in both `items` and single-item `item(id:)`.
        let packWithoutConsent = MCPContextPack(
            name: "primary-only",
            title: "Primary Only",
            allowedReactionIDs: [like.id],
            storeID: storeID
        )
        let packServer = ModelContextServer(store: store, version: "1.0.0", activePack: packWithoutConsent)
        let packDenied = try callTool(packServer, name: "item", arguments: ["id": mountedItem.id.rawValue])
        #expect(packDenied["isError"] as? Bool == true)

        // 4. Operational allowUnscopedLocalMCP toggle preserves generation 1, while changing structural
        //    scope/depth (`maxDepth`) bumps to generation 2 so stale generation-1 consent is denied.
        #expect(optedIn.generation == 1)
        let reScoped = try bindingStore.updateLibrary(bindingID: record.bindingID, maxDepth: 2)
        #expect(reScoped.generation == 2)
        let stalePack = MCPContextPack(
            name: "stale-gen",
            title: "Stale",
            allowedReactionIDs: [like.id],
            storeID: storeID,
            allowedMountedRoots: [
                MountedRootConsent(
                    storeID: storeID,
                    reactionID: like.id,
                    bindingID: record.bindingID,
                    bindingGeneration: 1
                ),
            ]
        )
        let staleServer = ModelContextServer(store: store, version: "1.0.0", activePack: stalePack)
        #expect(try callTool(staleServer, name: "item", arguments: ["id": mountedItem.id.rawValue])["isError"] as? Bool == true)

        let freshPack = MCPContextPack(
            name: "fresh-gen",
            title: "Fresh",
            allowedReactionIDs: [like.id],
            storeID: storeID,
            allowedMountedRoots: [
                MountedRootConsent(
                    storeID: storeID,
                    reactionID: like.id,
                    bindingID: record.bindingID,
                    bindingGeneration: reScoped.generation
                ),
            ]
        )
        let freshServer = ModelContextServer(store: store, version: "1.0.0", activePack: freshPack)
        let allowedSingle = try callTool(freshServer, name: "item", arguments: ["id": mountedItem.id.rawValue])
        #expect(allowedSingle["isError"] as? Bool != true)
    }

    @Test func storeCustodyBuilderReportsRootBindingsAndMountedExternalLibraries() throws {
        let temporary = try TemporaryStore()
        try temporary.store.establishIdentity()
        let storeID = try #require(temporary.store.identity)
        let like = try #require(temporary.store.reactions().first)

        let libRoot = temporary.directory.appending(path: "PhotoVault", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: libRoot, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: libRoot.appending(path: "notes.txt"))

        let bindingStore = RootBindingStore(file: temporary.directory.appending(path: "root-bindings.json"))
        let record = try bindingStore.attachLibrary(
            directory: libRoot,
            to: storeID,
            primaryStoreDirectory: temporary.store.rootDirectory,
            projections: [LibraryProjection(scope: .entireTree, reactionID: like.id)]
        )
        let store = ItemStore(
            rootDirectory: temporary.store.rootDirectory,
            catalogCacheDirectory: nil,
            rootBindingStore: bindingStore
        )
        let settings = HostSettingsStore(file: temporary.directory.appending(path: "settings.json"))
        let report = StoreCustodyBuilder.build(store: store, settings: settings)

        #expect(report.locations.contains { $0.id == "config-root-bindings" && $0.custodyClass == .durableConfiguration })
        let mountedLoc = try #require(report.locations.first { $0.id == "mounted-library-\(record.bindingID.rawValue)" })
        #expect(mountedLoc.custodyClass == .canonicalDurable)
        #expect(mountedLoc.itemCount == 1)
    }
}
