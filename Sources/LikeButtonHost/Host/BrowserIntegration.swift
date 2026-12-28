// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

#if os(Windows)
import CWindowsHost
#endif

/// Registers an executable with Chromium browsers as the extension's native messaging host.
///
/// A browser finds a host through a manifest file, which names the executable and the
/// one extension allowed to start it. On a Mac and on Linux the browser looks for the
/// file in its own support directory; on Windows it looks in the registry for a key
/// whose value says where the file is.
package enum BrowserIntegration {
    /// The host name the extension asks for; `BrowserExtension/protocol.js` holds the same value.
    package static let hostName = "com.memorysynchub.universal_like_button"
    /// The identifier Chromium derives from the public key in `BrowserExtension/manifest.json`.
    package static let extensionIdentifier = "jbjfjeoghdlmejoehppmpbckijpiheoj"
    /// The extension identifier assigned by the Chrome Web Store.
    package static let storeExtensionIdentifier: String? = "ebolahjpimdoggellhhphincnkkgnfaj"

    /// Whether `identifier` matches Chromium's 32-character lowercase `[a-p]` extension ID format.
    package static func isValidExtensionIdentifier(_ identifier: String) -> Bool {
        identifier.count == 32 && identifier.unicodeScalars.allSatisfy { $0.value >= 97 && $0.value <= 112 }
    }

    /// Ordered, deduplicated extension identifiers permitted to connect to this host.
    package static func allowedExtensionIdentifiers(
        development: String = extensionIdentifier,
        store: String? = storeExtensionIdentifier
    ) -> [String] {
        var result: [String] = []
        for candidate in [development, store].compactMap({ $0 }) {
            guard isValidExtensionIdentifier(candidate), !result.contains(candidate) else { continue }
            result.append(candidate)
        }
        return result
    }

    /// `allowed_origins` entries formatted for Chromium native messaging host manifests.
    package static func allowedOrigins(
        for extensionIdentifiers: [String] = allowedExtensionIdentifiers()
    ) -> [String] {
        var result: [String] = []
        for identifier in extensionIdentifiers {
            guard isValidExtensionIdentifier(identifier) else { continue }
            let origin = "chrome-extension://\(identifier)/"
            if !result.contains(origin) { result.append(origin) }
        }
        return result
    }

    package struct Browser: Equatable, Sendable {
        package let name: String
        /// The directory, under the support directory, whose presence shows the browser is in use.
        package let profileDirectory: String
        /// The directories, under the support directory, the browser reads host manifests from.
        package let hostDirectories: [String]
        /// On Windows, the keys under the signed-in person's registry keys in which the
        /// browser looks up a host by name. None elsewhere.
        package let registryKeys: [String]

        package init(name: String, profileDirectory: String, hostDirectories: [String] = [], registryKeys: [String] = []) {
            self.name = name
            self.profileDirectory = profileDirectory
            self.hostDirectories = hostDirectories
            self.registryKeys = registryKeys
        }
    }

    /// The browsers of a Mac, whose support directory is Application Support.
    package static let macOSBrowsers = [
        Browser(name: "Google Chrome", profileDirectory: "Google/Chrome", hostDirectories: ["Google/Chrome/NativeMessagingHosts"]),
        // Brave's source reads Chrome's directory; its own is written too in case that changes.
        Browser(
            name: "Brave",
            profileDirectory: "BraveSoftware/Brave-Browser",
            hostDirectories: ["Google/Chrome/NativeMessagingHosts", "BraveSoftware/Brave-Browser/NativeMessagingHosts"]
        ),
        Browser(name: "Chromium", profileDirectory: "Chromium", hostDirectories: ["Chromium/NativeMessagingHosts"]),
        Browser(name: "Microsoft Edge", profileDirectory: "Microsoft Edge", hostDirectories: ["Microsoft Edge/NativeMessagingHosts"]),
        Browser(name: "Arc", profileDirectory: "Arc/User Data", hostDirectories: ["Arc/User Data/NativeMessagingHosts"]),
        Browser(name: "Vivaldi", profileDirectory: "Vivaldi", hostDirectories: ["Vivaldi/NativeMessagingHosts"]),
        Browser(name: "Opera", profileDirectory: "com.operasoftware.Opera", hostDirectories: ["com.operasoftware.Opera/NativeMessagingHosts"]),
    ]

    /// The browsers of Linux, whose support directory is the person's configuration
    /// directory. A browser installed as a Flatpak or Snap package keeps its files
    /// elsewhere and may start no program outside its package, so it is not listed.
    package static let linuxBrowsers = [
        Browser(name: "Google Chrome", profileDirectory: "google-chrome", hostDirectories: ["google-chrome/NativeMessagingHosts"]),
        Browser(
            name: "Brave",
            profileDirectory: "BraveSoftware/Brave-Browser",
            hostDirectories: ["BraveSoftware/Brave-Browser/NativeMessagingHosts"]
        ),
        Browser(name: "Chromium", profileDirectory: "chromium", hostDirectories: ["chromium/NativeMessagingHosts"]),
        Browser(name: "Microsoft Edge", profileDirectory: "microsoft-edge", hostDirectories: ["microsoft-edge/NativeMessagingHosts"]),
    ]

    /// The browsers of Windows, whose support directory is the account's local
    /// application data.
    package static let windowsBrowsers = [
        Browser(
            name: "Google Chrome",
            profileDirectory: "Google/Chrome/User Data",
            registryKeys: [#"Software\Google\Chrome\NativeMessagingHosts"#]
        ),
        // Brave's source reads Chrome's key; its own is written too in case that changes.
        Browser(
            name: "Brave",
            profileDirectory: "BraveSoftware/Brave-Browser/User Data",
            registryKeys: [#"Software\Google\Chrome\NativeMessagingHosts"#, #"Software\BraveSoftware\Brave-Browser\NativeMessagingHosts"#]
        ),
        Browser(
            name: "Chromium",
            profileDirectory: "Chromium/User Data",
            registryKeys: [#"Software\Chromium\NativeMessagingHosts"#]
        ),
        Browser(
            name: "Microsoft Edge",
            profileDirectory: "Microsoft/Edge/User Data",
            registryKeys: [#"Software\Microsoft\Edge\NativeMessagingHosts"#]
        ),
    ]

    /// The browsers of the platform this is built for.
    package static var browsers: [Browser] {
        #if canImport(Darwin)
        macOSBrowsers
        #elseif os(Windows)
        windowsBrowsers
        #else
        linuxBrowsers
        #endif
    }

    /// The directory browsers keep their own directories in on this platform:
    /// Application Support on a Mac; on Linux, where programs keep their settings
    /// (see `XDGDirectories`); on Windows, the account's local application data.
    package static func supportDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        StoreLocation.supportDirectory(environment: environment)
    }

    /// Gives a key under the signed-in person's registry keys its unnamed value. Only
    /// Windows has a registry.
    package static func setRegistryValue(_ value: String, ofKey key: String) throws {
        #if os(Windows)
        let status = key.withCString(encodedAs: UTF16.self) { key in
            value.withCString(encodedAs: UTF16.self) { value in windows_set_registry_value(key, value) }
        }
        if status != 0 { throw CocoaError(.fileWriteUnknown) }
        #else
        throw CocoaError(.featureUnsupported)
        #endif
    }

    /// Reads the unnamed string value of a key under `HKEY_CURRENT_USER`, or `nil` when absent or unsupported.
    package static func registryValue(ofKey key: String) -> String? {
        #if os(Windows)
        var buffer = [UInt16](repeating: 0, count: 4096)
        let length = key.withCString(encodedAs: UTF16.self) { keyPointer in
            windows_get_registry_value(keyPointer, &buffer, UInt32(buffer.count))
        }
        guard length > 0, Int(length) < buffer.count else { return nil }
        return String(decoding: buffer[..<Int(length)], as: UTF16.self)
        #else
        return nil
        #endif
    }

    /// Removes a key under `HKEY_CURRENT_USER`. Returns `true` when an existing key was removed.
    package static func deleteRegistryKey(_ key: String) throws -> Bool {
        #if os(Windows)
        let result = key.withCString(encodedAs: UTF16.self) { windows_delete_registry_key($0) }
        if result < 0 { throw CocoaError(.fileWriteUnknown) }
        return result > 0
        #else
        return false
        #endif
    }

    package struct Installation: Equatable, Sendable {
        /// The browsers the executable is now registered with.
        package var browserNames: [String] = []
        /// The manifest files written.
        package var files: [URL] = []
        /// The registry keys given a manifest file's path as their value.
        package var registryKeys: [String] = []

        package init(browserNames: [String] = [], files: [URL] = [], registryKeys: [String] = []) {
            self.browserNames = browserNames
            self.files = files
            self.registryKeys = registryKeys
        }
    }

    /// How the application currently stands with the Chromium browsers found on this machine.
    package enum RegistrationStatus: Equatable, Sendable {
        case noBrowserFound
        case notRegistered([String])
        case registered([String])
        case partiallyRegistered(registered: [String], unregistered: [String])
        case registeredElsewhere(browsers: [String], paths: [String], allMissingOnDisk: Bool)
        case outdatedOrigins([String])
    }

    private struct HostManifest: Codable, Equatable, Sendable {
        var name: String
        var description: String
        var path: String
        var type: String
        var allowedOrigins: [String]

        enum CodingKeys: String, CodingKey {
            case name
            case description
            case path
            case type
            case allowedOrigins = "allowed_origins"
        }

        init(name: String, description: String, path: String, type: String, allowedOrigins: [String]) {
            self.name = name
            self.description = description
            self.path = path
            self.type = type
            self.allowedOrigins = allowedOrigins
        }

        /// A manifest found on disk is read by its path alone. One that lacks anything
        /// else, as one written by hand may, is still a registration, and its missing
        /// origins make it one to be written again.
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            path = try container.decode(String.self, forKey: .path)
            name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
            description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
            type = try container.decodeIfPresent(String.self, forKey: .type) ?? ""
            allowedOrigins = try container.decodeIfPresent([String].self, forKey: .allowedOrigins) ?? []
        }
    }

    private static func standardizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path(percentEncoded: false)
    }

    private static let manifestEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private static func manifest(at file: URL) -> HostManifest? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? StoreCodec.decoder.decode(HostManifest.self, from: data)
    }

    private enum RegistrationTarget: Hashable {
        case manifest(URL)
        case registry(String)

        func observedManifest(readRegistryValue: (String) -> String?) -> URL? {
            switch self {
            case .manifest(let file): return file
            case .registry(let key):
                guard let path = readRegistryValue(key), !path.isEmpty else { return nil }
                return URL(fileURLWithPath: path).standardizedFileURL
            }
        }
    }

    private struct RegistrationPlan {
        let browsers: [String]
        let targetsByBrowser: [String: [RegistrationTarget]]
        let targets: [RegistrationTarget]

        init(supportDirectory: URL, browsers: [Browser]) {
            var names: [String] = []
            var targetsByBrowser: [String: [RegistrationTarget]] = [:]
            var targets: [RegistrationTarget] = []
            var seen: Set<RegistrationTarget> = []
            for browser in browsers {
                let profile = supportDirectory.appending(path: browser.profileDirectory, directoryHint: .isDirectory)
                guard FileManager.default.fileExists(atPath: profile.nativePath) else { continue }
                names.append(browser.name)
                let browserTargets = browser.hostDirectories.map {
                    RegistrationTarget.manifest(supportDirectory.appending(path: $0, directoryHint: .isDirectory)
                        .appending(path: "\(hostName).json").standardizedFileURL)
                } + browser.registryKeys.map { RegistrationTarget.registry("\($0)\\\(hostName)") }
                targetsByBrowser[browser.name] = browserTargets
                for target in browserTargets where seen.insert(target).inserted { targets.append(target) }
            }
            self.browsers = names
            self.targetsByBrowser = targetsByBrowser
            self.targets = targets
        }

        func browsers(using targets: Set<RegistrationTarget>) -> [String] {
            browsers.filter { (targetsByBrowser[$0] ?? []).contains(where: targets.contains) }
        }
    }

    private struct ObservedRegistration {
        let file: URL
        let manifest: HostManifest

        var executablePath: String { standardizedPath(manifest.path) }

        func matches(path: String, origins: Set<String>) -> Bool {
            executablePath == path && manifest.name == hostName && manifest.type == "stdio"
                && Set(manifest.allowedOrigins) == origins
        }
    }

    private static func observedRegistrations(
        in plan: RegistrationPlan, readRegistryValue: (String) -> String?
    ) -> [RegistrationTarget: ObservedRegistration] {
        var observed: [RegistrationTarget: ObservedRegistration] = [:]
        var manifests: [URL: HostManifest] = [:]
        var missing: Set<URL> = []
        for target in plan.targets {
            guard let file = target.observedManifest(readRegistryValue: readRegistryValue), !missing.contains(file) else { continue }
            if let manifest = manifests[file] ?? self.manifest(at: file) {
                manifests[file] = manifest
                observed[target] = ObservedRegistration(file: file, manifest: manifest)
            } else {
                missing.insert(file)
            }
        }
        return observed
    }

    /// Inspects existing native-messaging host manifests for every supported browser whose
    /// profile directory exists under `supportDirectory`.
    package static func registrationStatus(
        executablePath: String,
        supportDirectory: URL = BrowserIntegration.supportDirectory(),
        browsers: [Browser] = BrowserIntegration.browsers,
        extensionIdentifiers: [String] = BrowserIntegration.allowedExtensionIdentifiers(),
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        readRegistryValue: (_ key: String) -> String? = BrowserIntegration.registryValue(ofKey:)
    ) -> RegistrationStatus {
        let plan = RegistrationPlan(supportDirectory: supportDirectory, browsers: browsers)
        guard !plan.browsers.isEmpty else { return .noBrowserFound }
        let observed = observedRegistrations(in: plan, readRegistryValue: readRegistryValue)
        let expectedPath = standardizedPath(executablePath)
        let expectedOrigins = Set(allowedOrigins(for: extensionIdentifiers))

        var registeredBrowsers: [String] = []
        var unregisteredBrowsers: [String] = []
        var outdatedOriginBrowsers: [String] = []
        var elsewhereBrowsers: [String] = []
        var elsewherePaths: [String] = []
        for browser in plan.browsers {
            let targets = plan.targetsByBrowser[browser] ?? []
            let registrations = targets.compactMap { observed[$0] }
            let elsewhere = registrations.filter { $0.executablePath != expectedPath }
            if !elsewhere.isEmpty {
                elsewhereBrowsers.append(browser)
                for registration in elsewhere where !elsewherePaths.contains(registration.executablePath) {
                    elsewherePaths.append(registration.executablePath)
                }
            } else if registrations.contains(where: { !$0.matches(path: expectedPath, origins: expectedOrigins) }) {
                outdatedOriginBrowsers.append(browser)
            } else if !targets.isEmpty && registrations.count == targets.count {
                registeredBrowsers.append(browser)
            } else {
                unregisteredBrowsers.append(browser)
            }
        }

        if !elsewhereBrowsers.isEmpty {
            let allMissingOnDisk = elsewherePaths.allSatisfy { !fileExists($0) }
            return .registeredElsewhere(browsers: elsewhereBrowsers, paths: elsewherePaths, allMissingOnDisk: allMissingOnDisk)
        }
        if !outdatedOriginBrowsers.isEmpty { return .outdatedOrigins(outdatedOriginBrowsers) }
        if unregisteredBrowsers.isEmpty { return .registered(registeredBrowsers) }
        if registeredBrowsers.isEmpty { return .notRegistered(unregisteredBrowsers) }
        return .partiallyRegistered(registered: registeredBrowsers, unregistered: unregisteredBrowsers)
    }

    /// Re-registers the application automatically when existing host manifests still point
    /// to an earlier location that no longer exists on disk (e.g. moved to /Applications)
    /// or have stale manifest fields. Only existing targets for this installation or a
    /// missing executable are eligible for automatic repair. A person choosing
    /// “Use This Copy” can also switch the specific paths they just reviewed.
    @discardableResult
    package static func refreshStaleRegistration(
        executablePath: String,
        switchingFrom approvedPaths: Set<String> = [],
        supportDirectory: URL = BrowserIntegration.supportDirectory(),
        browsers: [Browser] = BrowserIntegration.browsers,
        extensionIdentifiers: [String] = BrowserIntegration.allowedExtensionIdentifiers(),
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        readRegistryValue: (_ key: String) -> String? = BrowserIntegration.registryValue(ofKey:)
    ) throws -> Installation? {
        let plan = RegistrationPlan(supportDirectory: supportDirectory, browsers: browsers)
        let observed = observedRegistrations(in: plan, readRegistryValue: readRegistryValue)
        let expectedPath = standardizedPath(executablePath)
        let expectedOrigins = Set(allowedOrigins(for: extensionIdentifiers))
        let stale = plan.targets.filter { target in
            guard let registration = observed[target],
                  !registration.matches(path: expectedPath, origins: expectedOrigins) else { return false }
            if !approvedPaths.isEmpty { return approvedPaths.contains(registration.executablePath) }
            return registration.executablePath == expectedPath || !fileExists(registration.executablePath)
        }
        guard !stale.isEmpty else { return nil }

        let data = try hostManifest(executablePath: executablePath, extensionIdentifiers: extensionIdentifiers)
        var installation = Installation(browserNames: plan.browsers(using: Set(stale)))
        var written: Set<URL> = []
        for target in stale {
            guard let registration = observed[target], written.insert(registration.file).inserted else { continue }
            // A different copy may have registered between inspection and repair.
            guard manifest(at: registration.file) == registration.manifest else { continue }
            // Registry keys already reference the observed manifest. Repair that file so
            // another installation's manifest at the default path stays intact.
            try data.write(to: registration.file, options: .atomic)
            installation.files.append(registration.file)
        }
        return installation
    }

    static func hostManifest(
        executablePath: String,
        extensionIdentifiers: [String] = allowedExtensionIdentifiers()
    ) throws -> Data {
        let manifest = HostManifest(
            name: hostName,
            description: "Universal Like Button",
            path: executablePath,
            type: "stdio",
            allowedOrigins: allowedOrigins(for: extensionIdentifiers)
        )
        return try manifestEncoder.encode(manifest)
    }

    /// Registers the executable with every listed browser that has a profile directory:
    /// the host manifest is written where the browser reads it, or, for a browser that
    /// looks in the registry, once in the application's own directory, with the
    /// browser's key saying where.
    package static func install(
        executablePath: String,
        preservingExistingManifests: Bool = false,
        supportDirectory: URL = BrowserIntegration.supportDirectory(),
        browsers: [Browser] = BrowserIntegration.browsers,
        extensionIdentifiers: [String] = BrowserIntegration.allowedExtensionIdentifiers(),
        setRegistryValue: (_ value: String, _ key: String) throws -> Void = BrowserIntegration.setRegistryValue(_:ofKey:)
    ) throws -> Installation {
        let plan = RegistrationPlan(supportDirectory: supportDirectory, browsers: browsers)
        let manifest = try hostManifest(executablePath: executablePath, extensionIdentifiers: extensionIdentifiers)
        let sharedManifest = supportDirectory.appending(path: StoreLocation.reverseDomainName, directoryHint: .isDirectory)
            .appending(path: "\(hostName).json").standardizedFileURL
        var installation = Installation(browserNames: plan.browsers)
        var written: Set<URL> = []
        for target in plan.targets {
            let file: URL
            switch target {
            case .manifest(let targetFile):
                // A partial registration only needs the missing targets. Never
                // replace a valid path that appeared after the UI's last read.
                if preservingExistingManifests, self.manifest(at: targetFile) != nil { continue }
                file = targetFile
            case .registry: file = sharedManifest
            }
            if written.insert(file).inserted {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manifest.write(to: file, options: .atomic)
                installation.files.append(file)
            }
            if case .registry(let key) = target {
                try setRegistryValue(file.nativePath, key)
                installation.registryKeys.append(key)
            }
        }
        return installation
    }

    /// Removes native-messaging host manifests and registry keys previously installed for `browsers`.
    package static func uninstall(
        matchingExecutablePath: String? = nil,
        supportDirectory: URL = BrowserIntegration.supportDirectory(),
        browsers: [Browser] = BrowserIntegration.browsers,
        deleteRegistryKey: (_ key: String) throws -> Bool = BrowserIntegration.deleteRegistryKey(_:)
    ) throws -> Installation {
        let fileManager = FileManager.default
        var removed = Installation()
        var checkedFiles: Set<URL> = []

        func removeManifestIfPresent(at file: URL) throws -> Bool {
            guard checkedFiles.insert(file).inserted else {
                return removed.files.contains(file)
            }
            guard fileManager.fileExists(atPath: file.path(percentEncoded: false)) else { return false }
            if let matchingExecutablePath {
                guard let existing = manifest(at: file),
                      standardizedPath(existing.path) == standardizedPath(matchingExecutablePath) else { return false }
            }
            try fileManager.removeItem(at: file)
            removed.files.append(file)
            return true
        }

        for browser in browsers {
            let profile = supportDirectory.appending(path: browser.profileDirectory, directoryHint: .isDirectory)
            let browserIsInstalled = fileManager.fileExists(atPath: profile.path(percentEncoded: false))
            var removedForBrowser = false
            for hostDirectory in browser.hostDirectories {
                let file = supportDirectory
                    .appending(path: hostDirectory, directoryHint: .isDirectory)
                    .appending(path: "\(hostName).json")
                if try removeManifestIfPresent(at: file) {
                    removedForBrowser = true
                }
            }
            for registryKey in browser.registryKeys {
                let key = "\(registryKey)\\\(hostName)"
                if removed.registryKeys.contains(key) {
                    removedForBrowser = true
                    continue
                }
                if try deleteRegistryKey(key) {
                    removed.registryKeys.append(key)
                    removedForBrowser = true
                }
            }
            if removedForBrowser && browserIsInstalled && !removed.browserNames.contains(browser.name) {
                removed.browserNames.append(browser.name)
            }
        }

        if browsers.contains(where: { !$0.registryKeys.isEmpty }) {
            let sharedManifest = supportDirectory
                .appending(path: StoreLocation.reverseDomainName, directoryHint: .isDirectory)
                .appending(path: "\(hostName).json")
            _ = try removeManifestIfPresent(at: sharedManifest)
        }
        return removed
    }
}
