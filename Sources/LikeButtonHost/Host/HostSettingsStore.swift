// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// Unified host-shared settings stored in `settings.json` across macOS, Linux, and Windows.
///
/// Missing files or unknown future enum values fall back to safe defaults on read, while
/// mutations refuse to overwrite corrupt files so bad disk state cannot silently wipe
/// settings.
package struct HostSettings: Codable, Equatable, Sendable {
    package static let currentVersion = 5
    package static let defaultDiscordSaveEmoji = "🔖"

    package var version = Self.currentVersion
    package var storeDirectory: String? = nil
    package var storeDirectoryBookmark: Data? = nil
    package var symbolStyle: SymbolStyle = .emoji
    package var recordsExternalReactions: Bool = true
    package var excludedExternalReactions: [String] = []
    package var countsPostsSeen: Bool = false
    package var captureBar: CaptureBarConfiguration = .default
    package var notesClipboardOrigin: Bool = false
    package var linkIndexingEnabled: Bool = false
    package var autoSaveLinkSnapshots: Bool = false
    package var savedSmartSearches: [SavedSmartSearch] = []
    package var discordSaveEmoji: String = Self.defaultDiscordSaveEmoji
    package var discordIncludeDirectMessages: Bool = false
    package var discordWebhooks: [DiscordWebhookDestination] = []
    package var reactionWebhookBindings: [String: UUID] = [:]

    private var unknownFields: [String: JSONValue] = [:]

    private var unknownCaptureBarFields: [String: JSONValue] = [:]

    private enum CodingKeys: String, CodingKey {
        case version, storeDirectory, storeDirectoryBookmark, symbolStyle, recordsExternalReactions
        case excludedExternalReactions, countsPostsSeen, captureBar, notesClipboardOrigin, linkIndexingEnabled
        case autoSaveLinkSnapshots, savedSmartSearches
        case discordSaveEmoji, discordIncludeDirectMessages
        case discordWebhooks, reactionWebhookBindings
    }

    /// Normalizes a user-supplied Discord trigger emoji to NFC, keeping only the first grapheme
    /// cluster (falling back to `🔖` when blank or excessively long).
    package static func normalizedDiscordSaveEmoji(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard let first = trimmed.first else { return defaultDiscordSaveEmoji }
        let single = String(first)
        return single.utf8.count <= 32 ? single : defaultDiscordSaveEmoji
    }

    package func encode(to encoder: Encoder) throws {
        try unknownFields.encode(to: encoder)
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(version, forKey: .version)
        try fields.encodeIfPresent(storeDirectory, forKey: .storeDirectory)
        try fields.encodeIfPresent(storeDirectoryBookmark, forKey: .storeDirectoryBookmark)
        try fields.encode(symbolStyle, forKey: .symbolStyle)
        try fields.encode(recordsExternalReactions, forKey: .recordsExternalReactions)
        try fields.encode(excludedExternalReactions, forKey: .excludedExternalReactions)
        try fields.encode(countsPostsSeen, forKey: .countsPostsSeen)
        let captureEncoder = fields.superEncoder(forKey: .captureBar)
        try unknownCaptureBarFields.encode(to: captureEncoder)
        try captureBar.encode(to: captureEncoder)
        try fields.encode(notesClipboardOrigin, forKey: .notesClipboardOrigin)
        try fields.encode(linkIndexingEnabled, forKey: .linkIndexingEnabled)
        if autoSaveLinkSnapshots {
            try fields.encode(autoSaveLinkSnapshots, forKey: .autoSaveLinkSnapshots)
        }
        if !savedSmartSearches.isEmpty {
            try fields.encode(savedSmartSearches.map { $0.sanitized() }, forKey: .savedSmartSearches)
        }
        let normalizedEmoji = Self.normalizedDiscordSaveEmoji(discordSaveEmoji)
        if normalizedEmoji != Self.defaultDiscordSaveEmoji {
            try fields.encode(normalizedEmoji, forKey: .discordSaveEmoji)
        }
        if discordIncludeDirectMessages {
            try fields.encode(discordIncludeDirectMessages, forKey: .discordIncludeDirectMessages)
        }
        if !discordWebhooks.isEmpty {
            try fields.encode(discordWebhooks, forKey: .discordWebhooks)
        }
        if !reactionWebhookBindings.isEmpty {
            try fields.encode(reactionWebhookBindings, forKey: .reactionWebhookBindings)
        }
    }

    package init() {}

    package init(from decoder: Decoder) throws {
        let rawFields = try [String: JSONValue](from: decoder)
        unknownFields = rawFields.filter { CodingKeys(rawValue: $0.key) == nil }
        if case .object(let fields)? = rawFields["captureBar"] {
            let known = ["siteScope", "availability", "enabledTargets", "orientation", "modifierBehavior", "hostRules"]
            unknownCaptureBarFields = fields.filter { !known.contains($0.key) }
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedVersion = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        version = max(decodedVersion, Self.currentVersion)
        storeDirectory = try container.decodeIfPresent(String.self, forKey: .storeDirectory)
        storeDirectoryBookmark = try container.decodeIfPresent(Data.self, forKey: .storeDirectoryBookmark)
        // Unknown future styles or capture-bar values fall back to defaults while keeping other settings intact.
        symbolStyle = (try? container.decodeIfPresent(String.self, forKey: .symbolStyle))
            .flatMap(SymbolStyle.init(rawValue:)) ?? .emoji
        recordsExternalReactions = try container.decodeIfPresent(Bool.self, forKey: .recordsExternalReactions) ?? true
        var excluded = try container.decodeIfPresent([String].self, forKey: .excludedExternalReactions) ?? []
        // Upgrading from versions before v5 keeps Discord trigger-emoji watching off until the user opts in explicitly.
        if decodedVersion < 5, recordsExternalReactions, !excluded.contains(ExternalReaction.saveOnDiscord.rawValue) {
            excluded.append(ExternalReaction.saveOnDiscord.rawValue)
        }
        excludedExternalReactions = excluded
        countsPostsSeen = try container.decodeIfPresent(Bool.self, forKey: .countsPostsSeen) ?? false
        captureBar = (try? container.decodeIfPresent(CaptureBarConfiguration.self, forKey: .captureBar)) ?? .default
        notesClipboardOrigin = try container.decodeIfPresent(Bool.self, forKey: .notesClipboardOrigin) ?? false
        linkIndexingEnabled = try container.decodeIfPresent(Bool.self, forKey: .linkIndexingEnabled) ?? false
        autoSaveLinkSnapshots = try container.decodeIfPresent(Bool.self, forKey: .autoSaveLinkSnapshots) ?? false
        savedSmartSearches = (try? container.decodeIfPresent([SavedSmartSearch].self, forKey: .savedSmartSearches))?
            .map { $0.sanitized() } ?? []
        let rawEmoji = (try? container.decodeIfPresent(String.self, forKey: .discordSaveEmoji)) ?? Self.defaultDiscordSaveEmoji
        discordSaveEmoji = Self.normalizedDiscordSaveEmoji(rawEmoji)
        discordIncludeDirectMessages = try container.decodeIfPresent(Bool.self, forKey: .discordIncludeDirectMessages) ?? false
        discordWebhooks = (try? container.decodeIfPresent([DiscordWebhookDestination].self, forKey: .discordWebhooks)) ?? []
        reactionWebhookBindings = (try? container.decodeIfPresent([String: UUID].self, forKey: .reactionWebhookBindings)) ?? [:]
    }

    /// The webhook destination `reaction` of `store` is bound to: none for an external
    /// reaction, or a store without an identity unless bound before stores had them.
    package func webhookDestination(for reaction: Reaction, in store: ItemStore) -> DiscordWebhookDestination? {
        guard !reaction.isExternal else { return nil }
        let bound = store.identity.flatMap {
            reactionWebhookBindings[StoreScopedReactionKey.make(store: $0, reactionID: reaction.id).storageKey]
        } ?? reactionWebhookBindings[StoreScopedReactionKey.legacy(storeDirectory: store.rootDirectory, reactionID: reaction.id).storageKey]
        guard let bound else { return nil }
        return discordWebhooks.first { $0.id == bound }
    }

    /// Binds a personal button reaction of `store` to a configured webhook destination, or
    /// clears its binding. External reactions (`Given Elsewhere`) are never bound, nor are
    /// the reactions of a store without an identity.
    @discardableResult
    package mutating func setWebhookBinding(
        _ destinationID: UUID?,
        for reaction: Reaction,
        in store: ItemStore
    ) -> Bool {
        guard !reaction.isExternal else { return false }
        if let destinationID {
            guard let identity = store.identity,
                  discordWebhooks.contains(where: { $0.id == destinationID }) else { return false }
            clearWebhookBinding(for: reaction.id, in: store)
            reactionWebhookBindings[StoreScopedReactionKey.make(store: identity, reactionID: reaction.id).storageKey] = destinationID
        } else {
            clearWebhookBinding(for: reaction.id, in: store)
        }
        return true
    }

    /// Clears any binding of `reactionID` in `store` (when the reaction is removed or replaced).
    package mutating func clearWebhookBinding(for reactionID: ReactionID, in store: ItemStore) {
        if let identity = store.identity {
            reactionWebhookBindings.removeValue(forKey: StoreScopedReactionKey.make(store: identity, reactionID: reactionID).storageKey)
        }
        reactionWebhookBindings.removeValue(
            forKey: StoreScopedReactionKey.legacy(storeDirectory: store.rootDirectory, reactionID: reactionID).storageKey
        )
    }

    /// Removes `destinationID` and every store-scoped reaction binding referencing it.
    package mutating func removeWebhookDestination(id destinationID: UUID) {
        discordWebhooks.removeAll { $0.id == destinationID }
        reactionWebhookBindings = reactionWebhookBindings.filter { $0.value != destinationID }
    }

    package var recordingChoice: RecordingChoice {
        get {
            RecordingChoice(
                isRecording: recordsExternalReactions,
                excludedIdentifiers: excludedExternalReactions,
                countsPostsSeen: countsPostsSeen
            )
        }
        set {
            recordsExternalReactions = newValue.isRecording
            excludedExternalReactions = newValue.excludedIdentifiers
            countsPostsSeen = newValue.countsPostsSeen
        }
    }
}

/// Process- and thread-safe access to `settings.json`, serialized via an OS advisory `FileLock`.
package struct HostSettingsStore: Sendable {
    package static let environmentKey = "LIKE_BUTTON_SETTINGS_FILE"
    package static let browserContactRecordingInterval: TimeInterval = 30

    package let file: URL

    package init(file: URL) {
        self.file = file
    }

    package static func resolved(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> HostSettingsStore {
        if let path = environment[environmentKey], !path.isEmpty {
            return HostSettingsStore(file: URL(fileURLWithPath: path))
        }
        return HostSettingsStore(file: defaultFile(environment: environment))
    }

    package static func defaultFile(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        BrowserIntegration.supportDirectory(environment: environment)
            .appending(path: StoreLocation.reverseDomainName, directoryHint: .isDirectory)
            .appending(path: "settings.json")
    }

    package static func comparablePath(of file: URL) -> String {
        StoreLocation.comparablePath(of: file)
    }

    package var lockURL: URL {
        file.deletingLastPathComponent().appending(path: ".\(file.lastPathComponent).lock")
    }

    /// Separate heartbeat file for browser connection timestamps so native-messaging traffic
    /// never contends with or rewrites `settings.json`.
    package var contactsFile: URL {
        companionFile(named: "browser-contacts.json")
    }

    /// The record of the checks of sites' pages (`SiteCheckFile`), which the browser's
    /// host adds to and the application reads.
    package var siteChecksFile: SiteCheckFile {
        SiteCheckFile(url: companionFile(named: "site-checks.json"))
    }

    /// A file kept beside the settings, named for them when they are not `settings.json`,
    /// so that settings kept apart, as a test keeps them, keep their companions apart too.
    private func companionFile(named name: String) -> URL {
        let directory = file.deletingLastPathComponent()
        if file.lastPathComponent == "settings.json" {
            return directory.appending(path: name)
        }
        let stem = file.deletingPathExtension().lastPathComponent
        return directory.appending(path: "\(stem)-\(name)")
    }

    package var contactsLockURL: URL {
        contactsFile.deletingLastPathComponent().appending(path: ".\(contactsFile.lastPathComponent).lock")
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    package enum ReadResult: Sendable {
        case firstLaunchAbsent
        case loaded(HostSettings)
        case unreadable(any Error)

        func settings() throws -> HostSettings {
            switch self {
            case .firstLaunchAbsent: HostSettings()
            case .loaded(let settings): settings
            case .unreadable(let error): throw error
            }
        }
    }

    package func readResult() -> ReadResult {
        do {
            guard let data = try file.dataIfPresent() else { return .firstLaunchAbsent }
            return .loaded(try Self.makeDecoder().decode(HostSettings.self, from: data))
        } catch {
            return .unreadable(error)
        }
    }

    /// Presentation state for controls that cannot propagate a settings error.
    package func read() -> HostSettings {
        do {
            return try readResult().settings()
        } catch {
            HostLog.error("Reading host settings failed: \(String(describing: error))")
            return Self.unavailableSettings
        }
    }

    static var unavailableSettings: HostSettings {
        var settings = HostSettings()
        settings.recordsExternalReactions = false
        settings.countsPostsSeen = false
        settings.notesClipboardOrigin = false
        return settings
    }

    package func readForMutation() throws -> HostSettings {
        try readResult().settings()
    }

    private func write(_ settings: HostSettings) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.makeEncoder().encode(settings).write(to: file, options: .atomic)
    }

    @discardableResult
    package func mutate<Result>(_ update: (inout HostSettings) -> Result) throws -> Result {
        try FileLock.withLock(at: lockURL) {
            var settings = try readForMutation()
            settings.version = max(settings.version, HostSettings.currentVersion)
            let result = update(&settings)
            try write(settings)
            return result
        }
    }

    /// Mutates the settings for a caller with no one to hand an error to, as a
    /// control's setter is: a change that cannot be made is logged, and the settings
    /// stay as they were, which the control shows when it reads them again.
    package func mutateLoggingFailure(_ update: (inout HostSettings) -> Void) {
        do {
            try mutate(update)
        } catch {
            HostLog.error("The settings in \(file.path(percentEncoded: false)) could not be changed: \(String(describing: error))")
        }
    }

    private func contactFields() throws -> [String: JSONValue] {
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: contactsFile.nativePath)) != nil {
            throw CocoaError(.fileReadNoPermission)
        }
        guard let data = try contactsFile.dataIfPresent() else { return [:] }
        do {
            return try Self.makeDecoder().decode([String: JSONValue].self, from: data)
        } catch is DecodingError {
            HostLog.error("Rebuilding corrupt browser contact timestamps.")
            return [:]
        }
    }

    private static func contactDate(_ value: JSONValue) -> Date? {
        switch value {
        case .unsigned(let seconds): Date(timeIntervalSince1970: Double(seconds))
        case .integer(let seconds): Date(timeIntervalSince1970: Double(seconds))
        case .double(let seconds): Date(timeIntervalSince1970: seconds)
        default: nil
        }
    }

    package func browserContacts() -> [String: Date] {
        (try? contactFields().compactMapValues(Self.contactDate)) ?? [:]
    }

    @discardableResult
    package func recordBrowserContact(
        _ browser: SourceApplication?,
        at date: Date = Date(),
        recordingInterval: TimeInterval = Self.browserContactRecordingInterval
    ) throws -> Bool {
        let key = browser?.name ?? ""
        return try FileLock.withLock(at: contactsLockURL) {
            var updated = try contactFields()
            if let last = updated[key].flatMap(Self.contactDate), date >= last, date.timeIntervalSince(last) < recordingInterval {
                return false
            }
            updated[key] = .double(date.timeIntervalSince1970)
            try FileManager.default.createDirectory(at: contactsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.makeEncoder().encode(updated).write(to: contactsFile, options: .atomic)
            return true
        }
    }

    package func storeLocation(
        settings: HostSettings? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = CommandLine.arguments
    ) throws -> (directory: URL, isMissing: Bool) {
        let loaded = try settings ?? readResult().settings()
        if let replaced = StoreLocation.replacedDirectory(environment: environment, arguments: arguments) {
            return Self.explicitStoreLocation(replaced)
        }
        if let configured = loaded.storeDirectory, !configured.isEmpty {
            return Self.explicitStoreLocation(URL(fileURLWithPath: configured, isDirectory: true))
        }
        return (StoreLocation.defaultDirectory, false)
    }

    package static func explicitStoreLocation(_ directory: URL) -> (directory: URL, isMissing: Bool) {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: directory.nativePath, isDirectory: &isDirectory)
        return (directory, !(exists && isDirectory.boolValue))
    }

    package func browserContactRecorder(
        now: @escaping @Sendable () -> Date = Date.init,
        recordingInterval: TimeInterval = Self.browserContactRecordingInterval,
        onChange: @escaping @Sendable () -> Void = {}
    ) -> @Sendable (SourceApplication?) -> Void {
        { browser in
            do {
                guard try recordBrowserContact(browser, at: now(), recordingInterval: recordingInterval) else { return }
            } catch {
                HostLog.error("Browser contact could not be recorded: \(String(describing: error))")
                return
            }
            onChange()
        }
    }
}
