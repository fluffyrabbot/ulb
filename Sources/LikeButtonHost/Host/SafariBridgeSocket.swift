// SPDX-License-Identifier: MIT

#if os(macOS)
import Darwin
import Dispatch
import Foundation
import LikeButtonCore
import SafariBridgeTransport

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
    public static let defaultTimeoutSeconds = SafariBridgeClient.defaultTimeoutSeconds
    public static let maximumConcurrentConnections = 8

    private let socketURL: URL
    private let bridge: SafariWebExtensionBridge
    private let timeoutSeconds: Int
    private let ioQueue = DispatchQueue(
        label: "\(StoreLocation.reverseDomainName).safari-bridge-server",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let condition = NSCondition()
    private var listenFD: Int32 = -1
    private var boundInode: ino_t?
    private var activeConnections = 0
    private var stopped = false

    public init(
        socketURL: URL,
        bridge: SafariWebExtensionBridge,
        timeoutSeconds: Int = SafariBridgeServer.defaultTimeoutSeconds
    ) {
        self.socketURL = socketURL.standardizedFileURL
        self.bridge = bridge
        self.timeoutSeconds = max(1, timeoutSeconds)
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

        condition.withLock {
            listenFD = fd
            boundInode = inode
            stopped = false
        }

        let thread = Thread { [weak self] in
            self?.acceptLoop(listenFD: fd)
        }
        thread.name = "ulb.safari-bridge"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    public func stop() {
        let (fd, inode) = condition.withLock { () -> (Int32, ino_t?) in
            stopped = true
            let currentFD = listenFD
            let currentInode = boundInode
            listenFD = -1
            boundInode = nil
            condition.broadcast()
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

    private func releaseConnection() {
        condition.withLock {
            activeConnections = max(0, activeConnections - 1)
            condition.signal()
        }
    }

    private func acceptLoop(listenFD: Int32) {
        let expectedUID = geteuid()
        while true {
            let isStopped = condition.withLock { stopped }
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

            SafariBridgeWire.configureClientSocket(clientFD, timeoutSeconds: timeoutSeconds)
            let acquired = condition.withLock { () -> Bool in
                while activeConnections >= Self.maximumConcurrentConnections && !stopped {
                    condition.wait()
                }
                guard !stopped else { return false }
                activeConnections += 1
                return true
            }
            guard acquired else {
                Darwin.close(clientFD)
                return
            }

            let bridge = self.bridge
            let ioQueue = self.ioQueue
            let release: @Sendable () -> Void = { self.releaseConnection() }
            ioQueue.async {
                guard let requestData = SafariBridgeWire.readFrame(
                    from: clientFD,
                    maximumSize: NativeMessageTransport.maximumMessageSize
                ) else {
                    Darwin.close(clientFD)
                    release()
                    return
                }
                Task(priority: .userInitiated) {
                    let replyData = await bridge.handle(data: requestData)
                    ioQueue.async {
                        _ = SafariBridgeWire.writeFrame(replyData, to: clientFD)
                        Darwin.close(clientFD)
                        release()
                    }
                }
            }
        }
    }
}
#endif
