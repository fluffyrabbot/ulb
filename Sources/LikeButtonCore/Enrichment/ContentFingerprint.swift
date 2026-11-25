import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Low-overhead POSIX stat fingerprint used to detect unchanged files, content rewrites,
/// and extended-attribute metadata updates (`ctimeNs`).
public struct FileStatFingerprint: Sendable, Equatable {
    public let deviceID: Int64
    public let inode: Int64
    public let fileSize: Int64
    public let mtimeNs: Int64
    public let ctimeNs: Int64

    public init(deviceID: Int64, inode: Int64, fileSize: Int64, mtimeNs: Int64, ctimeNs: Int64) {
        self.deviceID = deviceID
        self.inode = inode
        self.fileSize = fileSize
        self.mtimeNs = mtimeNs
        self.ctimeNs = ctimeNs
    }

    public static func of(_ url: URL) -> FileStatFingerprint? {
        #if os(Windows)
        return nil
        #else
        url.withUnsafeFileSystemRepresentation { path -> FileStatFingerprint? in
            guard let path else { return nil }
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            #if canImport(Darwin)
            let mtime = info.st_mtimespec
            let ctime = info.st_ctimespec
            #else
            let mtime = info.st_mtim
            let ctime = info.st_ctim
            #endif
            let mtimeNs = Int64(mtime.tv_sec) &* 1_000_000_000 &+ Int64(mtime.tv_nsec)
            let ctimeNs = Int64(ctime.tv_sec) &* 1_000_000_000 &+ Int64(ctime.tv_nsec)
            return FileStatFingerprint(
                deviceID: Int64(info.st_dev),
                inode: Int64(info.st_ino),
                fileSize: Int64(info.st_size),
                mtimeNs: mtimeNs,
                ctimeNs: ctimeNs
            )
        }
        #endif
    }
}

/// Content-addressing helper: hashes full files up to 16 MB and samples head/middle/tail
/// chunks plus file size for large media files.
public enum ContentFingerprint: Sendable {
    public static let fullHashByteLimit: Int64 = 16 * 1024 * 1024
    public static let sampleChunkBytes: Int = 64 * 1024

    public static func sha256Hex(of fileURL: URL) throws -> String {
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path(percentEncoded: false))
        let fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        #if canImport(CryptoKit)
        var hasher = SHA256()
        func feed(_ data: Data) {
            hasher.update(data: data)
        }
        func finalizeHex() -> String {
            hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }
        #else
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func feed(_ data: Data) {
            for byte in data {
                hash ^= UInt64(byte)
                hash &*= 0x0000_0100_0000_01b3
            }
        }
        func finalizeHex() -> String {
            let hex = String(hash, radix: 16, uppercase: false)
            return String(repeating: "0", count: max(0, 16 - hex.count)) + hex
        }
        #endif

        if fileSize <= fullHashByteLimit {
            while true {
                let chunk = try handle.read(upToCount: sampleChunkBytes) ?? Data()
                if chunk.isEmpty { break }
                feed(chunk)
            }
            return finalizeHex()
        }

        var littleEndianSize = fileSize.littleEndian
        withUnsafeBytes(of: &littleEndianSize) { raw in
            feed(Data(raw))
        }
        let sampleSize = UInt64(sampleChunkBytes)
        let offsets: [UInt64] = [
            0,
            UInt64(max(0, fileSize / 2 - Int64(sampleChunkBytes / 2))),
            UInt64(max(0, fileSize - Int64(sampleChunkBytes))),
        ]
        for offset in offsets {
            try handle.seek(toOffset: offset)
            if let chunk = try handle.read(upToCount: Int(sampleSize)), !chunk.isEmpty {
                feed(chunk)
            }
        }
        return finalizeHex()
    }
}
