// SPDX-License-Identifier: MIT

import Foundation

// MARK: - Deny-by-Default Scoped MCP Context Packs

/// Explicit per-root consent record authorizing a `MCPContextPack` to read items from one
/// specific mounted external root generation under a specific reaction. Existing packs never
/// auto-expand when new external roots are attached or re-bound with a new generation.
public struct MountedRootConsent: Codable, Sendable, Equatable, Hashable {
    public var storeID: StoreID
    public var reactionID: ReactionID
    public var bindingID: RootBindingID
    public var bindingGeneration: UInt64

    public init(
        storeID: StoreID,
        reactionID: ReactionID,
        bindingID: RootBindingID,
        bindingGeneration: UInt64
    ) {
        self.storeID = storeID
        self.reactionID = reactionID
        self.bindingID = bindingID
        self.bindingGeneration = bindingGeneration
    }
}

/// Named deny-by-default access profile scoping what an external MCP client (or local Q&A query)
/// may read from the archive. Empty `allowedReactionIDs` denies all items by default.
public struct MCPContextPack: Codable, Sendable, Equatable, Identifiable {
    public static let defaultMaxCharsLimit = 24_000
    public static let minimumMaxCharsLimit = 500
    public static let maximumMaxCharsLimit = 200_000

    public var id: UUID
    /// Slug identifier used on CLI (`serve-mcp --pack <name>`) and token bindings (e.g. `"engineering"`).
    public var name: String
    public var title: String
    public var summary: String
    /// Explicit allowlist of reaction identifiers. When empty, ZERO items are accessible (deny-by-default).
    public var allowedReactionIDs: [ReactionID]
    /// Optional explicit allowlist of site hosts (e.g. `"github.com"`, `"swift.org"`). Empty allows any site within allowed reactions.
    public var allowedSites: [String]
    /// Optional explicit allowlist of item kinds. Empty allows any kind within allowed reactions.
    public var allowedKinds: [ItemKind]
    /// Excludes Discord Direct Messages (`discord.com/channels/@me/...`) by default.
    public var excludeDiscordDirectMessages: Bool
    /// Excludes likely receipts, invoices, and order confirmations by default.
    public var excludeReceiptsAndOrders: Bool
    /// Applies best-effort secret and PII redaction across returned titles, snippets, text, OCR, link text, and transcripts.
    public var redactSecretsAndPII: Bool
    /// Disables inline Base64 image payloads by default unless explicitly opted in.
    public var allowInlineImages: Bool
    /// Default character budget for MCP tool and resource responses.
    public var defaultMaxChars: Int
    /// The store the pack was made for (`StoreID`), wherever it is now. The pack's reactions
    /// are that store's: another store has reactions of the same identifiers, so while
    /// another store is open the pack is refused, as a pack made before packs named their
    /// store is everywhere.
    public var storeID: StoreID?
    /// Explicit per-root consent allowlist for mounted external roots (`library`/`replica`).
    /// Empty by default so attaching a mounted root NEVER auto-expands an existing Context Pack.
    public var allowedMountedRoots: [MountedRootConsent]

