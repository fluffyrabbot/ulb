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
/// - `search` queries the store by its items' own words and by whatever text and
///   ranking the build's capabilities add, writing JSON Lines or Markdown on standard
///   output.
///
/// A private build adds commands of its own (see `AdditionalStoreCommand`), which are
/// named, given `--store` and described in the usage as these are.
///
/// Each takes `--store <folder>` to work on a store other than the one the application uses.
package enum StoreCommand {
    package static let exportName = "export"
    package static let modelContextServerName = "serve-mcp"
    package static let shareStorageName = "share-storage"
    package static let searchName = "search"
    package static let statusName = "status"
    package static let inspectName = "inspect"
    package static let verifyName = "verify"
    package static let replicateName = "replicate"
    package static let doctorName = "doctor"

    static let names = [
        exportName,
        modelContextServerName,
        shareStorageName,
        searchName,
        statusName,
        inspectName,
        verifyName,
        replicateName,
        doctorName,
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
        "--pack",
        "--port",
    ]

    private static let jsonEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    package static func usage(
        programName: String = "like-button-host",
        additionalCommands: [AdditionalStoreCommand] = []
    ) -> String {
        let own = """
          \(programName) export [--manifest [<file>]] [--primary-only] [--incomplete] [--link-only] [--site <host>] [--store <folder>]
            Writes saved items as JSON Lines on standard output (optionally filtered by
            --incomplete, --link-only, or canonical --site <host> aliases), or with --manifest
            generates a versioned streaming raw-SHA-256 verification manifest (to <file>
            or standard output). Exits 2 if any folder or root was incomplete.
          \(programName) verify <manifest-file> [--json] [--store <folder>]
            Streams raw SHA-256 verification against a manifest. Exits 0 (Verified),
            1 (Changed/corrupt/missing/unexpected), 2 (Incomplete/offline/evicted), or
            3 (Invalid/malformed manifest).
          \(programName) replicate [--verify | --repair] [--dry-run] [--include-existing] [--json] [--store <folder>]
            Reconciles interrupted transfers and runs 6-state raw-SHA-256 verified replica
            delivery to configured external replica targets while retaining primary copies.
            Use --verify for live primary-vs-replica SHA-256 drift verification or --repair
            for guided non-destructive repair (never overwrites existing or modified files).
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
          \(programName) status [--json] [--store <folder>]
            Reports store path, StoreID, reaction counts (explicitly flagging unreadable folders),
            local vs. cloud-evicted counts, incomplete saves, pending media jobs, and provenance health.
          \(programName) inspect [--json] [--store <folder>]
            Reports full three-class storage custody (canonical folders, durable configuration,
            rebuildable caches), per-site preservation contracts, and folder-level health.
          \(programName) doctor [--json] [--store <folder>]
            Runs privacy-safe local self-diagnostics across archive folders, mounted libraries,
            live replica drift, pending media retries, site watchers, and image provenance.
            Exits 0 (ok), 1 (warnings), or 2 (errors).
        """
        return ([own] + additionalCommands.map { $0.usage(programName) }).joined(separator: "\n")
    }

    /// Whether the arguments name one of these commands or one of the added ones.
    package static func isNamed(in arguments: [String], additionalCommands: [AdditionalStoreCommand] = []) -> Bool {
        guard let name = arguments.dropFirst().first else { return false }
        return names.contains(name) || additionalCommands.contains { $0.name == name }
    }

    /// Returns the explicit `--store <folder>` directory when `arguments` name a store command with one.
    package static func explicitStoreDirectory(
        in arguments: [String],
        additionalCommands: [AdditionalStoreCommand] = []
    ) -> URL? {
        let words = Array(arguments.dropFirst())
        guard let name = words.first else { return nil }
        let valueTaking: Set<String>
        if names.contains(name) {
            valueTaking = valueTakingOptions
        } else if let added = additionalCommands.first(where: { $0.name == name }) {
            valueTaking = added.valueTakingOptions.union([storeOption])
        } else {
            return nil
        }
        let options = Array(words.dropFirst())
        var index = 0
        var resolved: URL?
        while index < options.count {
            let token = options[index]
            if token == "--" { break }
            if token == storeOption {
                guard index + 1 < options.count, !options[index + 1].isEmpty else { return nil }
                // Reject duplicate --store overrides consistently with command parsers.
                guard resolved == nil else { return nil }
                resolved = URL(fileURLWithPath: options[index + 1], isDirectory: true)
                index += 2
                continue
            }
            if valueTaking.contains(token) {
                index += 2
            } else {
                index += 1
            }
        }
        return resolved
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
        additionalCommands: [AdditionalStoreCommand] = [],
        rootBindingStore: RootBindingStore? = nil,
        replicaJournal: ReplicaJournalStore? = nil,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool)
    ) -> Int32 {
        run(
            arguments: arguments,
            programName: programName,
            version: version,
            capabilities: capabilities,
            additionalCommands: additionalCommands,
            rootBindingStore: rootBindingStore,
            replicaJournal: replicaJournal,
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
        additionalCommands: [AdditionalStoreCommand] = [],
        rootBindingStore: RootBindingStore? = nil,
        replicaJournal: ReplicaJournalStore? = nil,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        input: FileHandle,
        output: FileHandle,
        errorOutput: FileHandle = .standardError
    ) -> Int32 {
        let words = Array(arguments.dropFirst())
        guard let name = words.first else { return 64 }
        let options = Array(words.dropFirst())
        let usage = usage(programName: programName, additionalCommands: additionalCommands)

        switch name {
        case exportName:
            return runExport(
                options: options,
                usage: usage,
                capabilities: capabilities,
                rootBindingStore: rootBindingStore,
                storeDirectory: storeDirectory,
                output: output,
                errorOutput: errorOutput
            )
        case shareStorageName:
            return runShareStorage(
                options: options,
                usage: usage,
                rootBindingStore: rootBindingStore,
                storeDirectory: storeDirectory,
                errorOutput: errorOutput
            )
        case verifyName:
            return runVerify(
                options: options,
                usage: usage,
                rootBindingStore: rootBindingStore,
                storeDirectory: storeDirectory,
                input: input,
                output: output,
                errorOutput: errorOutput
            )
        case replicateName:
            return runReplicate(
                options: options,
                usage: usage,
                rootBindingStore: rootBindingStore,
                replicaJournal: replicaJournal,
                storeDirectory: storeDirectory,
                output: output,
                errorOutput: errorOutput
            )
        case modelContextServerName:
            return runModelContextServer(
                options: options,
                usage: usage,
                version: version,
                capabilities: capabilities,
                rootBindingStore: rootBindingStore,
                storeDirectory: storeDirectory,
                input: input,
                output: output,
                errorOutput: errorOutput
            )
        case searchName:
            return runSearch(
                options: options,
                usage: usage,
                capabilities: capabilities,
                rootBindingStore: rootBindingStore,
                storeDirectory: storeDirectory,
                output: output,
                errorOutput: errorOutput
            )
        case statusName:
            return runCustodyCommand(
                detailed: false,
                options: options,
                usage: usage,
                rootBindingStore: rootBindingStore,
                storeDirectory: storeDirectory,
                output: output,
                errorOutput: errorOutput
            )
        case inspectName:
            return runCustodyCommand(
                detailed: true,
                options: options,
                usage: usage,
                rootBindingStore: rootBindingStore,
                storeDirectory: storeDirectory,
                output: output,
                errorOutput: errorOutput
            )
        case doctorName:
            return runDoctorCommand(
                options: options,
                usage: usage,
                rootBindingStore: rootBindingStore,
                replicaJournal: replicaJournal,
                storeDirectory: storeDirectory,
                output: output,
                errorOutput: errorOutput
            )
        default:
            guard let added = additionalCommands.first(where: { $0.name == name }) else { return 64 }
            return added.run(
                AdditionalStoreCommand.Invocation(
                    options: options,
                    programName: programName,
                    output: output,
                    errorOutput: errorOutput,
                    usage: usage,
                    defaultStoreDirectory: storeDirectory
                )
            )
        }
    }

    private static func runExport(
        options: [String],
        usage: String,
        capabilities: ProCapabilities,
        rootBindingStore: RootBindingStore?,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        output: FileHandle,
        errorOutput: FileHandle
    ) -> Int32 {
        var explicitStore: URL?
        var manifestMode = false
        var manifestOutputPath: String?
        var includeMountedRoots = true
        var incompleteOnly = false
        var linkOnly = false
        var siteFilter: String?
        var index = 0
        while index < options.count {
            let token = options[index]
            if token == storeOption {
                guard index + 1 < options.count, !options[index + 1].isEmpty, explicitStore == nil else {
                    writeError("Usage:\n\(usage)", to: errorOutput)
                    return 64
                }
                explicitStore = URL(fileURLWithPath: options[index + 1], isDirectory: true)
                index += 2
            } else if token == "--manifest" {
                manifestMode = true
                if index + 1 < options.count, !options[index + 1].hasPrefix("-") || options[index + 1] == "-" {
                    manifestOutputPath = options[index + 1]
                    index += 2
                } else {
                    index += 1
                }
            } else if token == "--primary-only" {
                includeMountedRoots = false
                index += 1
            } else if token == "--include-mounted" {
                includeMountedRoots = true
                index += 1
            } else if token == "--incomplete" {
                incompleteOnly = true
                index += 1
            } else if token == "--link-only" {
                linkOnly = true
                index += 1
            } else if token == "--site" {
                guard index + 1 < options.count, !options[index + 1].isEmpty else {
                    writeError("Usage:\n\(usage)", to: errorOutput)
                    return 64
                }
                siteFilter = options[index + 1]
                index += 2
            } else {
                writeError("Usage:\n\(usage)", to: errorOutput)
                return 64
            }
        }
        if manifestMode && (incompleteOnly || linkOnly || siteFilter != nil) {
            writeError("Export filters (--incomplete, --link-only, --site) cannot be combined with --manifest.", to: errorOutput)
            return 64
        }
        let location: @Sendable () throws -> (directory: URL, isMissing: Bool)
        if let dir = explicitStore {
            location = { HostSettingsStore.explicitStoreLocation(dir) }
        } else {
            location = storeDirectory
        }
        guard let itemStore = openReadyStore(from: location, rootBindingStore: rootBindingStore, errorOutput: errorOutput) else {
            return 1
        }

        if manifestMode {
            let manifest = ArchiveVerifier.generateManifest(
                for: itemStore,
                includeMountedRoots: includeMountedRoots
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            do {
                var data = try encoder.encode(manifest)
                data.append(0x0A)
                if let manifestOutputPath, manifestOutputPath != "-" {
                    let target = URL(fileURLWithPath: manifestOutputPath, isDirectory: false)
                    let targetDir = target.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
                    let overlapsStoreLibrary = itemStore.mountedBindings().contains {
                        StoreLocation.directoriesOverlap(targetDir, $0.rootDirectory)
                    }
                    let defaultBindings = rootBindingStore ?? RootBindingStore.defaultStore()
                    let overlapsRegisteredLibrary = FileManager.default.fileExists(atPath: defaultBindings.file.nativePath)
                        && defaultBindings.overlapsReadOnlyLibrary(target)
                    if overlapsStoreLibrary || overlapsRegisteredLibrary {
                        writeError(
                            "Refused to write checksum manifest into read-only mounted library '\(target.nativePath)'.",
                            to: errorOutput
                        )
                        return 1
                    }
                    try VerifiedPath.write(data, to: target)
                    writeError(
                        "Wrote checksum manifest (\(manifest.entries.count) entries, \(manifest.excluded.count) excluded) to \(target.nativePath).",
                        to: errorOutput
                    )
                } else {
                    try output.write(contentsOf: data)
                    writeError(
                        "Generated checksum manifest (\(manifest.entries.count) entries, \(manifest.excluded.count) excluded).",
                        to: errorOutput
                    )
                }
                return manifest.isComplete ? 0 : 2
            } catch {
                writeError("The checksum manifest could not be written: \(error.localizedDescription)", to: errorOutput)
                return 1
            }
        }

        var pendingItemIDs: Set<ItemID> = []
        if incompleteOnly, let pendingQueue = PendingMediaQueue.defaultQueue(for: itemStore.rootDirectory) {
            let storePath = NativeMessagingHost.storePath(of: itemStore.rootDirectory)
            pendingItemIDs = Set(
                pendingQueue.jobs()
                    .filter { $0.storePath == storePath }
                    .map(\.placeholderItemIdentifier)
            )
        }
        let filter = ItemExport.Filter(
            incompleteOnly: incompleteOnly,
            linkOnly: linkOnly,
            site: siteFilter,
            pendingItemIDs: pendingItemIDs,
            includeMountedRoots: includeMountedRoots
        )

        do {
            let report = try ItemExport.writeDetailed(
                itemStore,
                to: output,
                enrichment: capabilities.enrichment,
                filter: filter
            )
            writeError(
                "Exported \(report.exportedCount) \(report.exportedCount == 1 ? "item" : "items") from \(itemStore.rootDirectory.nativePath).",
                to: errorOutput
            )
            guard report.isComplete else {
                var issues: [String] = []
                if report.skippedCount > 0 {
                    issues.append("\(report.skippedCount) skipped")
                }
                if !report.unreadableFolders.isEmpty {
                    issues.append("\(report.unreadableFolders.count) unreadable folder(s)")
                }
                if !report.incompleteRoots.isEmpty {
                    issues.append("\(report.incompleteRoots.count) incomplete root(s)")
                }
                if report.ambiguousItemCount > 0 {
                    issues.append("\(report.ambiguousItemCount) colliding filename(s)")
                }
                writeError("Export was incomplete: \(issues.joined(separator: ", ")).", to: errorOutput)
                return 2
            }
            return 0
        } catch {
            writeError("The items could not be exported: \(error.localizedDescription)", to: errorOutput)
            return 1
        }
    }

    private static func runVerify(
        options: [String],
        usage: String,
        rootBindingStore: RootBindingStore?,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        input: FileHandle,
        output: FileHandle,
        errorOutput: FileHandle
    ) -> Int32 {
        var explicitStore: URL?
        var manifestPath: String?
        var asJSON = false
        var index = 0
        while index < options.count {
            let token = options[index]
            if token == storeOption {
                guard index + 1 < options.count, !options[index + 1].isEmpty, explicitStore == nil else {
                    writeError("Usage:\n\(usage)", to: errorOutput)
                    return 64
                }
                explicitStore = URL(fileURLWithPath: options[index + 1], isDirectory: true)
                index += 2
            } else if token == "--json" {
                asJSON = true
                index += 1
            } else if manifestPath == nil, (!token.hasPrefix("-") || token == "-") {
                manifestPath = token
                index += 1
            } else {
                writeError("Usage:\n\(usage)", to: errorOutput)
                return 64
            }
        }
        guard let manifestPath else {
            writeError("Usage:\n\(usage)", to: errorOutput)
            return 64
        }
        let location: @Sendable () throws -> (directory: URL, isMissing: Bool)
        if let dir = explicitStore {
            location = { HostSettingsStore.explicitStoreLocation(dir) }
        } else {
            location = storeDirectory
        }
        guard let itemStore = openReadyStore(from: location, rootBindingStore: rootBindingStore, errorOutput: errorOutput) else {
            return 1
        }

        let manifestData: Data
        do {
            if manifestPath == "-" {
                manifestData = input.readDataToEndOfFile()
            } else {
                let url = URL(fileURLWithPath: manifestPath, isDirectory: false)
                manifestData = try VerifiedPath.localData(url, limit: 64 * 1024 * 1024)
            }
        } catch {
            writeError("Could not read manifest '\(manifestPath)': \(error.localizedDescription)", to: errorOutput)
            return ArchiveVerificationStatus.invalid.exitCode
        }

        let report = ArchiveVerifier.verify(manifestData: manifestData, against: itemStore)
        do {
            if asJSON {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                var data = try encoder.encode(report)
                data.append(0x0A)
                try output.write(contentsOf: data)
            } else {
                var lines = [
                    "Verification status: \(report.status.rawValue.uppercased())",
                    "Verified entries: \(report.verifiedEntryCount) of \(report.totalManifestEntryCount)",
                ]
                if report.changedCount > 0 { lines.append("Changed/corrupt findings: \(report.changedCount)") }
                if report.incompleteCount > 0 { lines.append("Incomplete/unverifiable findings: \(report.incompleteCount)") }
                if report.invalidCount > 0 { lines.append("Invalid manifest findings: \(report.invalidCount)") }
                for finding in report.findings.prefix(50) {
                    let target = finding.itemID?.rawValue ?? finding.rootID ?? "manifest"
                    lines.append("  [\(finding.severity.rawValue)/\(finding.kind.rawValue)] \(target): \(finding.detail)")
                }
                if report.findings.count > 50 {
                    lines.append("  … and \(report.findings.count - 50) more finding(s)")
                }
                try output.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
            }
        } catch {
            writeError("Could not write verification report: \(error.localizedDescription)", to: errorOutput)
            return 1
        }
        return report.status.exitCode
    }

    private static func runReplicate(
        options: [String],
        usage: String,
        rootBindingStore: RootBindingStore?,
        replicaJournal: ReplicaJournalStore?,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        output: FileHandle,
        errorOutput: FileHandle
    ) -> Int32 {
        var explicitStore: URL?
        var dryRun = false
        var includeExisting = false
        var verifyMode = false
        var repairMode = false
        var asJSON = false
        var index = 0
        while index < options.count {
            let token = options[index]
            if token == storeOption {
                guard index + 1 < options.count, !options[index + 1].isEmpty, explicitStore == nil else {
                    writeError("Usage:\n\(usage)", to: errorOutput)
                    return 64
                }
                explicitStore = URL(fileURLWithPath: options[index + 1], isDirectory: true)
                index += 2
            } else if token == "--dry-run" {
                dryRun = true
                index += 1
            } else if token == "--include-existing" {
                includeExisting = true
                index += 1
            } else if token == "--verify" {
                verifyMode = true
                index += 1
            } else if token == "--repair" {
                repairMode = true
                index += 1
            } else if token == "--json" {
                asJSON = true
                index += 1
            } else {
                writeError("Usage:\n\(usage)", to: errorOutput)
                return 64
            }
        }
        if verifyMode && repairMode {
            writeError("Specify either --verify or --repair, not both.\nUsage:\n\(usage)", to: errorOutput)
            return 64
        }
        if verifyMode && dryRun {
            writeError("--verify is already read-only and cannot be combined with --dry-run.\nUsage:\n\(usage)", to: errorOutput)
            return 64
        }
        let location: @Sendable () throws -> (directory: URL, isMissing: Bool)
        if let dir = explicitStore {
            location = { HostSettingsStore.explicitStoreLocation(dir) }
        } else {
            location = storeDirectory
        }
        guard let itemStore = openReadyStore(from: location, rootBindingStore: rootBindingStore, errorOutput: errorOutput) else {
            return 1
        }
        let bindingStore = rootBindingStore ?? RootBindingStore.defaultStore()
        let journal = replicaJournal ?? ReplicaJournalStore.defaultStore()
        let replicas = bindingStore.replicas(for: itemStore.identity)
        let pendingQueue = PendingMediaQueue.defaultQueue(for: itemStore.rootDirectory)
        let storePath = NativeMessagingHost.storePath(of: itemStore.rootDirectory)
        let pendingIDs = Set((pendingQueue?.jobs() ?? []).filter { $0.storePath == storePath }.map(\.placeholderItemIdentifier))

        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

            if verifyMode {
                let driftReports = replicas.map { binding in
                    ReplicaDeliveryEngine.verifyDrift(
                        for: itemStore,
                        binding: binding,
                        journal: journal,
                        pendingItemIDs: pendingIDs,
                        includePreActivationItems: includeExisting
                    )
                }
                if asJSON {
                    var data = try encoder.encode(driftReports)
                    data.append(0x0A)
                    try output.write(contentsOf: data)
                } else if driftReports.isEmpty {
                    try output.write(contentsOf: Data("No replica destinations configured for this archive.\n".utf8))
                } else {
                    let lines = driftReports.map { report -> String in
                        if !report.isDestinationReachable || report.volumeMismatch {
                            let reason = report.errorMessage ?? (report.volumeMismatch ? "volume replaced" : "offline")
                            return "Replica \(report.bindingID.rawValue) (\(report.destinationDirectoryPath)): OFFLINE (\(reason))"
                        }
                        let state = report.isHealthy ? "VERIFIED" : "DRIFT"
                        var parts = [
                            "\(report.verifiedCount) verified",
                            "\(report.missingCount) missing",
                            "\(report.changedCount) changed",
                            "\(report.pendingCount) pending",
                        ]
                        if report.datalessCount > 0 {
                            parts.append("\(report.datalessCount) cloud-evicted skipped")
                        }
                        if report.activeTransactionCount > 0 {
                            parts.append("\(report.activeTransactionCount) interrupted")
                        }
                        return "Replica \(report.bindingID.rawValue) (\(report.destinationDirectoryPath)): \(state) — \(parts.joined(separator: ", "))."
                    }
                    try output.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
                }
                return driftReports.allSatisfy(\.isHealthy) ? 0 : 1
            }

            if repairMode {
                let repairReports = replicas.map { binding in
                    ReplicaDeliveryEngine.repair(
                        for: itemStore,
                        binding: binding,
                        journal: journal,
                        pendingItemIDs: pendingIDs,
                        includePreActivationItems: includeExisting,
                        dryRun: dryRun
                    )
                }
                if asJSON {
                    var data = try encoder.encode(repairReports)
                    data.append(0x0A)
                    try output.write(contentsOf: data)
                } else if repairReports.isEmpty {
                    try output.write(contentsOf: Data("No replica destinations configured for this archive.\n".utf8))
                } else {
                    let prefix = dryRun ? "Planned repair" : "Repaired"
                    let lines = repairReports.map { rep -> String in
                        var line = "Replica \(rep.bindingID.rawValue) (\(rep.destinationDirectoryPath)): \(prefix) \(rep.totalRepairedCount) (\(rep.repairedMissingCount) missing, \(rep.repairedChangedCount) changed, \(rep.repairedCompanionCount) companion, \(rep.deliveredPendingCount) pending, \(rep.reconciledInterruptedCount) interrupted), \(rep.failedCount) failed."
                        if !rep.preservedDriftedFiles.isEmpty {
                            line += " Preserved drifted files untouched: \(rep.preservedDriftedFiles.joined(separator: ", "))."
                        }
                        return line
                    }
                    try output.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
                }
                return repairReports.allSatisfy(\.isHealthy) ? 0 : 1
            }

            if dryRun {
                let plans = replicas.map { binding in
                    ReplicaDeliveryEngine.planDelivery(
                        for: itemStore,
                        binding: binding,
                        journal: journal,
                        pendingItemIDs: pendingIDs,
                        includePreActivationItems: includeExisting
                    )
                }
                if asJSON {
                    var data = try encoder.encode(plans)
                    data.append(0x0A)
                    try output.write(contentsOf: data)
                } else if plans.isEmpty {
                    try output.write(contentsOf: Data("No replica destinations configured for this archive.\n".utf8))
                } else {
                    let lines = plans.map { plan in
                        "Replica \(plan.bindingID.rawValue) (\(plan.destinationDirectoryPath)): \(plan.eligibleItemIDs.count) eligible (\(plan.totalBytes) bytes), \(plan.skippedAlreadyReplicatedCount) already replicated, \(plan.skippedPreActivationCount) pre-activation, \(plan.skippedDatalessCount) cloud-evicted, \(plan.skippedIncompleteCount) incomplete."
                    }
                    try output.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
                }
                return 0
            }

            let reports = replicas.map { binding in
                ReplicaDeliveryEngine.deliver(
                    for: itemStore,
                    binding: binding,
                    journal: journal,
                    pendingItemIDs: pendingIDs,
                    includePreActivationItems: includeExisting
                )
            }
            if asJSON {
                var data = try encoder.encode(reports)
                data.append(0x0A)
                try output.write(contentsOf: data)
            } else if reports.isEmpty {
                try output.write(contentsOf: Data("No replica destinations configured for this archive.\n".utf8))
            } else {
                let lines = reports.map { rep in
                    "Replica \(rep.bindingID.rawValue): \(rep.replicatedCount) replicated, \(rep.alreadyReplicatedCount) already present, \(rep.reconciledInterruptedCount) recovered, \(rep.skippedCount) skipped, \(rep.failedCount) failed."
                }
                try output.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
            }
            return reports.allSatisfy(\.isHealthy) ? 0 : 1
        } catch {
            writeError("Replica delivery failed: \(error.localizedDescription)", to: errorOutput)
            return 1
        }
    }

    // MARK: - Share Storage Command

    private static func runShareStorage(
        options: [String],
        usage: String,
        rootBindingStore: RootBindingStore?,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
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
            writeError("Usage:\n\(usage)", to: errorOutput)
            return 64
        }
        guard let itemStore = openReadyStore(from: location, rootBindingStore: rootBindingStore, errorOutput: errorOutput) else {
            return 1
        }
        do {
            let report = try itemStore.shareStorageOfDuplicates()
            writeError(description(of: report, in: itemStore), to: errorOutput)
            return report.isSupported ? 0 : 1
        } catch {
            writeError("The files could not be made to share storage: \(error.localizedDescription)", to: errorOutput)
            return 1
        }
    }

    private static func runModelContextServer(
        options: [String],
        usage: String,
        version: String,
        capabilities: ProCapabilities,
        rootBindingStore: RootBindingStore?,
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
                    writeError("--pack requires a Context Pack name.\nUsage:\n\(usage)", to: errorOutput)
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
                    writeError("--port requires an unprivileged TCP port (1024-65535).\nUsage:\n\(usage)", to: errorOutput)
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
                writeError("Usage:\n\(usage)", to: errorOutput)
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
            ItemStore(rootDirectory: directory, rootBindingStore: rootBindingStore)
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

        var boundPackID: UUID?
        var boundPackStoreID: StoreID?
        var boundPackDisplayName: String?
        if let packName {
            guard capabilities.contextPacks.isAvailable else {
                writeError("Scoped MCP Context Packs require an active Pro v2 license.", to: errorOutput)
                return 1
            }
            guard let pack = capabilities.contextPacks.contextPack(named: packName) else {
                writeError("No MCP Context Pack is named '\(packName)'.", to: errorOutput)
                return 1
            }
            if let directory = try? location().directory, !pack.isForStore(cache.store(at: directory).identity) {
                writeError(
                    "The Context Pack '\(pack.name)' was made for another store than the one at \(directory.nativePath).",
                    to: errorOutput
                )
                return 1
            }
            boundPackID = pack.id
            boundPackStoreID = pack.storeID
            boundPackDisplayName = pack.name
        }

        return ModelContextServer(
            resolveStore: resolveStore,
            version: version,
            capabilities: capabilities,
            boundPackID: boundPackID,
            boundPackStoreID: boundPackStoreID,
            boundPackDisplayName: boundPackDisplayName,
            transportLabel: "stdio"
        ).run(input: input, output: output, errorOutput: errorOutput)
    }

    // MARK: - Search Command

    private enum OutputFormat {
        case jsonl
        case markdown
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
                throw StoreCommandUsageError(message: "\(flag) requires a value.")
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
                    throw StoreCommandUsageError(message: "Unknown kind '\(raw)'; expected one of: \(valid).")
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
                    throw StoreCommandUsageError(message: "Invalid price '\(raw)' for --max-price.")
                }
                parsed.maximumPriceAmount = amount
            case "--snapshots":
                parsed.offlineSnapshotsOnly = true
                index += 1
            case "--color":
                let raw = try nextValue(for: token)
                guard let normalized = ColorSwatch.normalizeHex(raw) else {
                    throw StoreCommandUsageError(message: "Invalid hex color '\(raw)' for --color; expected #RRGGBB.")
                }
                parsed.visualFilter.targetColorHex = normalized
            case "--scene":
                let raw = try nextValue(for: token).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty else {
                    throw StoreCommandUsageError(message: "--scene requires a non-empty label.")
                }
                parsed.visualFilter.sceneLabel = raw
            case "--aspect":
                let raw = try nextValue(for: token)
                guard let aspect = AspectRatioCategory(rawValue: raw.lowercased()) else {
                    let valid = AspectRatioCategory.allCases.map(\.rawValue).joined(separator: ", ")
                    throw StoreCommandUsageError(message: "Unknown aspect '\(raw)'; expected one of: \(valid).")
                }
                parsed.visualFilter.aspectRatio = aspect
            case "--min-width":
                let raw = try nextValue(for: token)
                guard let width = Int(raw), width > 0 else {
                    throw StoreCommandUsageError(message: "--min-width must be a positive whole number of pixels.")
                }
                parsed.visualFilter.minimumPixelWidth = width
            case "--min-height":
                let raw = try nextValue(for: token)
                guard let height = Int(raw), height > 0 else {
                    throw StoreCommandUsageError(message: "--min-height must be a positive whole number of pixels.")
                }
                parsed.visualFilter.minimumPixelHeight = height
            case "--entity-kind":
                let raw = try nextValue(for: token)
                guard let entityKind = EntityKind(rawValue: raw.lowercased()) else {
                    let valid = EntityKind.allCases.map(\.rawValue).joined(separator: ", ")
                    throw StoreCommandUsageError(message: "Unknown entity kind '\(raw)'; expected one of: \(valid).")
                }
                parsed.entityFilter.kind = entityKind
            case "--entity":
                let raw = try nextValue(for: token).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty else {
                    throw StoreCommandUsageError(message: "--entity requires a non-empty value.")
                }
                parsed.entityFilter.value = raw
            case "--limit":
                let raw = try nextValue(for: token)
                guard let limit = Int(raw), (1...1000).contains(limit) else {
                    throw StoreCommandUsageError(message: "--limit must be a whole number between 1 and 1000.")
                }
                parsed.limit = limit
            case "--jsonl":
                if formatSpecified && parsed.format != .jsonl {
                    throw StoreCommandUsageError(message: "Specify either --jsonl or --markdown, not both.")
                }
                parsed.format = .jsonl
                formatSpecified = true
                index += 1
            case "--markdown":
                if formatSpecified && parsed.format != .markdown {
                    throw StoreCommandUsageError(message: "Specify either --jsonl or --markdown, not both.")
                }
                parsed.format = .markdown
                formatSpecified = true
                index += 1
            case storeOption:
                guard parsed.storeOverride == nil else {
                    throw StoreCommandUsageError(message: "Specify \(storeOption) at most once.")
                }
                let raw = try nextValue(for: token)
                parsed.storeOverride = URL(fileURLWithPath: raw, isDirectory: true)
            default:
                if token.hasPrefix("-") {
                    throw StoreCommandUsageError(message: "Unknown option '\(token)'.")
                }
                parsed.words.append(contentsOf: token.split(whereSeparator: \.isWhitespace).map(String.init))
                index += 1
            }
        }

        if parsed.semantic && parsed.words.isEmpty {
            throw StoreCommandUsageError(message: "--semantic requires a search query.")
        }
        return parsed
    }

    private static func runSearch(
        options: [String],
        usage: String,
        capabilities: ProCapabilities,
        rootBindingStore: RootBindingStore?,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        output: FileHandle,
        errorOutput: FileHandle
    ) -> Int32 {
        let parsed: SearchArguments
        do {
            parsed = try parseSearchArguments(options)
        } catch {
            writeError("\(error.localizedDescription)\nUsage:\n\(usage)", to: errorOutput)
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
            rootBindingStore: rootBindingStore,
            errorOutput: errorOutput
        ) else {
            return 1
        }

        let snapshot = itemStore.snapshot()
        let incompleteRoots = snapshot.rootCoverages.filter { !$0.isComplete }
        if !snapshot.unreadableFolders.isEmpty || !incompleteRoots.isEmpty {
            var warnings: [String] = []
            if !snapshot.unreadableFolders.isEmpty {
                let names = snapshot.unreadableFolders.keys.sorted().joined(separator: ", ")
                warnings.append("unreadable folders: \(names)")
            }
            if !incompleteRoots.isEmpty {
                let details = incompleteRoots.map { root -> String in
                    let label = root.bindingID?.rawValue ?? "primary"
                    return "\(label) (\(root.status.rawValue))"
                }.joined(separator: ", ")
                warnings.append("incomplete external roots: \(details)")
            }
            writeError("Warning: search results may be incomplete (\(warnings.joined(separator: "; "))).", to: errorOutput)
        }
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

    // MARK: - Status & Inspect Commands

    private static let prettyJSONEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private static func runCustodyCommand(
        detailed: Bool,
        options: [String],
        usage: String,
        rootBindingStore: RootBindingStore?,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        output: FileHandle,
        errorOutput: FileHandle
    ) -> Int32 {
        var asJSON = false
        var storeOverride: URL?
        var index = 0
        while index < options.count {
            let token = options[index]
            switch token {
            case "--json":
                asJSON = true
                index += 1
            case storeOption:
                guard index + 1 < options.count, !options[index + 1].isEmpty else {
                    writeError("\(storeOption) requires a folder path.\nUsage:\n\(usage)", to: errorOutput)
                    return 64
                }
                storeOverride = URL(fileURLWithPath: options[index + 1], isDirectory: true)
                index += 2
            default:
                writeError("Usage:\n\(usage)", to: errorOutput)
                return 64
            }
        }

        guard let itemStore = openReadyStore(
            override: storeOverride,
            defaultDirectory: storeDirectory,
            rootBindingStore: rootBindingStore,
            errorOutput: errorOutput
        ) else {
            return 1
        }

        let report = StoreCustodyBuilder.build(store: itemStore, settings: .resolved())
        do {
            if asJSON {
                var data = try prettyJSONEncoder.encode(report)
                data.append(0x0A)
                try output.write(contentsOf: data)
            } else {
                try writeText(renderCustodyText(report, detailed: detailed), to: output)
            }
            return 0
        } catch {
            writeError("Writing custody report failed: \(error.localizedDescription)", to: errorOutput)
            return 1
        }
    }

    private static func runDoctorCommand(
        options: [String],
        usage: String,
        rootBindingStore: RootBindingStore?,
        replicaJournal: ReplicaJournalStore?,
        storeDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        output: FileHandle,
        errorOutput: FileHandle
    ) -> Int32 {
        var asJSON = false
        var storeOverride: URL?
        var index = 0
        while index < options.count {
            let token = options[index]
            switch token {
            case "--json":
                asJSON = true
                index += 1
            case storeOption:
                guard index + 1 < options.count, !options[index + 1].isEmpty, storeOverride == nil else {
                    writeError("\(storeOption) requires a folder path.\nUsage:\n\(usage)", to: errorOutput)
                    return 64
                }
                storeOverride = URL(fileURLWithPath: options[index + 1], isDirectory: true)
                index += 2
            default:
                writeError("Usage:\n\(usage)", to: errorOutput)
                return 64
            }
        }

        let location: @Sendable () throws -> (directory: URL, isMissing: Bool)
        if let storeOverride {
            location = { HostSettingsStore.explicitStoreLocation(storeOverride) }
        } else {
            location = storeDirectory
        }
        let resolved: (directory: URL, isMissing: Bool)
        do {
            resolved = try location()
        } catch {
            writeError("The store location could not be read: \(error.localizedDescription)", to: errorOutput)
            return 2
        }
        let itemStore = ItemStore(rootDirectory: resolved.directory, rootBindingStore: rootBindingStore)
        let report = StoreDoctor.run(
            store: itemStore,
            settings: .resolved(),
            bindingStore: rootBindingStore,
            replicaJournal: replicaJournal
        )
        do {
            if asJSON {
                var data = try prettyJSONEncoder.encode(report)
                data.append(0x0A)
                try output.write(contentsOf: data)
            } else {
                try writeText(StoreDoctor.renderText(report), to: output)
            }
            return report.exitCode
        } catch {
            writeError("Writing doctor report failed: \(error.localizedDescription)", to: errorOutput)
            return 2
        }
    }

    private static func renderCustodyText(_ report: StoreCustodyReport, detailed: Bool) -> String {
        var lines: [String] = []
        lines.append("Store: \(report.storePath)")
        lines.append("Store ID: \(report.storeIdentity ?? "(unresolved)")")
        lines.append(
            "Items: \(report.totalItems) total (\(report.localItems) local, \(report.datalessItems) cloud-evicted, \(formatBytes(report.totalBytes)))"
        )
        lines.append(
            "Incomplete saves: \(report.incompleteItemCount) (pending media jobs: \(report.pendingMediaJobCount), given up: \(report.givenUpMediaJobCount))"
        )
        lines.append(
            "Image provenance: \(report.provenanceHealthyImages)/\(report.provenanceScannedImages) healthy (\(report.provenanceIssueCount) issues)"
        )

        lines.append("")
        lines.append("Reactions:")
        for reaction in report.reactions {
            let countLabel = reaction.itemCount.map(String.init) ?? "unreadable"
            var detail = "  - \(reaction.title) [\(reaction.id.rawValue)]: \(countLabel)"
            if let reason = reaction.unreadableReason {
                detail += " (unreadable: \(reason))"
            }
            if detailed {
                detail += " -> \(reaction.folderPath)"
            }
            lines.append(detail)
        }

        if !report.unreadableFolders.isEmpty {
            lines.append("")
            lines.append("Unreadable folders:")
            for folder in report.unreadableFolders.keys.sorted() {
                lines.append("  - \(folder): \(report.unreadableFolders[folder] ?? "unreadable")")
            }
        }

        if detailed {
            lines.append("")
            lines.append("Storage & Custody:")
            for custodyClass in [
                StorageCustodyClass.canonicalDurable,
                .durableConfiguration,
                .rebuildableDisposable,
            ] {
                let matching = report.locations.filter { $0.custodyClass == custodyClass }
                guard !matching.isEmpty else { continue }
                lines.append("  [\(custodyClass.title)]")
                for location in matching {
                    let isExternalRoot = location.id.hasPrefix("mounted-library-") || location.id.hasPrefix("replica-")
                    let presence = location.exists
                        ? formatBytes(location.byteCount)
                        : (isExternalRoot ? "unavailable (disconnected)" : "not created yet")
                    lines.append("    - \(location.label): \(location.path) (\(presence))")
                    if let note = location.note {
                        lines.append("      \(note)")
                    }
                }
            }

            lines.append("")
            lines.append("Site Preservation Contracts:")
            for contract in report.siteContracts {
                let recorded = contract.recordedGestures.isEmpty ? "off" : contract.recordedGestures.joined(separator: ", ")
                let health = contract.notFoundSince.map { " [button not found since \($0)]" } ?? ""
                lines.append(
                    "  - \(contract.name): \(contract.tier.title) (cap \(contract.maximumMediaCount), text \(contract.keepsWordsAlongsideMedia ? "kept" : "only if no media"), recording: \(recorded))\(health)"
                )
                lines.append("    \(contract.summary)")
                for gesture in contract.folderPaths.keys.sorted() {
                    if let path = contract.folderPaths[gesture] {
                        lines.append("    \(gesture) -> \(path)")
                    }
                }
            }
        } else {
            let warnings = report.siteContracts.filter { $0.notFoundSince != nil }
            if !warnings.isEmpty {
                lines.append("")
                lines.append("Site Warnings:")
                for warning in warnings {
                    lines.append("  - \(warning.name): reaction button not found since \(warning.notFoundSince ?? "")")
                }
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: - Helpers

    static func openReadyStore(
        override: URL?,
        defaultDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool),
        rootBindingStore: RootBindingStore? = nil,
        errorOutput: FileHandle
    ) -> ItemStore? {
        let location: @Sendable () throws -> (directory: URL, isMissing: Bool)
        if let override {
            location = { HostSettingsStore.explicitStoreLocation(override) }
        } else {
            location = defaultDirectory
        }
        return openReadyStore(from: location, rootBindingStore: rootBindingStore, errorOutput: errorOutput)
    }

    private static func openReadyStore(
        from location: @Sendable () throws -> (directory: URL, isMissing: Bool),
        rootBindingStore: RootBindingStore? = nil,
        errorOutput: FileHandle
    ) -> ItemStore? {
        let resolved: (directory: URL, isMissing: Bool)
        do {
            resolved = try location()
        } catch {
            writeError("The store location could not be read: \(error.localizedDescription)", to: errorOutput)
            return nil
        }
        let itemStore = ItemStore(rootDirectory: resolved.directory, rootBindingStore: rootBindingStore)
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

    static func parseDate(_ text: String, endOfDay: Bool) throws -> Date {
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
        throw StoreCommandUsageError(message: "'\(text)' is neither a day written YYYY-MM-DD nor an ISO 8601 timestamp.")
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

    static func writeJSONLine<Value: Encodable>(_ value: Value, to output: FileHandle) throws {
        var line = try jsonEncoder.encode(value)
        line.append(0x0A)
        try output.write(contentsOf: line)
    }

    static func writeText(_ text: String, to output: FileHandle) throws {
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
