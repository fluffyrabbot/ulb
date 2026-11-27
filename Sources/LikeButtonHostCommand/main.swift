// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
import LikeButtonHost

// The native messaging host as a program of its own, for a platform where no
// application's executable serves as the host. A browser starts it with the
// extension's origin as an argument; a person runs it with `install` to register it.

let arguments = CommandLine.arguments

func writeError(_ message: String) {
    try? FileHandle.standardError.write(contentsOf: Data("\(message)\n".utf8))
}

let settings = HostSettingsStore.resolved()

if let status = await HeadlessCommand.runIfRequested(
    arguments: arguments,
    programName: "like-button-host",
    host: NativeMessagingHost.live(
        resolveStore: { (ItemStore(rootDirectory: settings.resolvedStoreDirectory()), false) },
        settings: settings,
        supportsClipboardOrigin: false
    ),
    storeDirectory: { (settings.resolvedStoreDirectory(), false) }
) {
    exit(status)
}

switch arguments.dropFirst().first {
case "install":
    do {
        guard let executablePath = Bundle.main.executablePath else { throw CocoaError(.fileNoSuchFile) }
        let installation = try BrowserIntegration.install(executablePath: URL(fileURLWithPath: executablePath).nativePath)
        if installation.browserNames.isEmpty {
            let names = BrowserIntegration.browsers.map(\.name).joined(separator: ", ")
            writeError("No supported browser was found. Supported browsers on this platform: \(names).")
            exit(1)
        }
        print("Registered with \(installation.browserNames.joined(separator: ", ")):")
        for file in installation.files { print("  \(file.nativePath)") }
        for key in installation.registryKeys { print("  \(key) in the registry") }
        if let storeIdentifier = BrowserIntegration.storeExtensionIdentifier {
            print("To finish, add the Universal Like Button extension from the Chrome Web Store (\(storeIdentifier)).")
        } else {
            print("To finish, open the browser's extensions page, turn on Developer mode, choose Load unpacked and select the BrowserExtension folder.")
        }
        print("Run this command again if this program is moved.")
        exit(0)
    } catch {
        writeError("Browser integration could not be installed: \(error.localizedDescription)")
        exit(1)
    }
case "uninstall":
    do {
        let removed = try BrowserIntegration.uninstall()
        if removed.files.isEmpty && removed.registryKeys.isEmpty {
            print("No browser registration was found.")
        } else {
            if !removed.browserNames.isEmpty {
                print("Unregistered from \(removed.browserNames.joined(separator: ", ")):")
            } else {
                print("Removed browser registration:")
            }
            for file in removed.files { print("  \(file.nativePath)") }
            for key in removed.registryKeys { print("  \(key) in the registry") }
        }
        exit(0)
    } catch {
        writeError("Browser integration could not be removed: \(error.localizedDescription)")
        exit(1)
    }
default:
    writeError("""
        Usage: like-button-host install
          Registers this program with installed Chromium browsers as the native messaging host
          for the Universal Like Button extension.
        Usage: like-button-host uninstall
          Removes the native messaging host manifests and registry keys installed by `install`.
        \(StoreCommand.usage(programName: "like-button-host"))
        """)
    exit(64)
}
