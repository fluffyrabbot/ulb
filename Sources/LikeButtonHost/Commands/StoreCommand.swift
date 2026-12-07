// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// The commands that work on the store without a browser or a window, run from the
/// application's executable on a Mac and from `like-button-host` elsewhere:
///
/// - `export` writes every item as JSON Lines on standard output (see `ItemExport`).
/// - `serve-mcp` serves the history over the Model Context Protocol on standard input
///   and output (see `ModelContextServer`).
/// - `share-storage` makes files that hold the same bytes keep them once (see
///   `ItemStore.shareStorageOfDuplicates()`).
/// - `search` queries the store with lexical, OCR, link, product, and optional Pro semantic
///   ranking, writing JSON Lines or Markdown on standard output.
/// - `related` finds visually or semantically related items for an item id or UUID (Pro).
/// - `ocr` prints indexed OCR text for an item id or UUID (Pro).
/// - `export-markdown` exports the store as an incremental Obsidian/Markdown vault (Pro).
///
/// Each takes `--store <folder>` to work on a store other than the one the application uses.
package enum StoreCommand {
    package static let exportName = "export"
    package static let modelContextServerName = "serve-mcp"
    package static let shareStorageName = "share-storage"
    package static let searchName = "search"
    package static let relatedName = "related"
    package static let ocrName = "ocr"
    package static let transcriptName = "transcript"
    package static let entitiesName = "entities"
    package static let healthName = "health"
    package static let digestName = "digest"
    package static let rulesName = "rules"
    package static let exportMarkdownName = "export-markdown"

    static let names = [
        exportName,
        modelContextServerName,
        shareStorageName,
        searchName,
        relatedName,
        ocrName,
        transcriptName,
        entitiesName,
        healthName,
        digestName,
        rulesName,
        exportMarkdownName,
    ]
    static let storeOption = "--store"

    private static let valueTakingOptions: Set<String> = [
        storeOption,
        "--reaction",
        "--site",
        "--kind",
        "--application",
        "--since",
        "--until",
        "--max-price",
        "--color",
        "--scene",
        "--aspect",
        "--min-width",
        "--min-height",
        "--entity-kind",
        "--entity",
        "--limit",
        "--template",
        "--period",
        "--undo",
        "--pack",
        "--port",
    ]

    private static let jsonEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    package static func usage(programName: String = "like-button-host") -> String {
        """
          \(programName) export [--store <folder>]
            Writes every saved item as JSON Lines on standard output: one item to a
            line, with its reaction, kind, date, origin, a link's address and a text's
            words, for a language model or any other program to read.
          \(programName) serve-mcp [--pack <name>] [--http [--port <port>]] [--store <folder>]
            Serves the saved items over the Model Context Protocol on standard input and
            output (read-only). Add --pack <name> for a deny-by-default Pro v2 Context Pack
            or --http [--port <port>] for the 127.0.0.1 Bearer-authenticated Streamable HTTP server.
          \(programName) share-storage [--store <folder>]
            Makes saved files that hold the same bytes share their storage, where the
            file system can (APFS, Btrfs, XFS). Every file keeps its name, record and dates.
          \(programName) search [<query>...] [--semantic] [--reaction <id-or-title>] [--site <host>] [--kind <kind>] [--application <name>] [--since <YYYY-MM-DD|ISO8601>] [--until <YYYY-MM-DD|ISO8601>] [--products] [--max-price <amount>] [--snapshots] [--color <#RRGGBB>] [--scene <label>] [--aspect <portrait|square|landscape>] [--min-width <px>] [--min-height <px>] [--entity-kind <kind>] [--entity <value>] [--limit <N>] [--jsonl | --markdown] [--store <folder>]
            Searches saved items (including OCR and extracted link text when indexed) and
            writes matching records as JSON Lines (default) or Markdown on standard output.
          \(programName) related <item-id-or-uuid> [--limit <N>] [--jsonl | --markdown] [--store <folder>]
            Lists visually or semantically related items for a saved item (requires Pro).
          \(programName) ocr <item-id-or-uuid> [--store <folder>]
            Writes indexed Apple Vision OCR text for an image or PDF item to standard output.
          \(programName) transcript <item-id-or-uuid> [--timestamps] [--store <folder>]
            Writes indexed audio/video speech, keyframe OCR, or YouTube caption transcript text (requires Pro v2).
          \(programName) entities <item-id-or-uuid> [--store <folder>]
            Writes extracted structured entities and PDF bibliographic metadata as JSON (requires Pro v2).
          \(programName) health [--store <folder>]
            Writes storage usage, APFS duplicate preview, cloud-eviction readiness, image provenance audit, and cached link health as JSON (requires Pro v2).
          \(programName) digest [--period weekly|monthly] [--markdown | --json] [--store <folder>]
            Synthesizes a local sitting and taste digest in Markdown (default) or JSON (requires Pro v2).
          \(programName) rules [--apply | --undo <journal-id>] [--json] [--store <folder>]
            Previews configured deterministic filing rules (dry run by default), applies them with a durable undo journal, or rolls back a journal batch (requires Pro v2).
          \(programName) export-markdown <destination> [--clone-media | --copy-media | --no-media] [--reaction-subfolders] [--no-related] [--no-incremental] [--template <pattern>] [--since <YYYY-MM-DD|ISO8601>] [--json] [--store <folder>]
            Exports the store as a Markdown/Obsidian vault with YAML frontmatter and managed blocks (requires Pro).
        """
    }

    /// Whether the arguments name one of these commands.
    package static func isNamed(in arguments: [String]) -> Bool {
        guard let name = arguments.dropFirst().first else { return false }
        return names.contains(name)
    }

    /// Returns the explicit `--store <folder>` directory when `arguments` name a store command with one.
    package static func explicitStoreDirectory(in arguments: [String]) -> URL? {
        let words = Array(arguments.dropFirst())
        guard let name = words.first, names.contains(name) else { return nil }
        let options = Array(words.dropFirst())
        var index = 0
        while index < options.count {
            let token = options[index]
            if token == "--" { break }
            if token == storeOption {
                guard index + 1 < options.count, !options[index + 1].isEmpty else { return nil }
                return URL(fileURLWithPath: options[index + 1], isDirectory: true)
            }
            if valueTakingOptions.contains(token) {
                index += 2
            } else {
                index += 1
            }
        }
        return nil
    }

    /// Runs the command the arguments name, and returns the program's exit status.
    ///
    /// - Parameter storeDirectory: the store the application uses, and whether it is a
    ///   folder the person chose that is not there; asked only when no store is given.
    package static func run(
        arguments: [String],
        programName: String = "like-button-host",
        version: String = BuildVersion.stated,
        capabilities: ProCapabilities = .openSource,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool)
    ) -> Int32 {
        run(
            arguments: arguments,
            programName: programName,
            version: version,
            capabilities: capabilities,
            storeDirectory: storeDirectory,
            input: .standardInput,
            output: .standardOutput,
            errorOutput: .standardError
        )
    }

    package static func run(
        arguments: [String],
        programName: String = "like-button-host",
        version: String = BuildVersion.stated,
        capabilities: ProCapabilities = .openSource,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        input: FileHandle,
        output: FileHandle,
        errorOutput: FileHandle = .standardError
    ) -> Int32 {
        let words = Array(arguments.dropFirst())
        guard let name = words.first, names.contains(name) else { return 64 }
        let options = Array(words.dropFirst())

        switch name {
        case exportName, shareStorageName:
            return runLegacyCommand(
                name: name,
                options: options,
                programName: programName,
                version: version,
                capabilities: capabilities,
                storeDirectory: storeDirectory,
                input: input,
                output: output,
                errorOutput: errorOutput
            )
        case modelContextServerName:
            return runModelContextServer(
                options: options,
                programName: programName,
                version: version,
                capabilities: capabilities,
                storeDirectory: storeDirectory,
                input: input,
                output: output,
                errorOutput: errorOutput
            )
        case searchName:
            return runSearch(
                options: options,
                programName: programName,
                capabilities: capabilities,
                storeDirectory: storeDirectory,
                output: output,
                errorOutput: errorOutput
            )
        case relatedName:
            return runRelated(
                options: options,
                programName: programName,
                capabilities: capabilities,
                storeDirectory: storeDirectory,
                output: output,
                errorOutput: errorOutput
            )
        case ocrName:
            return runOCR(
                options: options,
                programName: programName,
                capabilities: capabilities,
                storeDirectory: storeDirectory,
                output: output,
                errorOutput: errorOutput
            )
        case transcriptName:
            return runTranscript(
                options: options,
                programName: programName,
                capabilities: capabilities,
                storeDirectory: storeDirectory,
                output: output,
                errorOutput: errorOutput
            )
        case entitiesName:
            return runEntities(
                options: options,
                programName: programName,
                capabilities: capabilities,
                storeDirectory: storeDirectory,
                output: output,
                errorOutput: errorOutput
            )
        case healthName:
            return runHealth(
                options: options,
                programName: programName,
                capabilities: capabilities,
                storeDirectory: storeDirectory,
                output: output,
                errorOutput: errorOutput
            )
        case digestName:
            return runDigest(
                options: options,
                programName: programName,
                capabilities: capabilities,
                storeDirectory: storeDirectory,
                output: output,
                errorOutput: errorOutput
            )
        case rulesName:
            return runRules(
                options: options,
                programName: programName,
                capabilities: capabilities,
                storeDirectory: storeDirectory,
                output: output,
                errorOutput: errorOutput
            )
        case exportMarkdownName:
            return runExportMarkdown(
                options: options,
                programName: programName,
                capabilities: capabilities,
                storeDirectory: storeDirectory,
                output: output,
                errorOutput: errorOutput
            )
        default:
            return 64
        }
    }

    // MARK: - Legacy Commands

    private static func runLegacyCommand(
        name: String,
        options: [String],
        programName: String,
        version: String,
        capabilities: ProCapabilities,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        input: FileHandle,
        output: FileHandle,
        errorOutput: FileHandle
    ) -> Int32 {
        let location: @Sendable () throws -> (directory: URL, isMissing: Bool)
        switch options.count {
        case 0:
            location = storeDirectory
        case 2 where options[0] == storeOption && !options[1].isEmpty:
            let directory = URL(fileURLWithPath: options[1], isDirectory: true)
            location = { HostSettingsStore.explicitStoreLocation(directory) }
        default:
            writeError("Usage:\n\(usage(programName: programName))", to: errorOutput)
            return 64
        }
        guard let itemStore = openReadyStore(from: location, errorOutput: errorOutput) else {
            return 1
        }
        if name == shareStorageName {
            do {
                let report = try itemStore.shareStorageOfDuplicates()
                writeError(description(of: report, in: itemStore), to: errorOutput)
                return report.isSupported ? 0 : 1
            } catch {
                writeError("The files could not be made to share storage: \(error.localizedDescription)", to: errorOutput)
                return 1
            }
        }
        do {
            let count = try ItemExport.write(itemStore, to: output, enrichment: capabilities.enrichment)
            writeError("Exported \(count) \(count == 1 ? "item" : "items") from \(itemStore.rootDirectory.nativePath).", to: errorOutput)
            return 0
        } catch {
            writeError("The items could not be exported: \(error.localizedDescription)", to: errorOutput)
            return 1
        }
    }

    private static func runModelContextServer(
        options: [String],
        programName: String,
        version: String,
        capabilities: ProCapabilities,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        input: FileHandle,
        output: FileHandle,
        errorOutput: FileHandle
    ) -> Int32 {
        var packName: String?
        var useHTTP = false
        var httpPort: UInt16 = WarmMCPServerConfiguration.defaultPort
        var storeOverride: URL?
        var index = 0

        while index < options.count {
            let token = options[index]
            switch token {
            case "--pack":
                guard index + 1 < options.count, !options[index + 1].isEmpty else {
                    writeError("--pack requires a Context Pack name.\nUsage:\n\(usage(programName: programName))", to: errorOutput)
                    return 64
                }
                packName = options[index + 1]
                index += 2
            case "--http":
                useHTTP = true
                index += 1
            case "--port":
                guard index + 1 < options.count,
                      let parsed = UInt16(options[index + 1]),
                      parsed >= 1024
                else {
                    writeError("--port requires an unprivileged TCP port (1024-65535).\nUsage:\n\(usage(programName: programName))", to: errorOutput)
                    return 64
                }
                httpPort = parsed
                index += 2
            case storeOption:
                guard index + 1 < options.count, !options[index + 1].isEmpty else {
                    writeError("\(storeOption) requires a folder path.", to: errorOutput)
                    return 64
                }
                storeOverride = URL(fileURLWithPath: options[index + 1], isDirectory: true)
                index += 2
            default:
                writeError("Usage:\n\(usage(programName: programName))", to: errorOutput)
                return 64
            }
        }

        let location: @Sendable () throws -> (directory: URL, isMissing: Bool)
        if let storeOverride {
            location = { HostSettingsStore.explicitStoreLocation(storeOverride) }
        } else {
            location = storeDirectory
        }
        let cache = StoreCache { directory in
            ItemStore(rootDirectory: directory)
        }
        let resolveStore: @Sendable () throws -> (store: ItemStore, isStoreMissing: Bool) = {
            let resolved = try location()
            return (cache.store(at: resolved.directory), resolved.isMissing)
        }

        if useHTTP {
            guard capabilities.contextPacks.isAvailable else {
                writeError("The warm localhost HTTP MCP server requires an active Pro v2 license.", to: errorOutput)
                return 1
            }
            let server = LocalhostMCPServer(
                resolveStore: resolveStore,
                version: version,
                capabilities: capabilities,
                port: httpPort
            )
            do {
                try server.start()
                writeError("Serving ULB MCP on http://127.0.0.1:\(server.boundPort)/mcp (Bearer token required).", to: errorOutput)
                server.waitUntilStopped()
                return 0
            } catch {
                writeError("Localhost MCP server failed: \(error.localizedDescription)", to: errorOutput)
                return 1
            }
        }

        var resolvedPack: MCPContextPack?
        if let packName {
            guard capabilities.contextPacks.isAvailable else {
                writeError("Scoped MCP Context Packs require an active Pro v2 license.", to: errorOutput)
                return 1
            }
            guard let pack = capabilities.contextPacks.contextPack(named: packName) else {
                writeError("No MCP Context Pack is named '\(packName)'.", to: errorOutput)
                return 1
            }
            resolvedPack = pack
        }

        return ModelContextServer(
            resolveStore: resolveStore,
            version: version,
            capabilities: capabilities,
            activePack: resolvedPack,
            transportLabel: "stdio"
        ).run(input: input, output: output, errorOutput: errorOutput)
    }

    // MARK: - Search Command

    private enum OutputFormat {
        case jsonl
        case markdown
    }

    private struct CLIUsageError: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private struct SearchArguments {
        var words: [String] = []
        var semantic = false
        var reaction: String?
        var site: String?
        var kind: ItemKind?
        var application: String?
        var since: Date?
        var until: Date?
        var productsOnly = false
        var maximumPriceAmount: Decimal?
        var offlineSnapshotsOnly = false
        var visualFilter = VisualFilter()
        var entityFilter = EntityFilter()
        var limit = 25
        var format: OutputFormat = .jsonl
        var storeOverride: URL?
    }

    private struct SearchHitRecord: Encodable {
        var description: ItemDescription
        var snippet: String?
        var matchedFields: [String]?
        var snippets: [String: String]?
        var relevanceScore: Double?

        func encode(to encoder: Encoder) throws {
            try description.encode(to: encoder)
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(snippet, forKey: .snippet)
            try container.encodeIfPresent(matchedFields, forKey: .matchedFields)
            try container.encodeIfPresent(snippets, forKey: .snippets)
            try container.encodeIfPresent(relevanceScore, forKey: .relevanceScore)
        }

        private enum CodingKeys: String, CodingKey {
            case snippet, matchedFields, snippets, relevanceScore
        }
    }

    private static func parseSearchArguments(_ options: [String]) throws -> SearchArguments {
        var parsed = SearchArguments()
        var formatSpecified = false
        var positionalOnly = false
        var index = 0

        func nextValue(for flag: String) throws -> String {
            guard index + 1 < options.count, !options[index + 1].isEmpty else {
                throw CLIUsageError(message: "\(flag) requires a value.")
            }
            index += 2
            return options[index - 1]
        }

        while index < options.count {
            let token = options[index]
            if positionalOnly {
                parsed.words.append(contentsOf: token.split(whereSeparator: \.isWhitespace).map(String.init))
                index += 1
                continue
            }
            if token == "--" {
                positionalOnly = true
                index += 1
                continue
            }
            switch token {
            case "--semantic":
                parsed.semantic = true
                index += 1
            case "--reaction":
                parsed.reaction = try nextValue(for: token)
            case "--site":
                parsed.site = try nextValue(for: token)
            case "--kind":
                let raw = try nextValue(for: token)
                guard let kind = ItemKind(name: raw.lowercased()) else {
                    let valid = ItemKind.allCases.map(\.name).joined(separator: ", ")
                    throw CLIUsageError(message: "Unknown kind '\(raw)'; expected one of: \(valid).")
                }
                parsed.kind = kind
            case "--application":
                parsed.application = try nextValue(for: token)
            case "--since":
                let raw = try nextValue(for: token)
                parsed.since = try parseDate(raw, endOfDay: false)
            case "--until":
                let raw = try nextValue(for: token)
                parsed.until = try parseDate(raw, endOfDay: true)
            case "--products":
                parsed.productsOnly = true
                index += 1
            case "--max-price":
                let raw = try nextValue(for: token)
                guard let amount = ProductSnapshot.parsePriceAmount(raw) else {
                    throw CLIUsageError(message: "Invalid price '\(raw)' for --max-price.")
                }
                parsed.maximumPriceAmount = amount
            case "--snapshots":
                parsed.offlineSnapshotsOnly = true
                index += 1
            case "--color":
                let raw = try nextValue(for: token)
                guard let normalized = ColorSwatch.normalizeHex(raw) else {
                    throw CLIUsageError(message: "Invalid hex color '\(raw)' for --color; expected #RRGGBB.")
                }
                parsed.visualFilter.targetColorHex = normalized
            case "--scene":
                let raw = try nextValue(for: token).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty else {
                    throw CLIUsageError(message: "--scene requires a non-empty label.")
                }
                parsed.visualFilter.sceneLabel = raw
            case "--aspect":
                let raw = try nextValue(for: token)
                guard let aspect = AspectRatioCategory(rawValue: raw.lowercased()) else {
                    let valid = AspectRatioCategory.allCases.map(\.rawValue).joined(separator: ", ")
                    throw CLIUsageError(message: "Unknown aspect '\(raw)'; expected one of: \(valid).")
                }
                parsed.visualFilter.aspectRatio = aspect
            case "--min-width":
                let raw = try nextValue(for: token)
                guard let width = Int(raw), width > 0 else {
                    throw CLIUsageError(message: "--min-width must be a positive whole number of pixels.")
                }
                parsed.visualFilter.minimumPixelWidth = width
            case "--min-height":
                let raw = try nextValue(for: token)
                guard let height = Int(raw), height > 0 else {
                    throw CLIUsageError(message: "--min-height must be a positive whole number of pixels.")
                }
                parsed.visualFilter.minimumPixelHeight = height
            case "--entity-kind":
                let raw = try nextValue(for: token)
                guard let entityKind = EntityKind(rawValue: raw.lowercased()) else {
                    let valid = EntityKind.allCases.map(\.rawValue).joined(separator: ", ")
                    throw CLIUsageError(message: "Unknown entity kind '\(raw)'; expected one of: \(valid).")
                }
                parsed.entityFilter.kind = entityKind
            case "--entity":
                let raw = try nextValue(for: token).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty else {
                    throw CLIUsageError(message: "--entity requires a non-empty value.")
                }
                parsed.entityFilter.value = raw
            case "--limit":
                let raw = try nextValue(for: token)
                guard let limit = Int(raw), (1...1000).contains(limit) else {
                    throw CLIUsageError(message: "--limit must be a whole number between 1 and 1000.")
                }
                parsed.limit = limit
            case "--jsonl":
                if formatSpecified && parsed.format != .jsonl {
                    throw CLIUsageError(message: "Specify either --jsonl or --markdown, not both.")
                }
                parsed.format = .jsonl
                formatSpecified = true
                index += 1
            case "--markdown":
                if formatSpecified && parsed.format != .markdown {
                    throw CLIUsageError(message: "Specify either --jsonl or --markdown, not both.")
                }
                parsed.format = .markdown
                formatSpecified = true
                index += 1
            case storeOption:
                let raw = try nextValue(for: token)
                parsed.storeOverride = URL(fileURLWithPath: raw, isDirectory: true)
            default:
                if token.hasPrefix("-") {
                    throw CLIUsageError(message: "Unknown option '\(token)'.")
                }
                parsed.words.append(contentsOf: token.split(whereSeparator: \.isWhitespace).map(String.init))
                index += 1
            }
        }

        if parsed.semantic && parsed.words.isEmpty {
            throw CLIUsageError(message: "--semantic requires a search query.")
        }
        return parsed
    }

    private static func runSearch(
        options: [String],
        programName: String,
        capabilities: ProCapabilities,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        output: FileHandle,
        errorOutput: FileHandle
    ) -> Int32 {
        let parsed: SearchArguments
        do {
            parsed = try parseSearchArguments(options)
        } catch {
            writeError("\(error.localizedDescription)\nUsage:\n\(usage(programName: programName))", to: errorOutput)
            return 64
        }

        if parsed.semantic && !capabilities.semantic.isAvailable {
            writeError("Semantic search requires an active Pro license.", to: errorOutput)
            return 1
        }
        if !parsed.visualFilter.isEmpty && !capabilities.semantic.isVisualIntelligenceAvailable {
            writeError("Visual filters (--color, --scene, --aspect, --min-width, --min-height) require an active Pro v2 license.", to: errorOutput)
            return 1
        }
        if !parsed.entityFilter.isEmpty && !capabilities.entities.isAvailable {
            writeError("Entity filters (--entity-kind, --entity) require an active Pro v2 license.", to: errorOutput)
            return 1
        }

        guard let itemStore = openReadyStore(
            override: parsed.storeOverride,
            defaultDirectory: storeDirectory,
            errorOutput: errorOutput
        ) else {
            return 1
        }

        let snapshot = itemStore.snapshot()
        var query = ItemQuery(
            words: parsed.words,
            kind: parsed.kind,
            site: parsed.site,
            sourceApplication: parsed.application,
            earliestDate: parsed.since,
            dateLimit: parsed.until,
            productsOnly: parsed.productsOnly,
            maximumPriceAmount: parsed.maximumPriceAmount,
            offlineSnapshotsOnly: parsed.offlineSnapshotsOnly,
            visualFilter: parsed.visualFilter.isEmpty ? nil : parsed.visualFilter,
            entityFilter: parsed.entityFilter.isEmpty ? nil : parsed.entityFilter
        )

        if let reactionSpec = parsed.reaction {
            guard let reaction = resolveReaction(reactionSpec, in: snapshot.reactions) else {
                let valid = snapshot.reactions.map(\.id.rawValue).joined(separator: ", ")
                writeError("No reaction matches '\(reactionSpec)'. Available reactions: \(valid).", to: errorOutput)
                return 1
            }
            query.reactionIdentifier = reaction.id
        }

        let service = QueryService(
            store: itemStore,
            enrichment: capabilities.enrichment,
            semantic: (parsed.semantic || !parsed.visualFilter.isEmpty) ? capabilities.semantic : NoOpSemanticScorer(),
            entities: !parsed.entityFilter.isEmpty ? capabilities.entities : NoOpEntityProvider()
        )
        let ranking: QueryRanking = parsed.semantic ? .relevance : .newestFirst
        let result = service.execute(query, in: snapshot, limit: parsed.limit, ranking: ranking)
        let reactionsByID = Dictionary(snapshot.reactions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let includeSearchMetadata = !query.words.isEmpty

        do {
            for match in result.matches {
                guard let reaction = reactionsByID[match.item.reactionIdentifier] else { continue }
                let description = ItemDescription(
                    item: match.item,
                    reaction: reaction,
                    store: itemStore,
                    fileSize: snapshot.fileSizes[match.item.id]
                )
                let bestSnippet = includeSearchMetadata ? preferredSnippet(for: match) : nil

                switch parsed.format {
                case .jsonl:
                    let serializedSnippets: [String: String]? = {
                        guard includeSearchMetadata, !match.snippets.isEmpty else { return nil }
                        var map: [String: String] = [:]
                        for (field, text) in match.snippets {
                            map[field.rawValue] = text
                        }
                        return map
                    }()
                    let record = SearchHitRecord(
                        description: description,
                        snippet: bestSnippet,
                        matchedFields: includeSearchMetadata && !match.matchedFields.isEmpty
                            ? match.matchedFields.map(\.rawValue).sorted()
                            : nil,
                        snippets: serializedSnippets,
                        relevanceScore: parsed.semantic ? match.relevanceScore : nil
                    )
                    try writeJSONLine(record, to: output)
                case .markdown:
                    try writeText(
                        renderSearchHitMarkdown(
                            item: match.item,
                            reaction: reaction,
                            description: description,
                            snippet: bestSnippet,
                            score: parsed.semantic ? match.relevanceScore : nil
                        ),
                        to: output
                    )
                }
            }
            return 0
        } catch {
            writeError("Search output failed: \(error.localizedDescription)", to: errorOutput)
            return 1
        }
    }

    // MARK: - Related Command

    private struct RelatedArguments {
        var itemSpec: String
        var limit = 10
        var format: OutputFormat = .jsonl
        var storeOverride: URL?
    }

    private struct RelatedHitRecord: Encodable {
        var description: ItemDescription
        var score: Double
        var reason: RelatedItemReason

        func encode(to encoder: Encoder) throws {
            try description.encode(to: encoder)
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(score, forKey: .score)
            try container.encode(reason, forKey: .reason)
        }

        private enum CodingKeys: String, CodingKey {
            case score, reason
        }
    }

    private static func parseRelatedArguments(_ options: [String]) throws -> RelatedArguments {
        var itemSpecs: [String] = []
        var limit = 10
        var format: OutputFormat = .jsonl
        var formatSpecified = false
        var storeOverride: URL?
        var positionalOnly = false
        var index = 0

        func nextValue(for flag: String) throws -> String {
            guard index + 1 < options.count, !options[index + 1].isEmpty else {
                throw CLIUsageError(message: "\(flag) requires a value.")
            }
            index += 2
            return options[index - 1]
        }

        while index < options.count {
            let token = options[index]
            if positionalOnly {
                itemSpecs.append(token)
                index += 1
                continue
            }
            if token == "--" {
                positionalOnly = true
                index += 1
                continue
            }
            switch token {
            case "--limit":
                let raw = try nextValue(for: token)
                guard let parsedLimit = Int(raw), (1...100).contains(parsedLimit) else {
                    throw CLIUsageError(message: "--limit must be a whole number between 1 and 100.")
                }
                limit = parsedLimit
            case "--jsonl":
                if formatSpecified && format != .jsonl {
                    throw CLIUsageError(message: "Specify either --jsonl or --markdown, not both.")
                }
                format = .jsonl
                formatSpecified = true
                index += 1
            case "--markdown":
                if formatSpecified && format != .markdown {
                    throw CLIUsageError(message: "Specify either --jsonl or --markdown, not both.")
                }
                format = .markdown
                formatSpecified = true
                index += 1
            case storeOption:
                let raw = try nextValue(for: token)
                storeOverride = URL(fileURLWithPath: raw, isDirectory: true)
            default:
                if token.hasPrefix("-") {
                    throw CLIUsageError(message: "Unknown option '\(token)'.")
                }
                itemSpecs.append(token)
                index += 1
            }
        }

        guard itemSpecs.count == 1, !itemSpecs[0].isEmpty else {
            throw CLIUsageError(message: "related requires exactly one <item-id-or-uuid>.")
        }
        return RelatedArguments(itemSpec: itemSpecs[0], limit: limit, format: format, storeOverride: storeOverride)
    }

    private static func runRelated(
        options: [String],
        programName: String,
        capabilities: ProCapabilities,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        output: FileHandle,
        errorOutput: FileHandle
    ) -> Int32 {
        let parsed: RelatedArguments
        do {
            parsed = try parseRelatedArguments(options)
        } catch {
            writeError("\(error.localizedDescription)\nUsage:\n\(usage(programName: programName))", to: errorOutput)
            return 64
        }

        guard capabilities.semantic.isAvailable else {
            writeError("Related item lookup requires an active Pro license.", to: errorOutput)
            return 1
        }

        guard let itemStore = openReadyStore(
            override: parsed.storeOverride,
            defaultDirectory: storeDirectory,
            errorOutput: errorOutput
        ) else {
            return 1
        }

        let snapshot = itemStore.snapshot()
        guard let sourceItem = resolveItem(parsed.itemSpec, in: snapshot, store: itemStore) else {
            writeError("No item matches '\(parsed.itemSpec)'.", to: errorOutput)
            return 1
        }

        let itemsByID = Dictionary(snapshot.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let reactionsByID = Dictionary(snapshot.reactions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let matches = capabilities.semantic.relatedItems(to: sourceItem.id, limit: parsed.limit)

        do {
            for match in matches where match.itemID != sourceItem.id && match.score.isFinite {
                guard let relatedItem = itemsByID[match.itemID],
                      let reaction = reactionsByID[relatedItem.reactionIdentifier]
                else { continue }
                let description = ItemDescription(
                    item: relatedItem,
                    reaction: reaction,
                    store: itemStore,
                    fileSize: snapshot.fileSizes[relatedItem.id]
                )
                switch parsed.format {
                case .jsonl:
                    try writeJSONLine(
                        RelatedHitRecord(description: description, score: match.score, reason: match.reason),
                        to: output
                    )
                case .markdown:
                    try writeText(
                        renderRelatedHitMarkdown(
                            item: relatedItem,
                            reaction: reaction,
                            description: description,
                            score: match.score,
                            reason: match.reason
                        ),
                        to: output
                    )
                }
            }
            return 0
        } catch {
            writeError("Related output failed: \(error.localizedDescription)", to: errorOutput)
            return 1
        }
    }

    // MARK: - OCR Command

    private struct OCRArguments {
        var itemSpec: String
        var storeOverride: URL?
    }

    private static func parseOCRArguments(_ options: [String]) throws -> OCRArguments {
        var itemSpecs: [String] = []
        var storeOverride: URL?
        var positionalOnly = false
        var index = 0

        while index < options.count {
            let token = options[index]
            if positionalOnly {
                itemSpecs.append(token)
                index += 1
                continue
            }
            if token == "--" {
                positionalOnly = true
                index += 1
                continue
            }
            if token == storeOption {
                guard index + 1 < options.count, !options[index + 1].isEmpty else {
                    throw CLIUsageError(message: "\(storeOption) requires a value.")
                }
                storeOverride = URL(fileURLWithPath: options[index + 1], isDirectory: true)
                index += 2
            } else if token.hasPrefix("-") {
                throw CLIUsageError(message: "Unknown option '\(token)'.")
            } else {
                itemSpecs.append(token)
                index += 1
            }
        }

        guard itemSpecs.count == 1, !itemSpecs[0].isEmpty else {
            throw CLIUsageError(message: "ocr requires exactly one <item-id-or-uuid>.")
        }
        return OCRArguments(itemSpec: itemSpecs[0], storeOverride: storeOverride)
    }

    private static func runOCR(
        options: [String],
        programName: String,
        capabilities: ProCapabilities,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        output: FileHandle,
        errorOutput: FileHandle
    ) -> Int32 {
        let parsed: OCRArguments
        do {
            parsed = try parseOCRArguments(options)
        } catch {
            writeError("\(error.localizedDescription)\nUsage:\n\(usage(programName: programName))", to: errorOutput)
            return 64
        }

        guard let itemStore = openReadyStore(
            override: parsed.storeOverride,
            defaultDirectory: storeDirectory,
            errorOutput: errorOutput
        ) else {
            return 1
        }

        let snapshot = itemStore.snapshot()
        guard let item = resolveItem(parsed.itemSpec, in: snapshot, store: itemStore) else {
            writeError("No item matches '\(parsed.itemSpec)'.", to: errorOutput)
            return 1
        }

        guard let rawText = capabilities.enrichment.ocrText(for: item.id),
              !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            if capabilities.enrichment is NoOpEnrichmentReader {
                writeError("OCR text lookup is not configured in this build.", to: errorOutput)
            } else if capabilities.license.isConfigured && capabilities.license.status == .unlicensed {
                writeError("OCR text lookup requires an active Pro license.", to: errorOutput)
            } else {
                writeError("No OCR text is indexed for '\(item.id.rawValue)'.", to: errorOutput)
            }
            return 1
        }

        do {
            let line = rawText.hasSuffix("\n") ? rawText : rawText + "\n"
            try writeText(line, to: output)
            return 0
        } catch {
            writeError("OCR output failed: \(error.localizedDescription)", to: errorOutput)
            return 1
        }
    }

    // MARK: - Transcript Command

    private struct TranscriptArguments {
        var itemSpec: String
        var includeTimestamps = false
        var storeOverride: URL?
    }

    private static func parseTranscriptArguments(_ options: [String]) throws -> TranscriptArguments {
        var itemSpecs: [String] = []
        var includeTimestamps = false
        var storeOverride: URL?
        var positionalOnly = false
        var index = 0

        while index < options.count {
            let token = options[index]
            if positionalOnly {
                itemSpecs.append(token)
                index += 1
                continue
            }
            if token == "--" {
                positionalOnly = true
                index += 1
                continue
            }
            if token == "--timestamps" {
                includeTimestamps = true
                index += 1
            } else if token == storeOption {
                guard index + 1 < options.count, !options[index + 1].isEmpty else {
                    throw CLIUsageError(message: "\(storeOption) requires a value.")
                }
                storeOverride = URL(fileURLWithPath: options[index + 1], isDirectory: true)
                index += 2
            } else if token.hasPrefix("-") {
                throw CLIUsageError(message: "Unknown option '\(token)'.")
            } else {
                itemSpecs.append(token)
                index += 1
            }
        }

        guard itemSpecs.count == 1, !itemSpecs[0].isEmpty else {
            throw CLIUsageError(message: "transcript requires exactly one <item-id-or-uuid>.")
        }
        return TranscriptArguments(itemSpec: itemSpecs[0], includeTimestamps: includeTimestamps, storeOverride: storeOverride)
    }

    private static func runTranscript(
        options: [String],
        programName: String,
        capabilities: ProCapabilities,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        output: FileHandle,
        errorOutput: FileHandle
    ) -> Int32 {
        let parsed: TranscriptArguments
        do {
            parsed = try parseTranscriptArguments(options)
        } catch {
            writeError("\(error.localizedDescription)\nUsage:\n\(usage(programName: programName))", to: errorOutput)
            return 64
        }

        guard capabilities.enrichment.isMediaTranscriptionAvailable else {
            writeError("Transcript lookup requires an active Pro v2 license.", to: errorOutput)
            return 1
        }

        guard let itemStore = openReadyStore(
            override: parsed.storeOverride,
            defaultDirectory: storeDirectory,
            errorOutput: errorOutput
        ) else {
            return 1
        }

        let snapshot = itemStore.snapshot()
        guard let item = resolveItem(parsed.itemSpec, in: snapshot, store: itemStore) else {
            writeError("No item matches '\(parsed.itemSpec)'.", to: errorOutput)
            return 1
        }

        if parsed.includeTimestamps {
            let cues = capabilities.enrichment.transcriptCues(for: item.id)
            if !cues.isEmpty {
                let rendered = cues.map { "[\($0.formattedTimestamp)] [\($0.source.title)] \($0.text)" }.joined(separator: "\n") + "\n"
                do {
                    try writeText(rendered, to: output)
                    return 0
                } catch {
                    writeError("Transcript output failed: \(error.localizedDescription)", to: errorOutput)
                    return 1
                }
            }
        }

        guard let rawText = capabilities.enrichment.transcriptText(for: item.id),
              !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            writeError("No transcript is indexed for '\(item.id.rawValue)'.", to: errorOutput)
            return 1
        }

        do {
            let line = rawText.hasSuffix("\n") ? rawText : rawText + "\n"
            try writeText(line, to: output)
            return 0
        } catch {
            writeError("Transcript output failed: \(error.localizedDescription)", to: errorOutput)
            return 1
        }
    }

    // MARK: - Entities Command

    private struct EntitiesArguments {
        var itemSpec: String
        var storeOverride: URL?
    }

    private static func parseEntitiesArguments(_ options: [String]) throws -> EntitiesArguments {
        var itemSpecs: [String] = []
        var storeOverride: URL?
        var positionalOnly = false
        var index = 0

        while index < options.count {
            let token = options[index]
            if positionalOnly {
                itemSpecs.append(token)
                index += 1
                continue
            }
            if token == "--" {
                positionalOnly = true
                index += 1
                continue
            }
            if token == storeOption {
                guard index + 1 < options.count, !options[index + 1].isEmpty else {
                    throw CLIUsageError(message: "\(storeOption) requires a value.")
                }
                storeOverride = URL(fileURLWithPath: options[index + 1], isDirectory: true)
                index += 2
            } else if token.hasPrefix("-") {
                throw CLIUsageError(message: "Unknown option '\(token)'.")
            } else {
                itemSpecs.append(token)
                index += 1
            }
        }

        guard itemSpecs.count == 1, !itemSpecs[0].isEmpty else {
            throw CLIUsageError(message: "entities requires exactly one <item-id-or-uuid>.")
        }
        return EntitiesArguments(itemSpec: itemSpecs[0], storeOverride: storeOverride)
    }

    private static func runEntities(
        options: [String],
        programName: String,
        capabilities: ProCapabilities,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        output: FileHandle,
        errorOutput: FileHandle
    ) -> Int32 {
        let parsed: EntitiesArguments
        do {
            parsed = try parseEntitiesArguments(options)
        } catch {
            writeError("\(error.localizedDescription)\nUsage:\n\(usage(programName: programName))", to: errorOutput)
            return 64
        }

        guard capabilities.entities.isAvailable else {
            writeError("Entity lookup requires an active Pro v2 license.", to: errorOutput)
            return 1
        }

        guard let itemStore = openReadyStore(
            override: parsed.storeOverride,
            defaultDirectory: storeDirectory,
            errorOutput: errorOutput
        ) else {
            return 1
        }

        let snapshot = itemStore.snapshot()
        guard let item = resolveItem(parsed.itemSpec, in: snapshot, store: itemStore) else {
            writeError("No item matches '\(parsed.itemSpec)'.", to: errorOutput)
            return 1
        }

        let summary = capabilities.entities.entitySummary(for: item.id)
        do {
            try writeJSONLine(summary, to: output)
            return 0
        } catch {
            writeError("Entities output failed: \(error.localizedDescription)", to: errorOutput)
            return 1
        }
    }

    // MARK: - Health Command

    private static func runHealth(
        options: [String],
        programName: String,
        capabilities: ProCapabilities,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        output: FileHandle,
        errorOutput: FileHandle
    ) -> Int32 {
        let storeOverride: URL?
        switch options.count {
        case 0:
            storeOverride = nil
        case 2 where options[0] == storeOption && !options[1].isEmpty:
            storeOverride = URL(fileURLWithPath: options[1], isDirectory: true)
        default:
            writeError("Usage:\n\(usage(programName: programName))", to: errorOutput)
            return 64
        }

        guard capabilities.archiveHealth.isAvailable else {
            writeError("Archive health diagnostics require an active Pro v2 license.", to: errorOutput)
            return 1
        }

        guard let itemStore = openReadyStore(
            override: storeOverride,
            defaultDirectory: storeDirectory,
            errorOutput: errorOutput
        ) else {
            return 1
        }

        let snapshot = itemStore.snapshot(preparing: false)
        let overview = capabilities.archiveHealth.overview(for: snapshot, in: itemStore)
        do {
            try writeJSONLine(overview, to: output)
            return 0
        } catch {
            writeError("Health output failed: \(error.localizedDescription)", to: errorOutput)
            return 1
        }
    }

    // MARK: - Digest Command

    private static func runDigest(
        options: [String],
        programName: String,
        capabilities: ProCapabilities,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        output: FileHandle,
        errorOutput: FileHandle
    ) -> Int32 {
        var period: DigestPeriod = .weekly
        var outputJSON = false
        var outputFormatSpecified = false
        var storeOverride: URL?
        var index = 0

        while index < options.count {
            let token = options[index]
            switch token {
            case "--period":
                guard index + 1 < options.count,
                      let parsed = DigestPeriod(rawValue: options[index + 1].lowercased())
                else {
                    writeError("--period requires 'weekly' or 'monthly'.\nUsage:\n\(usage(programName: programName))", to: errorOutput)
                    return 64
                }
                period = parsed
                index += 2
            case "--json":
                if outputFormatSpecified && !outputJSON {
                    writeError("Specify at most one of --markdown or --json.", to: errorOutput)
                    return 64
                }
                outputJSON = true
                outputFormatSpecified = true
                index += 1
            case "--markdown":
                if outputFormatSpecified && outputJSON {
                    writeError("Specify at most one of --markdown or --json.", to: errorOutput)
                    return 64
                }
                outputJSON = false
                outputFormatSpecified = true
                index += 1
            case storeOption:
                guard index + 1 < options.count, !options[index + 1].isEmpty else {
                    writeError("\(storeOption) requires a folder path.", to: errorOutput)
                    return 64
                }
                storeOverride = URL(fileURLWithPath: options[index + 1], isDirectory: true)
                index += 2
            default:
                writeError("Unknown option '\(token)'.\nUsage:\n\(usage(programName: programName))", to: errorOutput)
                return 64
            }
        }

        guard capabilities.automation.isAvailable else {
            writeError("Local archive digests require an active Pro v2 license.", to: errorOutput)
            return 1
        }

        guard let itemStore = openReadyStore(
            override: storeOverride,
            defaultDirectory: storeDirectory,
            errorOutput: errorOutput
        ) else {
            return 1
        }

        do {
            let snapshot = itemStore.snapshot(preparing: false)
            let report = try capabilities.automation.generateDigest(
                period: period,
                snapshot: snapshot,
                enrichment: capabilities.enrichment,
                now: Date()
            )
            if outputJSON {
                try writeJSONLine(report, to: output)
            } else {
                try writeText(report.markdown, to: output)
            }
            return 0
        } catch {
            writeError("Digest generation failed: \(error.localizedDescription)", to: errorOutput)
            return 1
        }
    }

    // MARK: - Rules Command

    private static func runRules(
        options: [String],
        programName: String,
        capabilities: ProCapabilities,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        output: FileHandle,
        errorOutput: FileHandle
    ) -> Int32 {
        enum Mode: Equatable {
            case dryRun
            case apply
            case undo(UUID)
        }
        var mode: Mode = .dryRun
        var modeSpecified = false
        var outputJSON = false
        var storeOverride: URL?
        var index = 0

        while index < options.count {
            let token = options[index]
            switch token {
            case "--apply":
                if modeSpecified {
                    writeError("Specify at most one of --apply or --undo.", to: errorOutput)
                    return 64
                }
                mode = .apply
                modeSpecified = true
                index += 1
            case "--undo":
                if modeSpecified {
                    writeError("Specify at most one of --apply or --undo.", to: errorOutput)
                    return 64
                }
                guard index + 1 < options.count, let journalID = UUID(uuidString: options[index + 1]) else {
                    writeError("--undo requires a valid journal batch UUID.", to: errorOutput)
                    return 64
                }
                mode = .undo(journalID)
                modeSpecified = true
                index += 2
            case "--json":
                outputJSON = true
                index += 1
            case storeOption:
                guard index + 1 < options.count, !options[index + 1].isEmpty else {
                    writeError("\(storeOption) requires a folder path.", to: errorOutput)
                    return 64
                }
                storeOverride = URL(fileURLWithPath: options[index + 1], isDirectory: true)
                index += 2
            default:
                writeError("Unknown option '\(token)'.\nUsage:\n\(usage(programName: programName))", to: errorOutput)
                return 64
            }
        }

        guard capabilities.automation.isAvailable else {
            writeError("Deterministic filing rules require an active Pro v2 license.", to: errorOutput)
            return 1
        }

        guard let itemStore = openReadyStore(
            override: storeOverride,
            defaultDirectory: storeDirectory,
            errorOutput: errorOutput
        ) else {
            return 1
        }

        do {
            switch mode {
            case .dryRun:
                let snapshot = itemStore.snapshot(preparing: false)
                let rules = capabilities.automation.filingRules()
                let preview = try capabilities.automation.previewFilingRules(
                    rules,
                    snapshot: snapshot,
                    in: itemStore,
                    enrichment: capabilities.enrichment,
                    entities: capabilities.entities
                )
                if outputJSON {
                    try writeJSONLine(preview, to: output)
                } else {
                    var summary = "Dry run: \(preview.actions.count) planned action(s) "
                        + "(\(preview.moveCount) move, \(preview.copyCount) copy, \(preview.tagOnlyCount) tag-only); "
                        + "skipped \(preview.skippedAlreadyFiledCount) already filed, \(preview.skippedDatalessCount) cloud-evicted.\n"
                    if !preview.storageCopyNotice.isEmpty {
                        summary += "\(preview.storageCopyNotice)\n"
                    }
                    try writeText(summary, to: output)
                }
            case .apply:
                let snapshot = itemStore.snapshot(preparing: false)
                let rules = capabilities.automation.filingRules()
                let preview = try capabilities.automation.previewFilingRules(
                    rules,
                    snapshot: snapshot,
                    in: itemStore,
                    enrichment: capabilities.enrichment,
                    entities: capabilities.entities
                )
                let report = try capabilities.automation.applyFilingRulePreview(preview, in: itemStore)
                if outputJSON {
                    try writeJSONLine(report, to: output)
                } else {
                    let journalNote = report.journalEntryID.map { " (journal: \($0.uuidString))" } ?? ""
                    try writeText(
                        "Applied \(report.totalAppliedCount) action(s): \(report.movedCount) moved, "
                            + "\(report.copiedCount) copied, \(report.taggedCount) tagged\(journalNote).\n",
                        to: output
                    )
                }
            case .undo(let journalID):
                let report = try capabilities.automation.undoFilingRuleJournalEntry(id: journalID, in: itemStore)
                if outputJSON {
                    try writeJSONLine(report, to: output)
                } else {
                    try writeText(
                        "Undid batch \(report.journalEntryID.uuidString): \(report.movedBackCount) moved back, "
                            + "\(report.removedCopiesCount) copies trashed, \(report.restoredTagsCount) tag lists restored.\n",
                        to: output
                    )
                }
            }
            return 0
        } catch {
            writeError("Rules command failed: \(error.localizedDescription)", to: errorOutput)
            return 1
        }
    }

    // MARK: - Export Markdown Command

    private struct ExportMarkdownArguments {
        var destinationURL: URL
        var options: MarkdownExportOptions
        var outputJSON = false
        var storeOverride: URL?
    }

    private static func parseExportMarkdownArguments(_ options: [String]) throws -> ExportMarkdownArguments {
        var destinations: [String] = []
        var exportOptions = MarkdownExportOptions()
        var mediaModeSpecified = false
        var outputJSON = false
        var storeOverride: URL?
        var positionalOnly = false
        var index = 0

        func nextValue(for flag: String) throws -> String {
            guard index + 1 < options.count, !options[index + 1].isEmpty else {
                throw CLIUsageError(message: "\(flag) requires a value.")
            }
            index += 2
            return options[index - 1]
        }

        func setMediaMode(_ mode: MarkdownExportMediaMode) throws {
            if mediaModeSpecified && exportOptions.mediaMode != mode {
                throw CLIUsageError(message: "Specify at most one of --clone-media, --copy-media, or --no-media.")
            }
            exportOptions.mediaMode = mode
            mediaModeSpecified = true
        }

        while index < options.count {
            let token = options[index]
            if positionalOnly {
                destinations.append(token)
                index += 1
                continue
            }
            if token == "--" {
                positionalOnly = true
                index += 1
                continue
            }
            switch token {
            case "--clone-media":
                try setMediaMode(.cloneOrCopy)
                index += 1
            case "--copy-media":
                try setMediaMode(.copy)
                index += 1
            case "--no-media":
                try setMediaMode(.none)
                index += 1
            case "--reaction-subfolders":
                exportOptions.preserveReactionSubfolders = true
                index += 1
            case "--no-related":
                exportOptions.includeRelatedWikilinks = false
                index += 1
            case "--no-incremental":
                exportOptions.incrementalManagedBlocks = false
                index += 1
            case "--template":
                exportOptions.fileNameTemplate = try nextValue(for: token)
            case "--since":
                let raw = try nextValue(for: token)
                exportOptions.since = try parseDate(raw, endOfDay: false)
            case "--json":
                outputJSON = true
                index += 1
            case storeOption:
                let raw = try nextValue(for: token)
                storeOverride = URL(fileURLWithPath: raw, isDirectory: true)
            default:
                if token.hasPrefix("-") {
                    throw CLIUsageError(message: "Unknown option '\(token)'.")
                }
                destinations.append(token)
                index += 1
            }
        }

        guard destinations.count == 1, !destinations[0].isEmpty else {
            throw CLIUsageError(message: "export-markdown requires exactly one <destination> folder.")
        }
        return ExportMarkdownArguments(
            destinationURL: URL(fileURLWithPath: destinations[0], isDirectory: true),
            options: exportOptions,
            outputJSON: outputJSON,
            storeOverride: storeOverride
        )
    }

    private static func runExportMarkdown(
        options: [String],
        programName: String,
        capabilities: ProCapabilities,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        output: FileHandle,
        errorOutput: FileHandle
    ) -> Int32 {
        let parsed: ExportMarkdownArguments
        do {
            parsed = try parseExportMarkdownArguments(options)
        } catch {
            writeError("\(error.localizedDescription)\nUsage:\n\(usage(programName: programName))", to: errorOutput)
            return 64
        }

        guard capabilities.markdownExport.isAvailable else {
            writeError("Markdown vault export requires an active Pro license.", to: errorOutput)
            return 1
        }

        guard let itemStore = openReadyStore(
            override: parsed.storeOverride,
            defaultDirectory: storeDirectory,
            errorOutput: errorOutput
        ) else {
            return 1
        }

        do {
            try StoreLocation.prepareExportDirectory(parsed.destinationURL, outside: itemStore.rootDirectory)
            let snapshot = itemStore.snapshot(preparing: false)
            let report = try capabilities.markdownExport.exportVault(
                snapshot: snapshot,
                store: itemStore,
                enrichment: capabilities.enrichment,
                semantic: capabilities.semantic,
                to: parsed.destinationURL,
                options: parsed.options
            )
            if parsed.outputJSON {
                try writeJSONLine(report, to: output)
            } else {
                let summary = "Exported to \(report.destinationDirectory.nativePath): "
                    + "\(report.writtenCount) created, \(report.updatedCount) updated, \(report.skippedCount) unchanged "
                    + "(\(report.mediaClonedCount) cloned, \(report.mediaCopiedCount) copied media).\n"
                try writeText(summary, to: output)
            }
            return 0
        } catch {
            writeError("Markdown export failed: \(error.localizedDescription)", to: errorOutput)
            return 1
        }
    }

    // MARK: - Helpers

    private static func openReadyStore(
        override: URL?,
        defaultDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        errorOutput: FileHandle
    ) -> ItemStore? {
        let location: @Sendable () throws -> (directory: URL, isMissing: Bool)
        if let override {
            location = { HostSettingsStore.explicitStoreLocation(override) }
        } else {
            location = defaultDirectory
        }
        return openReadyStore(from: location, errorOutput: errorOutput)
    }

    private static func openReadyStore(
        from location: @Sendable () throws -> (directory: URL, isMissing: Bool),
        errorOutput: FileHandle
    ) -> ItemStore? {
        let resolved: (directory: URL, isMissing: Bool)
        do {
            resolved = try location()
        } catch {
            writeError("The store location could not be read: \(error.localizedDescription)", to: errorOutput)
            return nil
        }
        let itemStore = ItemStore(rootDirectory: resolved.directory)
        if resolved.isMissing {
            writeError("The folder the items are kept in, \(itemStore.rootDirectory.nativePath), is not there.", to: errorOutput)
            return nil
        }
        if itemStore.isBeingMoved() {
            writeError(ItemStore.StoreError.beingMoved.errorDescription ?? "The items are being moved.", to: errorOutput)
            return nil
        }
        return itemStore
    }

    private static func resolveReaction(_ spec: String, in reactions: [Reaction]) -> Reaction? {
        let composed = PortableFileName.composed(spec)
        if let exact = reactions.first(where: { $0.id == ReactionID(composed) }) {
            return exact
        }
        let folded = SearchTextFolding.fold(composed)
        return reactions.first {
            SearchTextFolding.fold($0.id.rawValue) == folded
                || SearchTextFolding.fold($0.title) == folded
        }
    }

    private static func resolveItem(_ spec: String, in snapshot: StoreSnapshot, store: ItemStore) -> Item? {
        let directID = ItemID(spec)
        let composedID = ItemID(PortableFileName.composed(spec))
        if let match = snapshot.items.first(where: { $0.id == directID || $0.id == composedID }) {
            return match
        }
        if let uuid = UUID(uuidString: spec) {
            return snapshot.items.first { store.itemUUID(of: $0) == uuid }
        }
        return nil
    }

    private static func parseDate(_ text: String, endOfDay: Bool) throws -> Date {
        if let day = CalendarDay(text) {
            let named = endOfDay ? day.adding(days: 1) : day
            if let start = Calendar.current.date(from: DateComponents(year: named.year, month: named.month, day: named.day)) {
                return start
            }
        }
        for style in [Date.ISO8601FormatStyle(includingFractionalSeconds: true), Date.ISO8601FormatStyle()] {
            if let date = try? style.parse(text) {
                return date
            }
        }
        throw CLIUsageError(message: "'\(text)' is neither a day written YYYY-MM-DD nor an ISO 8601 timestamp.")
    }

    private static func preferredSnippet(for match: QueryMatch) -> String? {
        for field in [MatchField.textBody, .ocr, .transcript, .product, .linkText, .title, .pageTitle] {
            if let snippet = match.snippets[field] { return snippet }
        }
        return nil
    }

    private static func renderSearchHitMarkdown(
        item: Item,
        reaction: Reaction,
        description: ItemDescription,
        snippet: String?,
        score: Double?
    ) -> String {
        let title = item.provenance.title
            ?? item.provenance.pageTitle
            ?? item.site
            ?? (item.id.rawValue as NSString).lastPathComponent
        let target = description.url ?? description.sourceURL ?? description.file ?? item.id.rawValue
        var metadata = ["`\(reaction.title)`", "`\(description.kind)`", "`\(String(description.captureDate.prefix(10)))`"]
        if let score {
            metadata.append(String(format: "score `%.3f`", score))
        }
        var lines = ["- **\(title)** (\(metadata.joined(separator: ", "))) — \(target)"]
        if let file = description.file, file != target {
            lines.append("  - File: `\(file)`")
        }
        if let snippet, !snippet.isEmpty {
            lines.append("  - Match: \(snippet)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func renderRelatedHitMarkdown(
        item: Item,
        reaction: Reaction,
        description: ItemDescription,
        score: Double,
        reason: RelatedItemReason
    ) -> String {
        let title = item.provenance.title
            ?? item.provenance.pageTitle
            ?? item.site
            ?? (item.id.rawValue as NSString).lastPathComponent
        let target = description.url ?? description.sourceURL ?? description.file ?? item.id.rawValue
        return "- **\(title)** (`\(reaction.title)`, `\(description.kind)`, `\(reason.rawValue)`, score `\(String(format: "%.3f", score))`) — \(target)\n"
    }

    private static func writeJSONLine<Value: Encodable>(_ value: Value, to output: FileHandle) throws {
        var line = try jsonEncoder.encode(value)
        line.append(0x0A)
        try output.write(contentsOf: line)
    }

    private static func writeText(_ text: String, to output: FileHandle) throws {
        try output.write(contentsOf: Data(text.utf8))
    }

    static func description(of report: StorageSharingReport, in store: ItemStore) -> String {
        let place = store.rootDirectory.nativePath
        guard report.isSupported else {
            return "The files in \(place) are on a file system, or in a cloud folder, where files cannot share storage."
        }
        func files(_ count: Int) -> String { "\(count) \(count == 1 ? "file" : "files")" }
        var sentences = [
            "\(files(report.sharedFileCount)) in \(place) now share the storage of a file holding the same bytes: "
                + "\(report.sharedByteCount) bytes are no longer kept twice.",
        ]
        if report.alreadySharedFileCount > 0 {
            sentences.append("\(files(report.alreadySharedFileCount)) shared storage already.")
        }
        return sentences.joined(separator: " ")
    }

    final class StoreCache: @unchecked Sendable {
        private let lock = NSLock()
        private var current: ItemStore?
        private let open: @Sendable (URL) -> ItemStore

        init(open: @escaping @Sendable (URL) -> ItemStore = { ItemStore(rootDirectory: $0) }) {
            self.open = open
        }

        func store(at directory: URL) -> ItemStore {
            lock.withLock {
                if let current, current.rootDirectory == directory { return current }
                let store = open(directory)
                current = store
                return store
            }
        }
    }

    static func writeError(_ message: String, to errorOutput: FileHandle = .standardError) {
        try? errorOutput.write(contentsOf: Data("\(message)\n".utf8))
    }
}