    public init(
        id: UUID = UUID(),
        name: String,
        title: String,
        summary: String = "",
        allowedReactionIDs: [ReactionID] = [],
        allowedSites: [String] = [],
        allowedKinds: [ItemKind] = [],
        excludeDiscordDirectMessages: Bool = true,
        excludeReceiptsAndOrders: Bool = true,
        redactSecretsAndPII: Bool = true,
        allowInlineImages: Bool = false,
        defaultMaxChars: Int = MCPContextPack.defaultMaxCharsLimit,
        storeID: StoreID,
        allowedMountedRoots: [MountedRootConsent] = []
    ) {
        self.id = id
        self.name = Self.normalizedSlug(name)
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = cleanTitle.isEmpty ? self.name : cleanTitle
        self.summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        self.allowedReactionIDs = Array(NSOrderedSet(array: allowedReactionIDs).compactMap { $0 as? ReactionID })
        self.allowedSites = Self.normalizedSites(allowedSites)
        self.allowedKinds = Array(NSOrderedSet(array: allowedKinds).compactMap { $0 as? ItemKind })
        self.excludeDiscordDirectMessages = excludeDiscordDirectMessages
        self.excludeReceiptsAndOrders = excludeReceiptsAndOrders
        self.redactSecretsAndPII = redactSecretsAndPII
        self.allowInlineImages = allowInlineImages
        self.defaultMaxChars = min(max(defaultMaxChars, Self.minimumMaxCharsLimit), Self.maximumMaxCharsLimit)
        self.storeID = storeID
        var seenConsents: Set<MountedRootConsent> = []
        self.allowedMountedRoots = allowedMountedRoots.filter { seenConsents.insert($0).inserted }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, title, summary, allowedReactionIDs, allowedSites, allowedKinds
        case excludeDiscordDirectMessages, excludeReceiptsAndOrders, redactSecretsAndPII
        case allowInlineImages, defaultMaxChars, storeID, allowedMountedRoots
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        let rawName = try container.decode(String.self, forKey: .name).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawName.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .name, in: container, debugDescription: "Context Pack name must not be empty.")
        }
        name = Self.normalizedSlug(rawName)
        let rawTitle = try container.decode(String.self, forKey: .title).trimmingCharacters(in: .whitespacesAndNewlines)
        title = rawTitle.isEmpty ? name : rawTitle
        summary = (try container.decodeIfPresent(String.self, forKey: .summary) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let decodedReactions = try container.decodeIfPresent([ReactionID].self, forKey: .allowedReactionIDs) ?? []
        allowedReactionIDs = Array(NSOrderedSet(array: decodedReactions).compactMap { $0 as? ReactionID })
        let decodedSites = try container.decodeIfPresent([String].self, forKey: .allowedSites) ?? []
        allowedSites = Self.normalizedSites(decodedSites)
        let decodedKinds = try container.decodeIfPresent([ItemKind].self, forKey: .allowedKinds) ?? []
        allowedKinds = Array(NSOrderedSet(array: decodedKinds).compactMap { $0 as? ItemKind })
        excludeDiscordDirectMessages = try container.decodeIfPresent(Bool.self, forKey: .excludeDiscordDirectMessages) ?? true
        excludeReceiptsAndOrders = try container.decodeIfPresent(Bool.self, forKey: .excludeReceiptsAndOrders) ?? true
        redactSecretsAndPII = try container.decodeIfPresent(Bool.self, forKey: .redactSecretsAndPII) ?? true
        allowInlineImages = try container.decodeIfPresent(Bool.self, forKey: .allowInlineImages) ?? false
        if let decodedMaxChars = try container.decodeIfPresent(Int.self, forKey: .defaultMaxChars) {
            guard (Self.minimumMaxCharsLimit...Self.maximumMaxCharsLimit).contains(decodedMaxChars) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .defaultMaxChars,
                    in: container,
                    debugDescription: "Context Pack defaultMaxChars (\(decodedMaxChars)) must be within \(Self.minimumMaxCharsLimit)...\(Self.maximumMaxCharsLimit)."
                )
            }
            defaultMaxChars = decodedMaxChars
        } else {
            defaultMaxChars = Self.defaultMaxCharsLimit
        }
        storeID = try container.decodeIfPresent(StoreID.self, forKey: .storeID)
        // Legacy packs without `allowedMountedRoots` strictly default to empty (deny all mounted roots).
        let decodedConsents = try container.decodeIfPresent([MountedRootConsent].self, forKey: .allowedMountedRoots) ?? []
        for consent in decodedConsents where consent.bindingGeneration == 0 {
            throw DecodingError.dataCorruptedError(
                forKey: .allowedMountedRoots,
                in: container,
                debugDescription: "MountedRootConsent bindingGeneration must be >= 1."
            )
        }
        var seenConsents: Set<MountedRootConsent> = []
        allowedMountedRoots = decodedConsents.filter { seenConsents.insert($0).inserted }
    }

    /// Evaluates whether a specific mounted root generation is explicitly consented under `reactionID`.
    public func allowsMountedRoot(
        bindingID: RootBindingID,
        generation: UInt64,
        reactionID: ReactionID
    ) -> Bool {
        guard let storeID, allows(reactionID: reactionID) else { return false }
        return allowedMountedRoots.contains(MountedRootConsent(
            storeID: storeID,
            reactionID: reactionID,
            bindingID: bindingID,
            bindingGeneration: generation
        ))
    }

    /// Evaluates whether `item` is permitted under this deny-by-default Context Pack.
    public func allows(
        _ item: Item,
        additionalText: String? = nil,
        rootBindingGenerations: [RootBindingID: UInt64] = [:]
    ) -> Bool {
        // Deny-by-default: must explicitly allow at least one reaction and match the item's reaction.
        guard !allowedReactionIDs.isEmpty, allowedReactionIDs.contains(item.reactionIdentifier) else {
            return false
        }
        guard let locator = ItemLocator(itemID: item.id) else {
            return false
        }
        if case .mounted(_, let bindingID, _) = locator {
            guard let generation = rootBindingGenerations[bindingID],
                  allowsMountedRoot(bindingID: bindingID, generation: generation, reactionID: item.reactionIdentifier)
            else {
                return false
            }
        }
        if !allowedKinds.isEmpty, !allowedKinds.contains(ItemKind(of: item)) {
            return false
        }
        if !allowedSites.isEmpty {
            let itemHosts = Self.candidateHosts(of: item)
            let matchesAllowedSite = itemHosts.contains { host in
                allowedSites.contains { allowed in
                    host == allowed || host.hasSuffix(".\(allowed)")
                }
            }
            guard matchesAllowedSite else { return false }
        }
        if excludeDiscordDirectMessages, Self.isDiscordDirectMessage(item) {
            return false
        }
        if excludeReceiptsAndOrders, MCPSecretRedactor.looksLikeReceiptOrOrder(item, additionalText: additionalText) {
            return false
        }
        return true
    }

    /// Whether the pack was made for the store of identity `store`. No pack is for a store
    /// without an identity.
    public func isForStore(_ store: StoreID?) -> Bool {
        guard let store, let storeID else { return false }
        return store == storeID
    }

    /// Evaluates whether `reactionID` is permitted under this deny-by-default Context Pack.
    public func allows(reactionID: ReactionID) -> Bool {
        !allowedReactionIDs.isEmpty && allowedReactionIDs.contains(reactionID)
    }

    public static func normalizedSlug(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out = ""
        var lastWasDash = false
        for scalar in lower.unicodeScalars {
            if (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57) {
                out.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !out.isEmpty && !lastWasDash {
                out.append("-")
                lastWasDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "pack" : String(out.prefix(48))
    }

    private static func normalizedSites(_ raw: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for entry in raw {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let stripped = trimmed
                .replacingOccurrences(of: "https://", with: "")
                .replacingOccurrences(of: "http://", with: "")
                .split(separator: "/").first.map(String.init) ?? ""
            guard !stripped.isEmpty, seen.insert(stripped).inserted else { continue }
            result.append(stripped)
        }
        return result
    }

    private static func candidateHosts(of item: Item) -> [String] {
        var hosts: [String] = []
        if let site = item.site?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !site.isEmpty {
            hosts.append(site)
        }
        var urls: [URL] = []
        if case .link(let url) = item.payload { urls.append(url) }
        if let pageURL = item.provenance.pageURL { urls.append(pageURL) }
        if let sourceURL = item.provenance.sourceURL { urls.append(sourceURL) }
        for url in urls {
            if let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty {
                hosts.append(host)
            }
        }
        return hosts
    }

    private static func isDiscordDirectMessage(_ item: Item) -> Bool {
        if case .link(let url) = item.payload, DiscordAddress.message(from: url)?.isDirectMessage == true {
            return true
        }
        if let page = item.provenance.pageURL, DiscordAddress.message(from: page)?.isDirectMessage == true {
            return true
        }
        if let source = item.provenance.sourceURL, DiscordAddress.message(from: source)?.isDirectMessage == true {
            return true
        }
        return false
    }
}

/// Metadata for a minted per-client bearer token (never stores raw secret after initial minting).
///
/// A token authorizes exactly one Context Pack: the pack of identifier `packID`, made for the
/// store `storeID`. Both are fixed when the token is minted and never follow a name, so a pack
/// deleted or renamed and another given its name is never reached by the old pack's token.
/// `packName` is display metadata only. Tokens minted before packs were bound by identifier
/// have neither and are refused.
public struct MCPClientTokenSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var clientLabel: String
    public var packName: String
    public var packID: UUID?
    public var storeID: StoreID?
    public var tokenPrefix: String
    public var createdAt: Date
    public var revokedAt: Date?

    public init(
        id: UUID = UUID(),
        clientLabel: String,
        packName: String,
        packID: UUID?,
        storeID: StoreID?,
        tokenPrefix: String,
        createdAt: Date = Date(),
        revokedAt: Date? = nil
    ) {
        self.id = id
        self.clientLabel = clientLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        self.packName = MCPContextPack.normalizedSlug(packName)
        self.packID = packID
        self.storeID = storeID
        self.tokenPrefix = tokenPrefix
        self.createdAt = createdAt
        self.revokedAt = revokedAt
    }

    public var isRevoked: Bool { revokedAt != nil }
}

/// Returned exactly once when minting a new per-client localhost MCP bearer token.
public struct MintedMCPClientToken: Sendable, Equatable {
    public var summary: MCPClientTokenSummary
    public var rawBearerToken: String

    public init(summary: MCPClientTokenSummary, rawBearerToken: String) {
        self.summary = summary
        self.rawBearerToken = rawBearerToken
    }
}

/// Authenticated client identity resolved from a valid bearer token on the warm localhost MCP endpoint.
///
/// The token's authority is the immutable pair (`packID`, `storeID`); `packName` is the name the
/// pack had when last seen, kept for audit display only and never used to find the pack.
public struct VerifiedMCPClientToken: Sendable, Equatable {
    public var tokenID: UUID
    public var clientLabel: String
    public var packName: String
    public var packID: UUID
    public var storeID: StoreID

    public init(tokenID: UUID, clientLabel: String, packName: String, packID: UUID, storeID: StoreID) {
        self.tokenID = tokenID
        self.clientLabel = clientLabel
        self.packName = packName
        self.packID = packID
        self.storeID = storeID
    }
}

/// One append-only durable audit record written to `Application Support/mcp-audit.jsonl` (`0o600`)
/// whenever an MCP client reads from the archive.
public struct MCPAuditEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var timestamp: Date
    public var transport: String
    public var packName: String?
    public var clientLabel: String?
    public var method: String
    public var target: String
    public var storePath: String
    public var returnedItemCount: Int
    public var redactionCount: Int
    public var wasDenied: Bool
    public var denialReason: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        transport: String,
        packName: String?,
        clientLabel: String? = nil,
        method: String,
        target: String,
        storePath: String,
        returnedItemCount: Int = 0,
        redactionCount: Int = 0,
        wasDenied: Bool = false,
        denialReason: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.transport = transport
        self.packName = packName
        self.clientLabel = clientLabel
        self.method = method
        self.target = target
        self.storePath = storePath
        self.returnedItemCount = returnedItemCount
        self.redactionCount = redactionCount
        self.wasDenied = wasDenied
        self.denialReason = denialReason
    }
}

