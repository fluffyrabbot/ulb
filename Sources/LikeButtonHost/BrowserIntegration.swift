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

    static func hostManifest(executablePath: String) throws -> Data {
        let manifest: [String: Any] = [
            "name": hostName,
            "description": "Universal Like Button",
            "path": executablePath,
            "type": "stdio",
            "allowed_origins": ["chrome-extension://\(extensionIdentifier)/"],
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
        setRegistryValue: (_ value: String, _ key: String) throws -> Void = BrowserIntegration.setRegistryValue(_:ofKey:)
    ) throws -> Installation {
        let fileManager = FileManager.default
        let manifest = try hostManifest(executablePath: executablePath)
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
