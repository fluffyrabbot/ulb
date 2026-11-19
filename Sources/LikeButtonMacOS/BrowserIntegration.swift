import Foundation

/// Registers the application with Chromium browsers as the extension's native messaging host.
///
/// A browser finds a host through a manifest file in its own support directory. The
/// manifest names this executable and the one extension allowed to start it.
enum BrowserIntegration {
    /// The host name the extension asks for; `BrowserExtension/protocol.js` holds the same value.
    static let hostName = "io.github.fluffyrabbot.universal_like_button"
    /// The identifier Chromium derives from the public key in `BrowserExtension/manifest.json`.
    static let extensionIdentifier = "jbjfjeoghdlmejoehppmpbckijpiheoj"

    struct Browser: Equatable {
        let name: String
        /// The directory, under Application Support, whose presence shows the browser is in use.
        let profileDirectory: String
        /// The directories, under Application Support, the browser reads host manifests from.
        let hostDirectories: [String]
    }

    static let browsers = [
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

    struct Installation: Equatable {
        /// The browsers the application is now registered with.
        var browserNames: [String] = []
        /// The manifest files written.
        var files: [URL] = []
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

    /// Writes the host manifest for every listed browser that has a profile directory.
    static func install(executablePath: String, applicationSupportDirectory: URL) throws -> Installation {
        let fileManager = FileManager.default
        let manifest = try hostManifest(executablePath: executablePath)
        var installation = Installation()
        for browser in browsers {
            let profile = applicationSupportDirectory.appending(path: browser.profileDirectory, directoryHint: .isDirectory)
            guard fileManager.fileExists(atPath: profile.path(percentEncoded: false)) else { continue }
            installation.browserNames.append(browser.name)
            for hostDirectory in browser.hostDirectories {
                let directory = applicationSupportDirectory.appending(path: hostDirectory, directoryHint: .isDirectory)
                let file = directory.appending(path: "\(hostName).json")
                guard !installation.files.contains(file) else { continue }
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                try manifest.write(to: file, options: .atomic)
                installation.files.append(file)
            }
        }
        return installation
    }
}
