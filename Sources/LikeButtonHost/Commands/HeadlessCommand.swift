import Foundation
import LikeButtonCore

/// What the program does when it is started to work without a window: as a browser's
/// native messaging host, or for one of the store's commands.
package enum HeadlessCommand {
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
        mcpAdvanced: any MCPAdvancedProviding = NoOpMCPAdvancedProvider(),
        storeDirectory: @escaping @Sendable () -> (directory: URL, isMissing: Bool)
    ) async -> Int32? {
        if NativeMessagingHost.isHostInvocation(arguments: arguments) {
            return await host().run(input: .standardInput, output: .standardOutput)
        }
        if StoreCommand.isNamed(in: arguments) {
            return StoreCommand.run(
                arguments: arguments,
                programName: programName,
                version: version,
                capabilities: capabilities,
                mcpAdvanced: mcpAdvanced,
                storeDirectory: storeDirectory
            )
        }
        return nil
    }
}
