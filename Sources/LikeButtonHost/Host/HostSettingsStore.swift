import Foundation
import LikeButtonCore

/// Unified host-shared settings stored in `settings.json` across macOS, Linux, and Windows.
///
/// Missing files or unknown future enum values fall back to safe defaults on read, while
/// mutations refuse to overwrite corrupt files so bad disk state cannot silently wipe
/// settings.
package struct HostSettings: Codable, Equatable, Sendable {
    package static let currentVersion = 3

    package var version = Self.currentVersion
    package var storeDirectory: String? = nil
    package var storeDirectoryBookmark: Data? = nil
    package var symbolStyle: SymbolStyle = .emoji
    package var recordsExternalReactions: Bool = true
    package var excludedExternalReactions: [String] = []
    package var countsPostsSeen: Bool = false
    package var reactionBarOrientation: Orientation = .horizontal
    package var notesClipboardOrigin: Bool = false
    package var linkIndexingEnabled: Bool = false

    package init() {}

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        storeDirectory = try container.decodeIfPresent(String.self, forKey: .storeDirectory)
        storeDirectoryBookmark = try container.decodeIfPresent(Data.self, forKey: .storeDirectoryBookmark)
        // Unknown future styles or orientations fall back to defaults while keeping other settings intact.
        symbolStyle = (try? container.decodeIfPresent(String.self, forKey: .symbolStyle))
            .flatMap(SymbolStyle.init(rawValue:)) ?? .emoji
        recordsExternalReactions = try container.decodeIfPresent(Bool.self, forKey: .recordsExternalReactions) ?? true
        excludedExternalReactions = try container.decodeIfPresent([String].self, forKey: .excludedExternalReactions) ?? []
        countsPostsSeen = try container.decodeIfPresent(Bool.self, forKey: .countsPostsSeen) ?? false
        reactionBarOrientation = (try? container.decodeIfPresent(String.self, forKey: .reactionBarOrientation))
            .flatMap(Orientation.init(rawValue:)) ?? .horizontal
        notesClipboardOrigin = try container.decodeIfPresent(Bool.self, forKey: .notesClipboardOrigin) ?? false
        linkIndexingEnabled = try container.decodeIfPresent(Bool.self, forKey: .linkIndexingEnabled) ?? false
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
        let directory = file.deletingLastPathComponent()
        if file.lastPathComponent == "settings.json" {
            return directory.appending(path: "browser-contacts.json")
        }
        let stem = file.deletingPathExtension().lastPathComponent
        return directory.appending(path: "\(stem)-browser-contacts.json")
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

    package func read() -> HostSettings {
        guard let data = try? Data(contentsOf: file),
              let settings = try? Self.makeDecoder().decode(HostSettings.self, from: data)
        else {
            return HostSettings()
        }
        return settings
    }

    package func readForMutation() throws -> HostSettings {
        guard let data = try file.dataIfPresent() else { return HostSettings() }
        return try Self.makeDecoder().decode(HostSettings.self, from: data)
    }

    private func write(_ settings: HostSettings) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.makeEncoder().encode(settings).write(to: file, options: .atomic)
    }

    @discardableResult
    package func mutate<Result>(_ update: (inout HostSettings) -> Result) throws -> Result {
        try FileLock.withLock(at: lockURL) {
            var settings = try readForMutation()
            settings.version = HostSettings.currentVersion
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

    package func browserContacts() -> [String: Date] {
        guard let data = try? Data(contentsOf: contactsFile),
              let contacts = try? Self.makeDecoder().decode([String: Date].self, from: data)
        else {
            return [:]
        }
        return contacts
    }

    @discardableResult
    package func recordBrowserContact(
        _ browser: SourceApplication?,
        at date: Date = Date(),
        recordingInterval: TimeInterval = Self.browserContactRecordingInterval
    ) throws -> Bool {
        let key = browser?.name ?? ""
        return try FileLock.withLock(at: contactsLockURL) {
            let existing: [String: Date]
            if let data = try contactsFile.dataIfPresent() {
                existing = try Self.makeDecoder().decode([String: Date].self, from: data)
            } else {
                existing = [:]
            }
            if let last = existing[key], date.timeIntervalSince(last) < recordingInterval {
                return false
            }
            var updated = existing
            updated[key] = date
            try FileManager.default.createDirectory(at: contactsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.makeEncoder().encode(updated).write(to: contactsFile, options: .atomic)
            return true
        }
    }

    package func resolvedStoreDirectory(
        settings: HostSettings? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = CommandLine.arguments
    ) -> URL {
        if let replaced = StoreLocation.replacedDirectory(environment: environment, arguments: arguments) {
            return replaced
        }
        let configured = (settings ?? read()).storeDirectory
        if let configured, !configured.isEmpty {
            return URL(fileURLWithPath: configured, isDirectory: true)
        }
        return StoreLocation.defaultDirectory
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