/// Live state of the optional warm `127.0.0.1` Streamable HTTP MCP server.
public struct WarmMCPServerConfiguration: Codable, Sendable, Equatable {
    public static let defaultPort: UInt16 = 48175

    public var isEnabled: Bool
    public var port: UInt16

    public static let disabled = WarmMCPServerConfiguration(isEnabled: false, port: defaultPort)

    public init(isEnabled: Bool = false, port: UInt16 = defaultPort) {
        self.isEnabled = isEnabled
        self.port = port >= 1024 ? port : Self.defaultPort
    }
}

// MARK: - "Ask Your Archive" (⌘K Local-First Grounded Q&A)

public enum LocalLLMBackendKind: String, Codable, Sendable, Equatable, CaseIterable, Identifiable {
    case extractiveOnly = "extractive_only"
    case appleFoundationModels = "apple_foundation_models"
    case ollama
    case lmStudio = "lm_studio"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .extractiveOnly: "Local Extractive (Zero Model Required)"
        case .appleFoundationModels: "Apple Foundation Models (On-Device)"
        case .ollama: "Ollama (Localhost)"
        case .lmStudio: "LM Studio (Localhost)"
        }
    }

    public var defaultEndpoint: String {
        switch self {
        case .extractiveOnly, .appleFoundationModels: ""
        case .ollama: "http://127.0.0.1:11434"
        case .lmStudio: "http://127.0.0.1:1234"
        }
    }

    public var defaultModelName: String {
        switch self {
        case .extractiveOnly, .appleFoundationModels: ""
        case .ollama: "llama3.2"
        case .lmStudio: "local-model"
        }
    }
}

