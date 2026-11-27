// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// What the program does when it is started to work without a window: as a browser's
/// native messaging host, or for one of the store's commands.
package enum HeadlessCommand {
    private struct UncheckedSendableBox<Value>: @unchecked Sendable {
        let value: Value
    }

    /// Whether the arguments ask for the host or for one of the store's commands.
    package static func isRequested(in arguments: [String]) -> Bool {
        NativeMessagingHost.isHostInvocation(arguments: arguments) || StoreCommand.isNamed(in: arguments)
    }

    /// Runs as the host or runs the store's command where the arguments ask for either,
    /// and returns the exit status; nil where they ask for neither, and the program
    /// goes on to whatever else it does.
    package static func runIfRequested(
        arguments: [String] = CommandLine.arguments,
        programName: String = "like-button-host",
        version: String = BuildVersion.stated,
        host: @autoclosure () -> NativeMessagingHost,
        capabilities: ProCapabilities = .openSource,
        storeDirectory: @escaping @Sendable () -> (directory: URL, isMissing: Bool)
    ) async -> Int32? {
        await runIfRequested(
            arguments: arguments,
            programName: programName,
            version: version,
            host: host(),
            capabilities: capabilities,
            storeDirectory: storeDirectory,
            input: .standardInput,
            output: .standardOutput,
            errorOutput: .standardError
        )
    }

    /// Runs the requested headless command against explicit stdio handles without blocking
    /// Swift Concurrency's cooperative thread pool.
    package static func runIfRequested(
        arguments: [String],
        programName: String = "like-button-host",
        version: String = BuildVersion.stated,
        host: @autoclosure () -> NativeMessagingHost,
        capabilities: ProCapabilities = .openSource,
        storeDirectory: @escaping @Sendable () -> (directory: URL, isMissing: Bool),
        input: FileHandle,
        output: FileHandle,
        errorOutput: FileHandle = .standardError
    ) async -> Int32? {
        if NativeMessagingHost.isHostInvocation(arguments: arguments) {
            return await host().run(input: input, output: output)
        }
        if StoreCommand.isNamed(in: arguments) {
            let inputBox = UncheckedSendableBox(value: input)
            let outputBox = UncheckedSendableBox(value: output)
            let errorBox = UncheckedSendableBox(value: errorOutput)
            return await runOnDedicatedThread(name: "\(StoreLocation.reverseDomainName).store-command") {
                StoreCommand.run(
                    arguments: arguments,
                    programName: programName,
                    version: version,
                    capabilities: capabilities,
                    storeDirectory: storeDirectory,
                    input: inputBox.value,
                    output: outputBox.value,
                    errorOutput: errorBox.value
                )
            }
        }
        return nil
    }

    private static func runOnDedicatedThread<Result: Sendable>(
        name: String,
        _ work: @escaping @Sendable () -> Result
    ) async -> Result {
        await withCheckedContinuation { continuation in
            let thread = Thread {
                continuation.resume(returning: work())
            }
            thread.name = name
            thread.start()
        }
    }
}
