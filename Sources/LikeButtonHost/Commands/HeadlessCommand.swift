// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// What the program does when it is started to work without a window: as a browser's
/// native messaging host, or for one of the store's commands.
package enum HeadlessCommand {
    private struct UncheckedSendableBox<Value>: @unchecked Sendable {
        let value: Value
    }

    package static let drainMediaName = "drain-media"

    /// Whether the arguments ask for the host, a store command, or draining pending media.
    package static func isRequested(in arguments: [String]) -> Bool {
        NativeMessagingHost.isHostInvocation(arguments: arguments)
            || StoreCommand.isNamed(in: arguments)
            || isDrainMediaNamed(in: arguments)
    }

    package static func isDrainMediaNamed(in arguments: [String]) -> Bool {
        arguments.dropFirst().first == drainMediaName
    }

    package static func drainMediaUsage(programName: String = "like-button-host") -> String {
        """
          \(programName) \(drainMediaName) [--store <folder>]
            Downloads any deferred browser media captures queued after inline fetch timeouts,
            upgrading their link or text placeholders in place.
        """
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
        if isDrainMediaNamed(in: arguments) {
            return await runDrainMedia(
                arguments: arguments,
                programName: programName,
                storeDirectory: storeDirectory,
                errorOutput: errorOutput
            )
        }
        return nil
    }

    private static func runDrainMedia(
        arguments: [String],
        programName: String,
        storeDirectory: @Sendable () -> (directory: URL, isMissing: Bool),
        errorOutput: FileHandle
    ) async -> Int32 {
        let options = Array(arguments.dropFirst(2))
        let targetStorePath: String?
        switch options.count {
        case 0:
            let resolved = storeDirectory()
            if resolved.isMissing {
                writeError(
                    "The folder the items are kept in, \(resolved.directory.nativePath), is not there.",
                    to: errorOutput
                )
                return 1
            }
            targetStorePath = NativeMessagingHost.storePath(of: resolved.directory)
        case 2 where options[0] == "--store" && !options[1].isEmpty:
            let directory = URL(fileURLWithPath: options[1], isDirectory: true)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: directory.path(percentEncoded: false), isDirectory: &isDirectory),
                  isDirectory.boolValue
            else {
                writeError("The folder the items are kept in, \(directory.nativePath), is not there.", to: errorOutput)
                return 1
            }
            targetStorePath = NativeMessagingHost.storePath(of: directory)
        default:
            writeError("Usage:\n\(drainMediaUsage(programName: programName))", to: errorOutput)
            return 64
        }

        guard let queueFile = PendingMediaQueue.defaultFile() else {
            writeError("Pending media queue is disabled.", to: errorOutput)
            return 0
        }
        let coordinator = MediaArchiveCoordinator(
            queue: PendingMediaQueue(file: queueFile),
            downloader: .background,
            onItemsDidChange: { directory, reaction in
                NativeMessagingHost.announceItemChange(reaction, in: directory)
            }
        )
        let report = await coordinator.drain(storePath: targetStorePath)
        writeError(
            "Drained pending media queue: \(report.upgradedCount) upgraded, \(report.deferredCount) deferred, \(report.droppedCount) dropped, \(report.remainingCount) remaining.",
            to: errorOutput
        )
        return 0
    }

    private static func writeError(_ message: String, to output: FileHandle) {
        try? output.write(contentsOf: Data("\(message)\n".utf8))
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
