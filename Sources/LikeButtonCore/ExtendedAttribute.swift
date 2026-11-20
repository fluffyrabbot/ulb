import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
#if canImport(CLinuxFileSystem)
import CLinuxFileSystem
#endif

/// A named value a file system keeps on a file or folder beside its contents. It
/// follows the file when the file is renamed, or moved within its volume.
///
/// Linux keeps the attributes a person's own programs set in the `user` namespace, so
/// a name is given the `user.` prefix there. A link is never followed: the attribute
/// is the one on the file named.
enum ExtendedAttribute {
    /// The name as this platform's file systems take it.
    static func platformName(_ name: String) -> String {
        #if os(Linux) || os(Android)
        "user.\(name)"
        #else
        name
        #endif
    }

    static func set(_ name: String, to data: Data, on file: URL) throws {
        let name = platformName(name)
        let result = data.withUnsafeBytes { bytes in
            file.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { return -1 }
                #if canImport(Darwin)
                return setxattr(path, name, bytes.baseAddress, bytes.count, 0, XATTR_NOFOLLOW)
                #else
                return lsetxattr(path, name, bytes.baseAddress, bytes.count, 0)
                #endif
            }
        }
        if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// The value of an attribute, or nil when the file has none of that name.
    static func value(_ name: String, of file: URL) -> Data? {
        let name = platformName(name)
        return file.withUnsafeFileSystemRepresentation { path -> Data? in
            guard let path else { return nil }
            func read(into buffer: UnsafeMutableRawPointer?, _ size: Int) -> Int {
                #if canImport(Darwin)
                getxattr(path, name, buffer, size, 0, XATTR_NOFOLLOW)
                #else
                lgetxattr(path, name, buffer, size)
                #endif
            }
            let size = read(into: nil, 0)
            guard size >= 0 else { return nil }
            var data = Data(count: size)
            let count = data.withUnsafeMutableBytes { read(into: $0.baseAddress, size) }
            return count == size ? data : nil
        }
    }

    /// Whether an error from `set` means the file system keeps no attributes, or has no
    /// room for this one, as opposed to a failure to write.
    static func isLackOfRoom(_ error: POSIXError) -> Bool {
        // Compared as numbers: Linux gives the first two one number, so it names only one.
        [ENOTSUP, EOPNOTSUPP, ENOSPC, E2BIG, ERANGE].contains(error.code.rawValue)
    }
}

/// The web addresses a file came from, kept on the file where the platform's own
/// programs keep them, so its file manager and search show them.
///
/// On Apple platforms this is the attribute the Finder shows as "Where from", a
/// property list of addresses, as browsers write on what they download. On Linux it is
/// the two attributes freedesktop.org names for the same purpose: the address of the
/// content, and that of the page that referred to it.
enum WhereFrom {
    #if canImport(Darwin)
    static let attributeName = "com.apple.metadata:kMDItemWhereFroms"
    #else
    static let originAttributeName = "xdg.origin.url"
    static let referrerAttributeName = "xdg.referrer.url"
    #endif

    /// Records up to two addresses: the content's own, then its page's.
    static func write(_ addresses: [String], on file: URL) throws {
        #if canImport(Darwin)
        let list = try PropertyListSerialization.data(fromPropertyList: addresses, format: .binary, options: 0)
        try ExtendedAttribute.set(attributeName, to: list, on: file)
        #else
        for (name, address) in zip([originAttributeName, referrerAttributeName], addresses) {
            try ExtendedAttribute.set(name, to: Data(address.utf8), on: file)
        }
        #endif
    }

    /// The addresses recorded on a file, in the order `write` takes them.
    static func addresses(of file: URL) -> [String] {
        #if canImport(Darwin)
        return ExtendedAttribute.value(attributeName, of: file)
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String] } ?? []
        #else
        return [originAttributeName, referrerAttributeName].compactMap { name in
            ExtendedAttribute.value(name, of: file).flatMap { String(data: $0, encoding: .utf8) }
        }
        #endif
    }
}
