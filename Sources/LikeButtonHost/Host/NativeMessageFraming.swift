// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
import SafariBridgeTransport
#if canImport(os)
import os
#endif

/// Where the host reports what went wrong. Standard output carries only replies, so
/// nothing is ever written there: the system log on Apple platforms, and standard
/// error elsewhere, which a browser passes on to its own. The message is public, as the
/// application's own are: what went wrong is the point of it, and a release build would
/// otherwise keep only `<private>`.
enum HostLog {
    #if canImport(os)
    private static let logger = Logger(subsystem: StoreLocation.reverseDomainName, category: "native-messaging")
    #endif

    static func error(_ message: String) {
        #if canImport(os)
        logger.error("\(message, privacy: .public)")
        #else
        try? FileHandle.standardError.write(contentsOf: Data("\(message)\n".utf8))
        #endif
    }
}

/// The framing of native messaging: each message is UTF-8 JSON preceded by its
/// length as a 32-bit unsigned integer in native byte order.
enum NativeMessageFraming {
    enum FramingError: Error, Equatable {
        case empty
        case truncated
        case tooLarge(Int)
    }

    /// The largest message a browser sends to a host.
    static let maximumMessageSize = NativeMessageTransport.maximumMessageSize
    /// The largest message a browser accepts from a host.
    static let maximumReplySize = NativeMessageTransport.maximumReplySize

    static func frame(_ message: Data) throws -> Data {
        guard !message.isEmpty else { throw FramingError.empty }
        guard message.count <= maximumReplySize else { throw FramingError.tooLarge(message.count) }
        var length = UInt32(message.count)
        return Data(bytes: &length, count: MemoryLayout<UInt32>.size) + message
    }

    /// Reads one message, or returns `nil` when the input has ended.
    static func readMessage(from handle: FileHandle) throws -> Data? {
        guard let header = try read(MemoryLayout<UInt32>.size, from: handle) else { return nil }
        let length = header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        guard length <= UInt32(maximumMessageSize) else { throw FramingError.tooLarge(Int(clamping: length)) }
        guard length > 0 else { throw FramingError.empty }
        guard let body = try read(Int(length), from: handle) else { throw FramingError.truncated }
        return body
    }

    /// Reads exactly `count` bytes; `nil` if the input ended before the first byte.
    private static func read(_ count: Int, from handle: FileHandle) throws -> Data? {
        var data = Data()
        while data.count < count {
            guard let chunk = try handle.read(upToCount: min(65_536, count - data.count)), !chunk.isEmpty else {
                if data.isEmpty { return nil }
                throw FramingError.truncated
            }
            data.append(chunk)
        }
        return data
    }
}