/// User configuration for local-first grounded archive Q&A (`⌘K`).
/// Restricts Ollama / LM Studio endpoints strictly to loopback (`127.0.0.1` / `localhost` / `::1`)
/// unless `allowRemoteHost` is explicitly opted in.
public struct LocalLLMSettings: Codable, Sendable, Equatable {
    public var backend: LocalLLMBackendKind
    public var endpointURLString: String
    public var modelName: String
    public var allowRemoteHost: Bool
    public var maximumContextItems: Int

    public static let `default` = LocalLLMSettings()

    public init(
        backend: LocalLLMBackendKind = .extractiveOnly,
        endpointURLString: String = "http://127.0.0.1:11434",
        modelName: String = "llama3.2",
        allowRemoteHost: Bool = false,
        maximumContextItems: Int = 8
    ) {
        self.backend = backend
        self.endpointURLString = endpointURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        self.modelName = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.allowRemoteHost = allowRemoteHost
        self.maximumContextItems = min(max(1, maximumContextItems), 20)
    }
}

public enum LocalLLMError: Error, LocalizedError, Equatable, Sendable {
    case invalidEndpointURL
    case credentialsInEndpointURLNotAllowed
    case remoteHostBlocked(String)
    case emptyQuestion
    case backendUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpointURL:
            "The local LLM endpoint must be a valid http:// or https:// URL."
        case .credentialsInEndpointURLNotAllowed:
            "Endpoint URLs must not contain embedded usernames or passwords."
        case .remoteHostBlocked(let host):
            "Blocked non-loopback LLM host '\(host)'. Only localhost / 127.0.0.1 is permitted unless you explicitly enable remote hosts."
        case .emptyQuestion:
            "Enter a question to ask your archive."
        case .backendUnavailable(let detail):
            detail
        }
    }
}

