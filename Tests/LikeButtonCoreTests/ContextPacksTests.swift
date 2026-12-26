// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import LikeButtonCore

@Suite struct ContextPacksTests {
    private let like = Reaction.standard[0]
    private let love = Reaction.standard[1]
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func secretRedactorScrubsAPIKeysTokensPrivateKeysEmailsCardsAndClassifiesReceipts() throws {
        let sensitive = """
        Contact alice.dev@example.org about API key sk-proj-abcdefghijklmnopqrstuvwxyz123456
        GitHub token: ghp_1234567890abcdefghijklmnopQRSTUV
        Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abcdef1234567890
        License: ULB1.eyJlZGl0aW9uIjoidjIifQ.abcdefghijklmnopqrstuvwxyz123456
        Webhook: https://discord.com/api/webhooks/123456789012345678/abcdefghijklmnopqrstuvwxyz1234
        Card: 4111-1111-1111-1111
        SSN: 123-45-6789
        -----BEGIN RSA PRIVATE KEY-----
        MIIEowIBAAKCAQEAnotarealkey
        -----END RSA PRIVATE KEY-----
        """
        let result = MCPSecretRedactor.redact(sensitive)
        #expect(result.redactionCount >= 8)
        #expect(!result.text.contains("alice.dev@example.org"))
        #expect(!result.text.contains("sk-proj-"))
        #expect(!result.text.contains("ghp_1234567890"))
        #expect(!result.text.contains("eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9"))
        #expect(!result.text.contains("ULB1.eyJl"))
        #expect(!result.text.contains("discord.com/api/webhooks"))
        #expect(!result.text.contains("4111-1111-1111-1111"))
        #expect(!result.text.contains("123-45-6789"))
        #expect(!result.text.contains("MIIEowIBAAKCAQEA"))
        #expect(result.text.contains("[REDACTED:EMAIL]"))
        #expect(result.text.contains("[REDACTED:API_KEY]"))
        #expect(result.text.contains("[REDACTED:LICENSE_KEY]"))
        #expect(result.text.contains("[REDACTED:WEBHOOK_URL]"))
        #expect(result.text.contains("[REDACTED:CARD]"))
        #expect(result.text.contains("[REDACTED:SSN]"))
        #expect(result.text.contains("[REDACTED:PRIVATE_KEY]"))

        // Ordinary non-Luhn long numbers (e.g. timestamps/Snowflakes) stay intact.
        let benign = MCPSecretRedactor.redact("Snowflake 123456789012345678 and commit 42")
        #expect(benign.text.contains("42"))
    }

