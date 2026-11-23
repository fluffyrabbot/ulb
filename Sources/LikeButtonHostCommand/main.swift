import Foundation
import LikeButtonCore
import LikeButtonHost

// The native messaging host as a program of its own, for a platform where no
// application's executable serves as the host. A browser starts it with the
// extension's origin as an argument; a person runs it with `install` to register it.

let arguments = CommandLine.arguments

func writeError(_ message: String) {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
}

if NativeMessagingHost.isHostInvocation(arguments: arguments) {
    // No application here keeps a setting for how reactions are drawn, so they are
    // drawn as emoji, and as icons only where a reaction has no emoji. Which external
    // reactions are recorded is kept in a file of this program's own.
    let settingsFile = RecordingSetting.hostCommandFile()
    let host = NativeMessagingHost.live(symbolStyle: { .emoji }, recording: .file(settingsFile), reactionBar: .file(settingsFile))
    exit(await host.run(input: .standardInput, output: .standardOutput))
}

if StoreCommand.isNamed(in: arguments) {
    // The store as the host keeps it: the standard folder, or the one the environment names.
    exit(StoreCommand.run(arguments: arguments) { (StoreLocation.directory(), false) })
}

switch arguments.dropFirst().first {
case "install":
    do {
        guard let executablePath = Bundle.main.executablePath else { throw CocoaError(.fileNoSuchFile) }
        let installation = try BrowserIntegration.install(executablePath: URL(fileURLWithPath: executablePath).nativePath)
        if installation.browserNames.isEmpty {
            writeError("No supported browser was found. Google Chrome, Brave, Chromium and Microsoft Edge are supported.")
            exit(1)
        }
        print("Registered with \(installation.browserNames.joined(separator: ", ")):")
        for file in installation.files { print("  \(file.nativePath)") }
        for key in installation.registryKeys { print("  \(key) in the registry") }
        print("To finish, open the browser's extensions page, turn on Developer mode, choose Load unpacked and select the BrowserExtension folder.")
        print("Run this command again if this program is moved.")
        exit(0)
    } catch {
        writeError("Browser integration could not be installed: \(error.localizedDescription)")
        exit(1)
    }
default:
    writeError("""
        Usage: like-button-host install
          Registers this program with the Chromium browsers in use, as the host the
          Universal Like Button extension saves through. The browser then starts it.
        \(StoreCommand.usage)
        """)
    exit(64)
}
