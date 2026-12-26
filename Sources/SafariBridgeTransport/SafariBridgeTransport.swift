// SPDX-License-Identifier: MIT

// The transport between the sandboxed Safari Web Extension and the running macOS
// application. It depends on Foundation only and carries no resources, so the `.appex`
// links this instead of `LikeButtonHost` (and through it the store and its icon bundles).

import Foundation
#if os(macOS)
import Darwin
import Dispatch
#endif

/// Limits and fixed replies of the native messaging protocol, shared by `LikeButtonHost`
/// and the Safari extension's transport.
package enum NativeMessageTransport {
    /// The largest message a browser sends to a host.
    package static let maximumMessageSize = 64 * 1024 * 1024
    /// The largest message a browser accepts from a host.
    package static let maximumReplySize = 1024 * 1024
    /// The error shown when a request is empty, oversized, or not a JSON object.
    package static let unreadableRequestMessage = "The request could not be read."
}

#if os(macOS)
/// Resolves the shared macOS App Group socket path connecting the sandboxed Safari
/// Web Extension to the unsandboxed containing macOS application.
public enum SafariBridgeLocation: Sendable {
    public static let appGroupInfoKey = "ULBSafariAppGroup"
    public static let socketFileName = "s.sock"

    public static func appGroupIdentifier(in bundle: Bundle = .main) -> String? {
        guard let raw = bundle.object(forInfoDictionaryKey: appGroupInfoKey) as? String else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("$(") else { return nil }
        return trimmed
    }

    public static func containerURL(forAppGroup groupIdentifier: String) -> URL? {
        let trimmed = groupIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.contains(".."),
              !trimmed.contains("$(")
        else { return nil }
        if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: trimmed) {
            return container
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Group Containers/\(trimmed)", directoryHint: .isDirectory)
    }

    public static func socketURL(
        forAppGroup groupIdentifier: String,
        createContainerDirectory: Bool = false
    ) -> URL? {
        guard let container = containerURL(forAppGroup: groupIdentifier) else { return nil }
        if createContainerDirectory {
            try? FileManager.default.createDirectory(
                at: container,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            _ = container.withUnsafeFileSystemRepresentation { pathPtr in
                guard let pathPtr else { return Int32(-1) }
                return chmod(pathPtr, 0o700)
            }
        }
        let url = container.appending(path: socketFileName)
        guard unixSocketAddress(for: url) != nil else { return nil }
        return url
    }

    package static func unixSocketAddress(for url: URL) -> sockaddr_un? {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        let bytes = Array(path.utf8)
        guard !bytes.isEmpty, bytes.count < capacity else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in bytes.enumerated() {
                raw[index] = byte
            }
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return address
    }
}

/// Connects from the sandboxed macOS Safari Web Extension to the running containing app's
/// `SafariBridgeServer` socket.
public struct SafariBridgeClient: Sendable {
    public static let defaultTimeoutSeconds = 65
    public static let appUnavailableMessage = "Open Universal Like Button to connect Safari."
    public static let timedOutMessage =
        "The Universal Like Button application did not answer in time. What was asked may not have been done."

    private static let ioQueue = DispatchQueue(
        label: "safari-bridge-client",
        qos: .userInitiated,
        attributes: .concurrent
    )

    public let socketURL: URL
    public let timeoutSeconds: Int

    public init(socketURL: URL, timeoutSeconds: Int = SafariBridgeClient.defaultTimeoutSeconds) {
        self.socketURL = socketURL.standardizedFileURL
        self.timeoutSeconds = max(1, timeoutSeconds)
    }

    public func send(message: Any?, isolation: isolated (any Actor)? = #isolation) async -> [String: Any] {
        guard let object = message as? [String: Any],
              JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object)
        else {
            return ["ok": false, "error": NativeMessageTransport.unreadableRequestMessage]
        }
        let reply = await send(data: data)
        return (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any]
            ?? ["ok": false, "error": "The application could not encode a reply."]
    }

    public func send(data: Data) async -> Data {
        guard !data.isEmpty, data.count <= NativeMessageTransport.maximumMessageSize else {
            return Self.encodeFailure(NativeMessageTransport.unreadableRequestMessage, flag: nil)
        }
        let socketURL = self.socketURL
        let timeoutSeconds = self.timeoutSeconds
        return await withCheckedContinuation { continuation in
            Self.ioQueue.async {
                let reply = Self.sendSynchronously(data: data, socketURL: socketURL, timeoutSeconds: timeoutSeconds)
                continuation.resume(returning: reply)
            }
        }
    }

    private static func sendSynchronously(data: Data, socketURL: URL, timeoutSeconds: Int) -> Data {
        guard var address = SafariBridgeLocation.unixSocketAddress(for: socketURL) else {
            return encodeFailure(appUnavailableMessage, flag: "notConnected")
        }
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return encodeFailure(appUnavailableMessage, flag: "notConnected")
        }
        defer { Darwin.close(fd) }
        SafariBridgeWire.configureClientSocket(fd, timeoutSeconds: timeoutSeconds)

        let connectResult = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else {
            return encodeFailure(appUnavailableMessage, flag: "notConnected")
        }
        guard SafariBridgeWire.writeFrame(data, to: fd),
              let reply = SafariBridgeWire.readFrame(from: fd, maximumSize: NativeMessageTransport.maximumReplySize)
        else {
            return encodeFailure(timedOutMessage, flag: "outcomeUnknown")
        }
        return reply
    }

    private static func encodeFailure(_ message: String, flag: String?) -> Data {
        var reply: [String: Any] = ["ok": false, "error": message]
        if let flag { reply[flag] = true }
        return (try? JSONSerialization.data(withJSONObject: reply))
            ?? Data("{\"ok\":false,\"notConnected\":true,\"error\":\"Open Universal Like Button to connect Safari.\"}".utf8)
    }
}

package enum SafariBridgeWire {
    package static func configureClientSocket(_ fd: Int32, timeoutSeconds: Int) {
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    package static func writeFrame(_ payload: Data, to fd: Int32) -> Bool {
        var length = UInt32(payload.count).littleEndian
        let header = withUnsafeBytes(of: &length) { Data($0) }
        return writeAll(header, to: fd) && writeAll(payload, to: fd)
    }

    package static func readFrame(from fd: Int32, maximumSize: Int) -> Data? {
        guard let header = readExact(4, from: fd) else { return nil }
        let length = header.withUnsafeBytes { raw -> Int in
            Int(UInt32(littleEndian: raw.load(as: UInt32.self)))
        }
        guard length > 0, length <= maximumSize else { return nil }
        return readExact(length, from: fd)
    }

    private static func writeAll(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return data.isEmpty }
            var written = 0
            while written < raw.count {
                let count = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if count < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if count == 0 { return false }
                written += count
            }
            return true
        }
    }

    private static func readExact(_ count: Int, from fd: Int32) -> Data? {
        var buffer = Data(count: count)
        let succeeded = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return count == 0 }
            var total = 0
            while total < count {
                let n = Darwin.read(fd, base.advanced(by: total), count - total)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                total += n
            }
            return true
        }
        return succeeded ? buffer : nil
    }
}
#endif