    @Test func contextPackEnforcesDenyByDefaultAllowlistsSitesDMsAndReceipts() throws {
        let temporary = try TemporaryStore()
        let allowedGithub = try temporary.store.save(
            Capture(content: .link(try #require(URL(string: "https://github.com/apple/swift"))), title: "Swift Compiler"),
            reaction: like, method: .browserExtension, date: now
        )
        let otherReaction = try temporary.store.save(
            Capture(content: .link(try #require(URL(string: "https://github.com/apple/swift-nio"))), title: "SwiftNIO"),
            reaction: love, method: .browserExtension, date: now.addingTimeInterval(10)
        )
        let otherSite = try temporary.store.save(
            Capture(content: .link(try #require(URL(string: "https://news.ycombinator.com/item?id=1"))), title: "HN"),
            reaction: like, method: .browserExtension, date: now.addingTimeInterval(20)
        )
        let discordDM = try temporary.store.save(
            Capture(content: .link(try #require(URL(string: "https://discord.com/channels/@me/999/123"))), title: "Private DM"),
            reaction: like, method: .browserExtension, date: now.addingTimeInterval(30)
        )
        let receipt = try temporary.store.save(
            Capture(content: .link(try #require(URL(string: "https://github.com/orders/receipt/99"))), title: "Order Confirmation #99"),
            reaction: like, method: .browserExtension, date: now.addingTimeInterval(40)
        )

        // Empty allowedReactionIDs denies EVERYTHING by default!
        let storeID = try #require(try temporary.store.establishIdentity())
        let emptyPack = MCPContextPack(name: "Empty", title: "Empty", storeID: storeID)
        #expect(!emptyPack.allows(allowedGithub))
        #expect(!emptyPack.allows(otherReaction))

        // Scoped engineering pack permits only `like` + `github.com` while blocking DMs & receipts.
        let engPack = MCPContextPack(
            name: "Engineering Notes!",
            title: "Engineering",
            allowedReactionIDs: [like.id],
            allowedSites: ["github.com"],
            excludeDiscordDirectMessages: true,
            excludeReceiptsAndOrders: true,
            storeID: storeID
        )
        #expect(engPack.name == "engineering-notes")
        #expect(engPack.allows(allowedGithub))
        #expect(!engPack.allows(otherReaction))
        #expect(!engPack.allows(otherSite))
        #expect(!engPack.allows(discordDM))
        #expect(!engPack.allows(receipt))
    }

    @Test func aPackIsForTheStoreItWasMadeForAlone() throws {
        let work = StoreID(UUID())
        let pack = MCPContextPack(name: "assistant", title: "Assistant", storeID: work)
        #expect(pack.isForStore(work))
        #expect(!pack.isForStore(StoreID(UUID())))
        #expect(!pack.isForStore(nil))

        // A pack saved before packs named their store is read, and is for no store.
        var saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(pack)) as? [String: Any] ?? [:]
        saved.removeValue(forKey: "storeID")
        let older = try JSONDecoder().decode(MCPContextPack.self, from: JSONSerialization.data(withJSONObject: saved))
        #expect(older.name == "assistant")
        #expect(older.storeID == nil)
        #expect(!older.isForStore(work))
    }

    @Test func localLLMEndpointValidatorEnforcesLoopbackOnlyByDefaultAndBlocksCredentials() throws {
        // Loopback hosts allowed by default.
        #expect(try LocalLLMEndpointValidator.validate("http://127.0.0.1:11434", allowRemoteHost: false).host() == "127.0.0.1")
        #expect(try LocalLLMEndpointValidator.validate("http://localhost:1234", allowRemoteHost: false).host() == "localhost")

        // Remote LAN/internet hosts strictly blocked unless allowRemoteHost == true.
        #expect(throws: LocalLLMError.remoteHostBlocked("192.168.1.50")) {
            _ = try LocalLLMEndpointValidator.validate("http://192.168.1.50:11434", allowRemoteHost: false)
        }
        #expect(throws: LocalLLMError.remoteHostBlocked("llm.example.com")) {
            _ = try LocalLLMEndpointValidator.validate("https://llm.example.com", allowRemoteHost: false)
        }
        // Explicitly opting in allows remote hosts.
        #expect(try LocalLLMEndpointValidator.validate("https://llm.example.com", allowRemoteHost: true).host() == "llm.example.com")

        // Strict literal parsing: only exact `localhost`, dotted-quad 127/8 and ::1 (or
        // IPv4-mapped loopback) are loopback; DNS names that merely start with `127.` are not.
        for allowed in [
            "http://127.0.0.1:11434", "http://127.0.0.2:11434", "http://127.255.255.254",
            "http://[::1]:11434", "http://[0:0:0:0:0:0:0:1]:1234", "http://[::ffff:127.0.0.1]:1234",
            "http://localhost:1234", "http://LOCALHOST:1234", "http://localhost.:1234",
        ] {
            #expect((try? LocalLLMEndpointValidator.validate(allowed, allowRemoteHost: false)) != nil, "\(allowed)")
        }
        for blocked in [
            "http://127.evil.com:11434", "https://127.0.0.1.nip.io", "http://127.1", "http://127.256.0.1",
            "http://127.999.0.1", "http://127.0.0.01", "http://0x7f.0.0.1", "http://2130706433",
            "http://127.0.0.1.evil.example", "http://localhost.evil.example", "http://evil.localhost",
            "http://[::2]:1234", "http://[::ffff:10.0.0.1]:1234", "http://[fe80::1%25en0]:1234",
        ] {
            #expect(throws: LocalLLMError.self, "\(blocked)") {
                _ = try LocalLLMEndpointValidator.validate(blocked, allowRemoteHost: false)
            }
        }
        #expect(!LocalLLMEndpointValidator.isLoopbackHost("127.evil.com"))
        #expect(!LocalLLMEndpointValidator.isLoopbackHost("127.0.0.1.nip.io"))
        #expect(!LocalLLMEndpointValidator.isLoopbackHost("127.1"))
        #expect(!LocalLLMEndpointValidator.isLoopbackHost("127.256.0.1"))
        #expect(LocalLLMEndpointValidator.isLoopbackHost("[::1]"))
        #expect(LocalLLMEndpointValidator.isLoopbackAddress([127, 0, 0, 1]))
        #expect(!LocalLLMEndpointValidator.isLoopbackAddress([93, 184, 216, 34]))

        // Embedded credentials and non-HTTP schemes are always rejected.
        #expect(throws: LocalLLMError.credentialsInEndpointURLNotAllowed) {
            _ = try LocalLLMEndpointValidator.validate("http://user:pass@127.0.0.1:11434", allowRemoteHost: true)
        }
        #expect(throws: LocalLLMError.invalidEndpointURL) {
            _ = try LocalLLMEndpointValidator.validate("file:///etc/passwd", allowRemoteHost: true)
        }
    }
}
