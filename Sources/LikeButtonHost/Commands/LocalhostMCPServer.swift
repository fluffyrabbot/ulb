// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The socket type of a TCP connection, as `socket` takes it. The C library of GNU
/// declares it as an enumeration; the others declare a number.
#if canImport(Glibc)
let streamSocketType = Int32(SOCK_STREAM.rawValue)
#elseif !os(Windows)
let streamSocketType = SOCK_STREAM
#endif

/// Hardened warm Streamable HTTP MCP server bound strictly to `127.0.0.1` (loopback only).
///
/// Security invariants enforced before any archive access:
/// 1. Binds exclusively to `INADDR_LOOPBACK` (`127.0.0.1`), never wildcard interfaces.
/// 2. Rejects any request whose `Host` header is missing or not `127.0.0.1[:port]` / `localhost[:port]`
///    (prevents DNS-rebinding attacks from external origins).
/// 3. Rejects any cross-origin `Origin` header (`403 Forbidden`) and never emits wildcard CORS headers.
/// 4. Requires a valid per-client `Authorization: Bearer <token>` verified via `ContextPackProviding`
///    and binds every request strictly to the token's deny-by-default `MCPContextPack`.
/// 5. Enforces bounded header (16 KiB) and JSON-RPC body (2 MiB) caps plus socket timeouts.
package final class LocalhostMCPServer: @unchecked Sendable {
    package enum ServerError: Error, LocalizedError, Sendable {
        case unsupportedPlatform
        case bindFailed(Int32)
        case listenFailed(Int32)

        package var errorDescription: String? {
            switch self {
            case .unsupportedPlatform:
                "The warm localhost MCP HTTP server is not supported on this platform."
            case .bindFailed(let code):
                "Could not bind localhost MCP server on 127.0.0.1 (errno \(code))."
            case .listenFailed(let code):
                "Could not listen on localhost MCP socket (errno \(code))."
            }
        }
    }

    private static let maximumHeaderBytes = 16 * 1024
    private static let maximumBodyBytes = 2 * 1024 * 1024
    private static let maximumConcurrentConnections = 8
    private static let workerPermitWaitSeconds = 0.25
    private static let maximumRequestDurationSeconds: TimeInterval = 10.0
    private static let snapshotCacheTTL: Duration = .milliseconds(1500)

    private struct CachedSnapshotKey: Equatable {
        let storeRootPath: String
        let storeIdentity: StoreID?
        let mountedGenerations: [RootBindingID: UInt64]
        let directoryFingerprints: [String: SnapshotEntryCache.FileFingerprint]
    }

    private struct CachedSnapshotEntry {
        let key: CachedSnapshotKey
        let snapshot: StoreSnapshot
        let expiresAt: ContinuousClock.Instant
    }

    private let resolveStore: @Sendable () throws -> (store: ItemStore, isStoreMissing: Bool)
    private let version: String
    private let capabilities: ProCapabilities
    private let requestedPort: UInt16
    private let lock = NSLock()
    private let stopCondition = NSCondition()
    private let snapshotLock = NSLock()
    private let workerQueue = DispatchQueue(
        label: "com.memorysynchub.ulb.localhost-mcp.workers",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let connectionSlots = DispatchSemaphore(value: LocalhostMCPServer.maximumConcurrentConnections)
    private var cachedSnapshot: CachedSnapshotEntry?
    private var listenFD: Int32 = -1
    private var isStopped = false
    private var acceptThread: Thread?
    private var _boundPort: UInt16 = 0

    package var boundPort: UInt16 {
        lock.withLock { _boundPort }
    }

    package var isRunning: Bool {
        lock.withLock { listenFD >= 0 && !isStopped }
    }

    package init(
        resolveStore: @escaping @Sendable () throws -> (store: ItemStore, isStoreMissing: Bool),
        version: String,
        capabilities: ProCapabilities,
        port: UInt16 = WarmMCPServerConfiguration.defaultPort
    ) {
        self.resolveStore = resolveStore
        self.version = version
        self.capabilities = capabilities
        self.requestedPort = port
    }

    deinit {
        stop()
    }

    /// Binds to `127.0.0.1:<port>` (`port == 0` chooses an ephemeral port) and starts serving
    /// on a dedicated background POSIX thread.
    package func start() throws {
        #if os(Windows)
        throw ServerError.unsupportedPlatform
        #else
        try lock.withLock {
            guard listenFD < 0 else { return }
            isStopped = false

            let fd = socket(AF_INET, streamSocketType, 0)
            guard fd >= 0 else {
                throw ServerError.bindFailed(errno)
            }

            var reuse: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
            #if canImport(Darwin)
            var noSigPipe: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            #endif

            var addr = sockaddr_in()
            #if canImport(Darwin)
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            #endif
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = requestedPort.bigEndian
            addr.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)

            let bindResult = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bindResult == 0 else {
                let code = errno
                close(fd)
                throw ServerError.bindFailed(code)
            }

            guard listen(fd, 16) == 0 else {
                let code = errno
                close(fd)
                throw ServerError.listenFailed(code)
            }

            var actualAddr = sockaddr_in()
            var actualLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &actualAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    getsockname(fd, sockPtr, &actualLen)
                }
            }
            _boundPort = UInt16(bigEndian: actualAddr.sin_port)
            listenFD = fd

            let thread = Thread { [weak self] in
                self?.acceptLoop(listeningDescriptor: fd)
            }
            thread.name = "com.memorysynchub.ulb.localhost-mcp"
            acceptThread = thread
            thread.start()
        }
        #endif
    }

    /// Stops accepting new connections and closes the listening socket immediately.
    package func stop() {
        #if !os(Windows)
        let fdToClose: Int32 = lock.withLock {
            isStopped = true
            let fd = listenFD
            listenFD = -1
            _boundPort = 0
            return fd
        }
        if fdToClose >= 0 {
            _ = shutdown(fdToClose, Int32(SHUT_RDWR))
            close(fdToClose)
        }
        snapshotLock.withLock { cachedSnapshot = nil }
        stopCondition.lock()
        stopCondition.broadcast()
        stopCondition.unlock()
        #endif
    }

    /// Returns a generation- and directory-fingerprint-validated raw `StoreSnapshot` reused
    /// briefly across concurrent warm HTTP requests. Per-request Context Pack scoping is
    /// still applied independently by `ModelContextServer` on every request.
    private func sharedSnapshot(for store: ItemStore) -> StoreSnapshot {
        let key = Self.snapshotCacheKey(for: store)
        let now = ContinuousClock.now
        if let hit = snapshotLock.withLock({ () -> StoreSnapshot? in
            guard let cached = cachedSnapshot, cached.key == key, cached.expiresAt > now else {
                return nil
            }
            return cached.snapshot
        }) {
            return hit
        }
        let fresh = store.snapshot()
        let expiresAt = ContinuousClock.now + Self.snapshotCacheTTL
        snapshotLock.withLock {
            cachedSnapshot = CachedSnapshotEntry(key: key, snapshot: fresh, expiresAt: expiresAt)
        }
        return fresh
    }

    private static func snapshotCacheKey(for store: ItemStore) -> CachedSnapshotKey {
        let rootPath = StoreLocation.comparablePath(of: store.rootDirectory.resolvingSymlinksInPath())
        var fingerprints: [String: SnapshotEntryCache.FileFingerprint] = [:]
        if let rootFP = SnapshotEntryCache.FileStat.of(store.rootDirectory)?.fingerprint {
            fingerprints["."] = rootFP
        }
        for reaction in store.reactions() {
            let folder = store.folder(of: reaction)
            if let fp = SnapshotEntryCache.FileStat.of(folder)?.fingerprint {
                fingerprints["r:\(reaction.folderName)"] = fp
            }
        }
        let mountedGenerations = store.mountedRootGenerations
        for binding in store.mountedBindings() {
            if let fp = SnapshotEntryCache.FileStat.of(binding.rootDirectory)?.fingerprint {
                fingerprints["m:\(binding.bindingID.rawValue)"] = fp
            }
        }
        return CachedSnapshotKey(
            storeRootPath: rootPath,
            storeIdentity: store.identity,
            mountedGenerations: mountedGenerations,
            directoryFingerprints: fingerprints
        )
    }

    /// Blocks the current thread until `stop()` is called (used by CLI `serve-mcp --http`).
    package func waitUntilStopped() {
        stopCondition.lock()
        defer { stopCondition.unlock() }
        while isRunning {
            stopCondition.wait()
        }
    }

    // MARK: - Connection Handling

    #if !os(Windows)
    private func acceptLoop(listeningDescriptor fd: Int32) {
        while true {
            var clientAddr = sockaddr_in()
            var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    accept(fd, sockPtr, &clientLen)
                }
            }
            if clientFD < 0 {
                if errno == EINTR { continue }
                if lock.withLock({ isStopped || listenFD < 0 }) { break }
                continue
            }
            let acquired = connectionSlots.wait(timeout: .now() + Self.workerPermitWaitSeconds)
            guard acquired == .success else {
                var shortTimeout = timeval(tv_sec: 1, tv_usec: 0)
                setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &shortTimeout, socklen_t(MemoryLayout<timeval>.size))
                #if canImport(Darwin)
                var noSigPipe: Int32 = 1
                setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
                #endif
                writeResponse(
                    clientFD,
                    status: 503,
                    reason: "Service Unavailable",
                    extraHeaders: ["Retry-After": "1"],
                    body: #"{"error":"Localhost MCP server is busy; retry shortly."}"#
                )
                close(clientFD)
                continue
            }
            workerQueue.async { [weak self] in
                guard let self else {
                    close(clientFD)
                    return
                }
                defer { self.connectionSlots.signal() }
                self.handleConnection(clientFD)
            }
        }
    }

    private func handleConnection(_ clientFD: Int32) {
        defer { close(clientFD) }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        #if canImport(Darwin)
        var noSigPipe: Int32 = 1
        setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        #endif

        guard let request = readHTTPRequest(from: clientFD) else {
            writeResponse(clientFD, status: 400, reason: "Bad Request", body: #"{"error":"Malformed or oversized HTTP request."}"#)
            return
        }

        let currentPort = boundPort

        // 1. Strict DNS-rebinding Host validation.
        guard let hostHeader = request.headers["host"]?.lowercased(),
              Self.isAllowedLoopbackHostHeader(hostHeader, port: currentPort)
        else {
            writeResponse(clientFD, status: 403, reason: "Forbidden", body: #"{"error":"Forbidden Host header (DNS rebinding protection)."}"#)
            return
        }

        // 2. Strict Origin validation (reject arbitrary browser cross-origin POSTs/preflights).
        if let originHeader = request.headers["origin"]?.lowercased(),
           !Self.isAllowedLoopbackOriginHeader(originHeader, port: currentPort)
        {
            writeResponse(clientFD, status: 403, reason: "Forbidden", body: #"{"error":"Forbidden Origin header."}"#)
            return
        }

        // 3. Method & Route checks.
        guard request.path == "/mcp" else {
            writeResponse(clientFD, status: 404, reason: "Not Found", body: #"{"error":"Endpoint not found. POST JSON-RPC 2.0 payloads to /mcp."}"#)
            return
        }
        guard request.method == "POST" else {
            writeResponse(clientFD, status: 405, reason: "Method Not Allowed", body: #"{"error":"Only POST /mcp is supported."}"#)
            return
        }

        // 4. Pro v2 capability check + per-client Bearer token authentication.
        guard capabilities.contextPacks.isAvailable else {
            writeResponse(clientFD, status: 403, reason: "Forbidden", body: #"{"error":"Warm localhost MCP requires an active Pro v2 license."}"#)
            return
        }

        guard let authHeader = request.headers["authorization"],
              authHeader.lowercased().hasPrefix("bearer ")
        else {
            recordAuthDenial(reason: "Missing Authorization Bearer header.")
            writeResponse(
                clientFD,
                status: 401,
                reason: "Unauthorized",
                extraHeaders: ["WWW-Authenticate": #"Bearer realm="ulb-mcp""#],
                body: #"{"error":"Missing Bearer token."}"#
            )
            return
        }

        let rawToken = String(authHeader.dropFirst("bearer ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let verified = capabilities.contextPacks.verifyBearerToken(rawToken) else {
            recordAuthDenial(reason: "Invalid or revoked Bearer token.")
            writeResponse(
                clientFD,
                status: 401,
                reason: "Unauthorized",
                extraHeaders: ["WWW-Authenticate": #"Bearer realm="ulb-mcp""#],
                body: #"{"error":"Invalid or revoked Bearer token."}"#
            )
            return
        }

        // 5. Resolve the one Context Pack the token was minted for, by its immutable identifier
        //    (never by its mutable name), and only for the store it was minted for. A pack
        //    deleted, or moved to another store, fails closed even if another pack took its name.
        guard let pack = capabilities.contextPacks.contextPack(id: verified.packID),
              pack.id == verified.packID,
              pack.isForStore(verified.storeID)
        else {
            recordAuthDenial(
                packName: verified.packName,
                clientLabel: verified.clientLabel,
                reason: "Bound Context Pack '\(verified.packName)' (\(verified.packID.uuidString.lowercased())) is no longer available for the store it was granted for."
            )
            writeResponse(
                clientFD,
                status: 403,
                reason: "Forbidden",
                body: #"{"error":"The Context Pack bound to this client token is unavailable."}"#
            )
            return
        }

        // 6. Delegate JSON-RPC 2.0 body directly to ModelContextServer bound by immutable UUID
        //    so stdio and HTTP share the exact same per-request fail-closed Context Pack resolution.
        let server = ModelContextServer(
            resolveStore: resolveStore,
            version: version,
            capabilities: capabilities,
            boundPackID: verified.packID,
            boundPackStoreID: verified.storeID,
            boundPackDisplayName: pack.name,
            transportLabel: "http-localhost",
            clientLabel: verified.clientLabel,
            provideSnapshot: { [weak self] store in
                self?.sharedSnapshot(for: store) ?? store.snapshot()
            }
        )
        if let reply = server.reply(to: request.body) {
            writeResponseData(clientFD, status: 200, reason: "OK", body: reply)
        } else {
            writeResponseData(clientFD, status: 202, reason: "Accepted", body: Data())
        }
    }

    private func recordAuthDenial(packName: String? = nil, clientLabel: String? = nil, reason: String) {
        let storePath = (try? resolveStore().store.rootDirectory.nativePath) ?? ""
        capabilities.contextPacks.recordAuditEntry(
            MCPAuditEntry(
                transport: "http-localhost",
                packName: packName,
                clientLabel: clientLabel,
                method: "http/auth",
                target: "POST /mcp",
                storePath: storePath,
                returnedItemCount: 0,
                redactionCount: 0,
                wasDenied: true,
                denialReason: reason
            )
        )
    }

    static func isAllowedLoopbackHostHeader(_ lowercasedHost: String, port: UInt16) -> Bool {
        let allowed: Set<String> = [
            "127.0.0.1:\(port)",
            "localhost:\(port)",
            "127.0.0.1",
            "localhost",
        ]
        return allowed.contains(lowercasedHost)
    }

    static func isAllowedLoopbackOriginHeader(_ lowercasedOrigin: String, port: UInt16) -> Bool {
        let allowed: Set<String> = [
            "http://127.0.0.1:\(port)",
            "http://localhost:\(port)",
        ]
        return allowed.contains(lowercasedOrigin)
    }

    private struct ParsedHTTPRequest {
        var method: String
        var path: String
        var headers: [String: String]
        var body: Data
    }

    private func readHTTPRequest(from fd: Int32) -> ParsedHTTPRequest? {
        let deadline = ContinuousClock.now + .milliseconds(Int(Self.maximumRequestDurationSeconds * 1000))

        func waitReadable() -> Bool {
            let remaining = deadline - ContinuousClock.now
            let components = remaining.components
            let remainingMs = components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000
            guard remainingMs > 0 else { return false }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let clampedMs = Int32(min(Int64(Int32.max), remainingMs))
            while true {
                let rc = poll(&pfd, 1, clampedMs)
                if rc > 0 { return (pfd.revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 }
                if rc == 0 { return false }
                if errno == EINTR {
                    let retryRemaining = deadline - ContinuousClock.now
                    let retryMs = retryRemaining.components.seconds * 1000
                        + retryRemaining.components.attoseconds / 1_000_000_000_000_000
                    if retryMs <= 0 { return false }
                    continue
                }
                return false
            }
        }

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let separator = Data([0x0D, 0x0A, 0x0D, 0x0A])
        var headerEndRange: Range<Data.Index>?

        while headerEndRange == nil {
            guard waitReadable() else { return nil }
            let n = recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { return nil }
            buffer.append(contentsOf: chunk[0..<n])
            if let range = buffer.range(of: separator) {
                headerEndRange = range
                break
            }
            if buffer.count > Self.maximumHeaderBytes { return nil }
        }

        guard let headerEnd = headerEndRange else { return nil }
        let headerData = buffer[..<headerEnd.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let path = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawTarget

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        if headers["transfer-encoding"] != nil {
            return nil
        }

        let contentLength: Int
        if let rawLength = headers["content-length"] {
            guard let parsed = Int(rawLength), parsed >= 0, parsed <= Self.maximumBodyBytes else { return nil }
            contentLength = parsed
        } else {
            contentLength = 0
        }

        var body = Data(buffer[headerEnd.upperBound...])
        while body.count < contentLength {
            guard waitReadable() else { return nil }
            let remaining = contentLength - body.count
            let toRead = min(remaining, chunk.count)
            let n = recv(fd, &chunk, toRead, 0)
            if n <= 0 { return nil }
            body.append(contentsOf: chunk[0..<n])
        }
        if body.count > contentLength {
            body = body.prefix(contentLength)
        }
        return ParsedHTTPRequest(method: method, path: path, headers: headers, body: body)
    }

    private func writeResponse(
        _ fd: Int32,
        status: Int,
        reason: String,
        extraHeaders: [String: String] = [:],
        body: String
    ) {
        writeResponseData(fd, status: status, reason: reason, extraHeaders: extraHeaders, body: Data(body.utf8))
    }

    private func writeResponseData(
        _ fd: Int32,
        status: Int,
        reason: String,
        extraHeaders: [String: String] = [:],
        body: Data
    ) {
        var headerLines = [
            "HTTP/1.1 \(status) \(reason)",
            "Content-Type: application/json; charset=utf-8",
            "Content-Length: \(body.count)",
            "Cache-Control: no-store",
            "X-Content-Type-Options: nosniff",
            "Connection: close",
        ]
        for (k, v) in extraHeaders.sorted(by: { $0.key < $1.key }) {
            headerLines.append("\(k): \(v)")
        }
        var response = Data((headerLines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        response.append(body)
        response.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var sent = 0
            while sent < rawBuffer.count {
                #if canImport(Darwin)
                let flags: Int32 = 0
                #else
                let flags: Int32 = Int32(MSG_NOSIGNAL)
                #endif
                let n = send(fd, base.advanced(by: sent), rawBuffer.count - sent, flags)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                sent += n
            }
        }
    }
    #endif
}
