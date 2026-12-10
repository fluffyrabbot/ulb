// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore

/// What is wrong with the words a store command was given, as the person who typed
/// them is told it before the usage.
public struct StoreCommandUsageError: Error, LocalizedError, Equatable, Sendable {
    public let message: String

    public init(message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// A command on the store that a private build adds to the ones `StoreCommand` runs
/// itself: its name, the lines of the usage that describe it, the options of it that
/// take a value, and what running it does.
///
/// `StoreCommand` names it, reads `--store` among its words and writes its usage as it
/// does for its own commands; everything the command works with besides the store is
/// the private build's own.
public struct AdditionalStoreCommand: Sendable {
    /// What a command is run with: the words after its name, where it writes, and the
    /// store the application uses.
    public struct Invocation: @unchecked Sendable {
        /// The words after the command's name.
        public let options: [String]
        public let programName: String
        public let output: FileHandle
        public let errorOutput: FileHandle
        /// The usage of every store command of the program, the added ones included.
        public let usage: String
        let defaultStoreDirectory: @Sendable () throws -> (directory: URL, isMissing: Bool)

        /// - Parameter defaultStoreDirectory: the store the application uses, and whether
        ///   it is a folder the person chose that is not there.
        public init(
            options: [String],
            programName: String,
            output: FileHandle,
            errorOutput: FileHandle,
            usage: String,
            defaultStoreDirectory: @escaping @Sendable () throws -> (directory: URL, isMissing: Bool)
        ) {
            self.options = options
            self.programName = programName
            self.output = output
            self.errorOutput = errorOutput
            self.usage = usage
            self.defaultStoreDirectory = defaultStoreDirectory
        }

        /// The store in `override`, or the one the application uses where there is no
        /// override, when its folder is there and is not being moved. Otherwise nil,
        /// after the reason is written on the error output.
        public func openReadyStore(at override: URL?) -> ItemStore? {
            StoreCommand.openReadyStore(
                override: override, defaultDirectory: defaultStoreDirectory, errorOutput: errorOutput
            )
        }

        public func write(_ text: String) throws {
            try StoreCommand.writeText(text, to: output)
        }

        /// Writes `value` as one line of JSON, as `export` and `search` write theirs.
        public func writeJSONLine<Value: Encodable>(_ value: Value) throws {
            try StoreCommand.writeJSONLine(value, to: output)
        }

        public func writeError(_ message: String) {
            StoreCommand.writeError(message, to: errorOutput)
        }

        /// Writes what is wrong with the words the command was given, where there is
        /// something to say, and then the usage.
        public func writeUsageError(_ message: String? = nil) {
            writeError((message.map { "\($0)\n" } ?? "") + "Usage:\n\(usage)")
        }
    }

    /// The option every store command takes to work on a store other than the one the
    /// application uses.
    public static let storeOption = StoreCommand.storeOption

    /// The word that names the command after the program's name.
    public let name: String
    /// The options of the command that take a value, so that `--store` written as the
    /// value of one is not read as the option.
    public let valueTakingOptions: Set<String>
    /// The lines of the usage that describe the command, for a program of a name.
    public let usage: @Sendable (_ programName: String) -> String
    /// Runs the command and returns the program's exit status.
    public let run: @Sendable (Invocation) -> Int32

    public init(
        name: String,
        valueTakingOptions: Set<String> = [],
        usage: @escaping @Sendable (_ programName: String) -> String,
        run: @escaping @Sendable (Invocation) -> Int32
    ) {
        self.name = name
        self.valueTakingOptions = valueTakingOptions
        self.usage = usage
        self.run = run
    }

    /// The date a day written `YYYY-MM-DD` or an ISO 8601 timestamp names, as `search`
    /// reads its `--since` and `--until`: a day read as an end is the start of the next.
    public static func date(from text: String, endOfDay: Bool) throws -> Date {
        try StoreCommand.parseDate(text, endOfDay: endOfDay)
    }
}
