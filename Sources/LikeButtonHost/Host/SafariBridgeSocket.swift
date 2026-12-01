// SPDX-License-Identifier: MIT

#if os(macOS)
import Darwin
import Foundation
import LikeButtonCore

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

    static func unixSocketAddress(for url: URL) -> sockaddr_un? {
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

/// Errors raised while starting `SafariBridgeServer`.
public enum SafariBridgeError: Error, Sendable {
    case invalidSocketPath
    case socketFailed(Int32)
    case bindFailed(Int32)
    case listenFailed(Int32)
}

/// Hosts a same-UID owner-only `AF_UNIX` socket inside the App Group container so the
/// sandboxed Safari Web Extension can forward length-prefixed native JSON messages to the
/// running macOS application.
public final class SafariBridgeServer: @unchecked Sendable {
    private let socketURL: URL
    private let bridge: SafariWebExtensionBridge
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var boundInode: ino_t?
    private var stopped = false

    public init(socketURL: URL, bridge: SafariWebExtensionBridge) {
        self.socketURL = socketURL.standardizedFileURL
        self.bridge = bridge
    }

    deinit {
        stop()
    }

    public func start() throws {
        guard var address = SafariBridgeLocation.unixSocketAddress(for: socketURL) else {
            throw SafariBridgeError.invalidSocketPath
        }
        let parent = socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parent,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        // Remove a stale socket node only when lstat confirms it is already a socket.
        let path = socketURL.path(percentEncoded: false)
        var existing = stat()
        if lstat(path, &existing) == 0, (existing.st_mode & S_IFMT) == S_IFSOCK {
            _ = unlink(path)
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw SafariBridgeError.socketFailed(errno)
        }
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let bindResult = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw SafariBridgeError.bindFailed(err)
        }
        _ = chmod(path, 0o600)

        var boundStat = stat()
        let inode: ino_t? = lstat(path, &boundStat) == 0 ? boundStat.st_ino : nil

        guard Darwin.listen(fd, 16) == 0 else {
            let err = errno
            Darwin.close(fd)
            _ = unlink(path)
            throw SafariBridgeError.listenFailed(err)
        }

        lock.withLock {
            listenFD = fd
            boundInode = inode
            stopped = false
        }

        let thread = Thread { [weak self] in
            self?.acceptLoop(listenFD: fd)
        }
        thread.name = "ulb.safari-bridge"
        thread.start()
    }

    public func stop() {
        let (fd, inode) = lock.withLock { () -> (Int32, ino_t?) in
            stopped = true
            let currentFD = listenFD
            let currentInode = boundInode
            listenFD = -1
            boundInode = nil
            return (currentFD, currentInode)
        }
        if fd >= 0 {
            _ = Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
        if let inode {
            let path = socketURL.path(percentEncoded: false)
            var current = stat()
            if lstat(path, &current) == 0,
               (current.st_mode & S_IFMT) == S_IFSOCK,
               current.st_ino == inode
            {
                _ = unlink(path)
            }
        }
    }

    private func acceptLoop(listenFD: Int32) {
        let expectedUID = geteuid()
        while true {
            let isStopped = lock.withLock { stopped }
            if isStopped { return }

            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                return
            }

            var peerUID: uid_t = 0
            var peerGID: gid_t = 0
            guard getpeereid(clientFD, &peerUID, &peerGID) == 0, peerUID == expectedUID else {
                Darwin.close(clientFD)
                continue
            }

            SafariBridgeWire.configureClientSocket(clientFD, timeoutSeconds: 30)
            let bridge = self.bridge
            Task.detached(priority: .userInitiated) {
                defer { Darwin.close(clientFD) }
                guard let requestData = SafariBridgeWire.readFrame(
                    from: clientFD,
                    maximumSize: NativeMessageFraming.maximumMessageSize
                ) else {
                    return
                }
                let replyData = await bridge.handle(data: requestData)
                _ = SafariBridgeWire.writeFrame(replyData, to: clientFD)
            }
        }
    }
}

/// Connects from the sandboxed macOS Safari Web Extension to the running containing app's
/// `SafariBridgeServer` socket.
public struct SafariBridgeClient: Sendable {
    public static let appUnavailableMessage = "Open Universal Like Button to connect Safari."

    public let socketURL: URL
    public let timeoutSeconds: Int

    public init(socketURL: URL, timeoutSeconds: Int = 30) {
        self.socketURL = socketURL.standardizedFileURL
        self.timeoutSeconds = max(1, timeoutSeconds)
    }

    public func send(message: Any?, isolation: isolated (any Actor)? = #isolation) async -> [String: Any] {
        guard let object = message as? [String: Any],
              JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object)
        else {
            return ["ok": false, "error": BrowserRequestError.unreadable.message]
        }
        let reply = await send(data: data)
        return (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any]
            ?? ["ok": false, "error": "The application could not encode a reply."]
    }

    public func send(data: Data) async -> Data {
        guard !data.isEmpty, data.count <= NativeMessageFraming.maximumMessageSize else {
            return BrowserRequestDispatcher.encode(.failure(.unreadable), maximumSize: NativeMessageFraming.maximumReplySize)
        }
        let socketURL = self.socketURL
        let timeoutSeconds = self.timeoutSeconds
        return await Task.detached(priority: .userInitiated) {
            Self.sendSynchronously(data: data, socketURL: socketURL, timeoutSeconds: timeoutSeconds)
        }.value
    }

    private static func sendSynchronously(data: Data, socketURL: URL, timeoutSeconds: Int) -> Data {
        guard var address = SafariBridgeLocation.unixSocketAddress(for: socketURL) else {
            return encodeError(appUnavailableMessage)
        }
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return encodeError(appUnavailableMessage)
        }
        defer { Darwin.close(fd) }
        SafariBridgeWire.configureClientSocket(fd, timeoutSeconds: timeoutSeconds)

        let connectResult = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else {
            return encodeError(appUnavailableMessage)
        }
        guard SafariBridgeWire.writeFrame(data, to: fd),
              let reply = SafariBridgeWire.readFrame(from: fd, maximumSize: NativeMessageFraming.maximumReplySize)
        else {
            return encodeError(appUnavailableMessage)
        }
        return reply
    }

    private static func encodeError(_ message: String) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["ok": false, "error": message]))
            ?? Data("{\"ok\":false,\"error\":\"Open Universal Like Button to connect Safari.\"}".utf8)
    }
}

private enum SafariBridgeWire {
    static func configureClientSocket(_ fd: Int32, timeoutSeconds: Int) {
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    static func writeFrame(_ payload: Data, to fd: Int32) -> Bool {
        var length = UInt32(payload.count).littleEndian
        let header = withUnsafeBytes(of: &length) { Data($0) }
        return writeAll(header, to: fd) && writeAll(payload, to: fd)
    }

    static func readFrame(from fd: Int32, maximumSize: Int) -> Data? {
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