/// Validates user-configured Ollama / LM Studio endpoint URLs, enforcing loopback-only by default.
public enum LocalLLMEndpointValidator: Sendable {
    public static func validate(_ rawURL: String, allowRemoteHost: Bool) throws -> URL {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = components.host?.lowercased(),
              !host.isEmpty,
              let url = components.url
        else {
            throw LocalLLMError.invalidEndpointURL
        }
        if components.user != nil || components.password != nil {
            throw LocalLLMError.credentialsInEndpointURLNotAllowed
        }
        if !allowRemoteHost, !isLoopbackHost(host) {
            throw LocalLLMError.remoteHostBlocked(host)
        }
        return url
    }

    /// Whether `host` names the loopback interface: exactly `localhost`, a strict dotted-quad
    /// IPv4 literal in `127.0.0.0/8`, or an IPv6 literal equal to `::1` or IPv4-mapped
    /// `::ffff:127.0.0.0/104`. Anything else is a name for some resolver to answer, so
    /// `127.evil.example`, `127.0.0.1.nip.io`, shorthand `127.1` and out-of-range
    /// `127.256.0.1` are all refused. The literals are parsed as `inet_pton` parses them
    /// (four decimal octets, no leading zeros), in Swift so the open core builds on every
    /// platform it ships on. A name, even `localhost`, still has to resolve to loopback
    /// before anything is sent to it; the sender checks that.
    public static func isLoopbackHost(_ host: String) -> Bool {
        var candidate = host.lowercased()
        if candidate.hasPrefix("["), candidate.hasSuffix("]") {
            candidate = String(candidate.dropFirst().dropLast())
        }
        if candidate.contains(":") {
            guard let bytes = parseIPv6Literal(candidate) else { return false }
            return isLoopbackIPv6(bytes)
        }
        while candidate.hasSuffix(".") {
            candidate.removeLast()
        }
        if candidate == "localhost" { return true }
        guard let bytes = parseIPv4Literal(candidate) else { return false }
        return bytes[0] == 127
    }

    /// Whether the address bytes (4 for IPv4, 16 for IPv6) are loopback.
    public static func isLoopbackAddress(_ bytes: [UInt8]) -> Bool {
        switch bytes.count {
        case 4: bytes[0] == 127
        case 16: isLoopbackIPv6(bytes)
        default: false
        }
    }

