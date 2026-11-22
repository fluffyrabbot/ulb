import Foundation
import LikeButtonCore

#if os(Windows)
import CWindowsSystem
#endif

/// Registers an executable with Chromium browsers as the extension's native messaging host.
///
/// A browser finds a host through a manifest file, which names the executable and the
/// one extension allowed to start it. On a Mac and on Linux the browser looks for the
/// file in its own support directory; on Windows it looks in the registry for a key
/// whose value says where the file is.
package enum BrowserIntegration {
    /// The host name the extension asks for; `BrowserExtension/protocol.js` holds the same value.
    package static let hostName = "io.github.fluffyrabbot.universal_like_button"
    /// The identifier Chromium derives from the public key in `BrowserExtension/manifest.json`.
    package static let extensionIdentifier = "jbjfjeoghdlmejoehppmpbckijpiheoj"
    /// The extension identifier assigned by the Chrome Web Store once uploaded as a draft, if any.
    package static let storeExtensionIdentifier: String? = nil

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
        #if canImport(Darwin)
        URL.applicationSupportDirectory
        #elseif os(Windows)
        if let path = environment["LOCALAPPDATA"], !path.isEmpty { return URL(fileURLWithPath: path, isDirectory: true) }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: "AppData/Local", directoryHint: .isDirectory)
        #else
        XDGDirectories.configuration(environment: environment)
        #endif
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

    private struct ManifestSummary {
        let path: String
        let allowedOrigins: [String]
    }

    private static func standardizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path(percentEncoded: false)
    }

    private static func manifestSummary(at file: URL) -> ManifestSummary? {
        guard let data = try? Data(contentsOf: file),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let path = object["path"] as? String else {
            return nil
        }
        let allowedOrigins = object["allowed_origins"] as? [String] ?? []
        return ManifestSummary(path: path, allowedOrigins: allowedOrigins)
    }

    /// Inspects existing native-messaging host manifests for every supported browser whose
    /// profile directory exists under `supportDirectory`.
    package static func registrationStatus(
        executablePath: String,
        supportDirectory: URL = BrowserIntegration.supportDirectory(),
        browsers: [Browser] = BrowserIntegration.browsers,
        extensionIdentifiers: [String] = BrowserIntegration.allowedExtensionIdentifiers(),
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> RegistrationStatus {
        let fileManager = FileManager.default
        let expectedPath = standardizedPath(executablePath)
        let expectedOrigins = allowedOrigins(for: extensionIdentifiers)

        var detectedAny = false
        var registeredBrowsers: [String] = []
        var unregisteredBrowsers: [String] = []
        var outdatedOriginBrowsers: [String] = []
        var elsewhereBrowsers: [String] = []
        var elsewherePaths: [String] = []

        for browser in browsers {
            let profile = supportDirectory.appending(path: browser.profileDirectory, directoryHint: .isDirectory)
            guard fileManager.fileExists(atPath: profile.path(percentEncoded: false)) else { continue }
            detectedAny = true

            let manifestURLs: [URL]
            if !browser.hostDirectories.isEmpty {
                manifestURLs = browser.hostDirectories.map {
                    supportDirectory.appending(path: $0, directoryHint: .isDirectory).appending(path: "\(hostName).json")
                }
            } else if !browser.registryKeys.isEmpty {
                manifestURLs = [
                    supportDirectory.appending(path: StoreLocation.reverseDomainName, directoryHint: .isDirectory)
                        .appending(path: "\(hostName).json")
                ]
            } else {
                manifestURLs = []
            }

            let summaries = manifestURLs.compactMap { manifestSummary(at: $0) }
            let mismatched = summaries.filter { standardizedPath($0.path) != expectedPath }

            if !mismatched.isEmpty {
                elsewhereBrowsers.append(browser.name)
                for summary in mismatched {
                    let standardized = standardizedPath(summary.path)
                    if !elsewherePaths.contains(standardized) {
                        elsewherePaths.append(standardized)
                    }
                }
            } else if !manifestURLs.isEmpty && summaries.count == manifestURLs.count {
                let hasAllOrigins = summaries.allSatisfy { summary in
                    expectedOrigins.allSatisfy { summary.allowedOrigins.contains($0) }
                }
                if hasAllOrigins {
                    registeredBrowsers.append(browser.name)
                } else {
                    outdatedOriginBrowsers.append(browser.name)
                }
            } else {
                unregisteredBrowsers.append(browser.name)
            }
        }

        if !detectedAny { return .noBrowserFound }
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
    /// or lack newly added allowed origins. Leaves unregistered installs and multi-copy setups alone.
    @discardableResult
    package static func refreshStaleRegistration(
        executablePath: String,
        supportDirectory: URL = BrowserIntegration.supportDirectory(),
        browsers: [Browser] = BrowserIntegration.browsers,
        extensionIdentifiers: [String] = BrowserIntegration.allowedExtensionIdentifiers(),
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        setRegistryValue: (_ value: String, _ key: String) throws -> Void = BrowserIntegration.setRegistryValue(_:ofKey:)
    ) throws -> Installation? {
        switch registrationStatus(
            executablePath: executablePath,
            supportDirectory: supportDirectory,
            browsers: browsers,
            extensionIdentifiers: extensionIdentifiers,
            fileExists: fileExists
        ) {
        case .registeredElsewhere(_, _, allMissingOnDisk: true), .outdatedOrigins:
            return try install(
                executablePath: executablePath,
                supportDirectory: supportDirectory,
                browsers: browsers,
                extensionIdentifiers: extensionIdentifiers,
                setRegistryValue: setRegistryValue
            )
        case .noBrowserFound, .notRegistered, .registered, .partiallyRegistered, .registeredElsewhere(_, _, allMissingOnDisk: false):
            return nil
        }
    }

    static func hostManifest(
        executablePath: String,
        extensionIdentifiers: [String] = allowedExtensionIdentifiers()
    ) throws -> Data {
        let manifest: [String: Any] = [
            "name": hostName,
            "description": "Universal Like Button",
            "path": executablePath,
            "type": "stdio",
            "allowed_origins": allowedOrigins(for: extensionIdentifiers),
        ]
        return try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
    }

    /// Registers the executable with every listed browser that has a profile directory:
    /// the host manifest is written where the browser reads it, or, for a browser that
    /// looks in the registry, once in the application's own directory, with the
    /// browser's key saying where.
    package static func install(
        executablePath: String,
        supportDirectory: URL = BrowserIntegration.supportDirectory(),
        browsers: [Browser] = BrowserIntegration.browsers,
        extensionIdentifiers: [String] = BrowserIntegration.allowedExtensionIdentifiers(),
        setRegistryValue: (_ value: String, _ key: String) throws -> Void = BrowserIntegration.setRegistryValue(_:ofKey:)
    ) throws -> Installation {
        let fileManager = FileManager.default
        let manifest = try hostManifest(executablePath: executablePath, extensionIdentifiers: extensionIdentifiers)
        var installation = Installation()
        func write(in directory: URL) throws -> URL {
            let file = directory.appending(path: "\(hostName).json")
            guard !installation.files.contains(file) else { return file }
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try manifest.write(to: file, options: .atomic)
            installation.files.append(file)
            return file
        }
        for browser in browsers {
            let profile = supportDirectory.appending(path: browser.profileDirectory, directoryHint: .isDirectory)
            guard fileManager.fileExists(atPath: profile.path(percentEncoded: false)) else { continue }
            installation.browserNames.append(browser.name)
            for hostDirectory in browser.hostDirectories {
                _ = try write(in: supportDirectory.appending(path: hostDirectory, directoryHint: .isDirectory))
            }
            for registryKey in browser.registryKeys {
                let key = "\(registryKey)\\\(hostName)"
                guard !installation.registryKeys.contains(key) else { continue }
                let file = try write(in: supportDirectory.appending(path: StoreLocation.reverseDomainName, directoryHint: .isDirectory))
                try setRegistryValue(file.nativePath, key)
                installation.registryKeys.append(key)
            }
        }
        return installation
    }
}