    /// Strict IPv4 dotted-quad, as `inet_pton(AF_INET, ...)`: exactly four decimal octets of
    /// one to three digits, each at most 255, none with a leading zero.
    public static func parseIPv4Literal(_ text: String) -> [UInt8]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(4)
        for part in parts {
            guard (1...3).contains(part.utf8.count),
                  part.utf8.allSatisfy({ (48...57).contains($0) }),
                  !(part.utf8.count > 1 && part.utf8.first == 48),
                  let value = UInt16(part), value <= 255
            else { return nil }
            bytes.append(UInt8(value))
        }
        return bytes
    }

    /// Strict IPv6 literal, as `inet_pton(AF_INET6, ...)`: up to eight groups of one to four
    /// hex digits, at most one `::`, an optional strict dotted-quad tail, and no zone index.
    public static func parseIPv6Literal(_ text: String) -> [UInt8]? {
        guard !text.contains("%") else { return nil }
        let halves = text.components(separatedBy: "::")
        guard halves.count <= 2 else { return nil }
        let compressed = halves.count == 2

        func groups(_ segment: String, allowIPv4Tail: Bool) -> [UInt16]? {
            if segment.isEmpty { return [] }
            let parts = segment.split(separator: ":", omittingEmptySubsequences: false)
            var words: [UInt16] = []
            for (index, part) in parts.enumerated() {
                if allowIPv4Tail, index == parts.count - 1, part.contains(".") {
                    guard let v4 = parseIPv4Literal(String(part)) else { return nil }
                    words.append(UInt16(v4[0]) << 8 | UInt16(v4[1]))
                    words.append(UInt16(v4[2]) << 8 | UInt16(v4[3]))
                    continue
                }
                guard (1...4).contains(part.utf8.count),
                      part.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) }),
                      let value = UInt16(part, radix: 16)
                else { return nil }
                words.append(value)
            }
            return words
        }

        let words: [UInt16]
        if compressed {
            guard let left = groups(halves[0], allowIPv4Tail: false),
                  let right = groups(halves[1], allowIPv4Tail: true),
                  left.count + right.count <= 7
            else { return nil }
            words = left + Array(repeating: 0, count: 8 - left.count - right.count) + right
        } else {
            guard let all = groups(halves[0], allowIPv4Tail: true), all.count == 8 else { return nil }
            words = all
        }
        return words.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
    }

    private static func isLoopbackIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return false }
        if bytes[0..<15].allSatisfy({ $0 == 0 }), bytes[15] == 1 { return true }
        let mapped = bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF
        return mapped && bytes[12] == 127
    }
}

/// Clickable local citation anchored to an exact item and file on disk.
public struct ArchiveCitation: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(index)-\(itemID.rawValue)" }
    public var index: Int
    public var itemID: ItemID
    public var title: String
    public var reactionTitle: String
    public var filePath: String
    public var site: String?
    public var captureDate: Date
    public var excerpt: String

    public init(
        index: Int,
        itemID: ItemID,
        title: String,
        reactionTitle: String,
        filePath: String,
        site: String? = nil,
        captureDate: Date,
        excerpt: String
    ) {
        self.index = index
        self.itemID = itemID
        self.title = title
        self.reactionTitle = reactionTitle
        self.filePath = filePath
        self.site = site
        self.captureDate = captureDate
        self.excerpt = excerpt
    }
}

/// Grounded response returned by "Ask Your Archive" (`⌘K`).
public struct ArchiveAnswer: Codable, Sendable, Equatable {
    public var question: String
    public var answerMarkdown: String
    public var citations: [ArchiveCitation]
    public var backendUsed: String
    public var modelUsed: String?
    public var packNameUsed: String?
    public var isGroundedFallback: Bool

    public init(
        question: String,
        answerMarkdown: String,
        citations: [ArchiveCitation],
        backendUsed: String,
        modelUsed: String? = nil,
        packNameUsed: String? = nil,
        isGroundedFallback: Bool = false
    ) {
        self.question = question
        self.answerMarkdown = answerMarkdown
        self.citations = citations
        self.backendUsed = backendUsed
        self.modelUsed = modelUsed
        self.packNameUsed = packNameUsed
        self.isGroundedFallback = isGroundedFallback
    }
}

// MARK: - Named Multi-Vault Workspaces

/// First-class named archive folder workspace switchable from the menu bar.
public struct NamedVault: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var directoryPath: String
    public var defaultMCPPackName: String?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        directoryPath: String,
        defaultMCPPackName: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = cleanName.isEmpty ? URL(fileURLWithPath: directoryPath).lastPathComponent : cleanName
        self.directoryPath = StoreLocation.comparablePath(of: URL(fileURLWithPath: directoryPath, isDirectory: true))
        if let rawPack = defaultMCPPackName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawPack.isEmpty {
            self.defaultMCPPackName = MCPContextPack.normalizedSlug(rawPack)
        } else {
            self.defaultMCPPackName = nil
        }
        self.createdAt = createdAt
    }

    public var directoryURL: URL {
        URL(fileURLWithPath: directoryPath, isDirectory: true)
    }
}
