// SPDX-License-Identifier: MIT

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
#if os(Windows)
import CWindowsSystem
#endif

/// A named value a file system keeps on a file or folder beside its contents. It
/// follows the file when the file is renamed, or moved within its volume.
///
/// Linux keeps the attributes a person's own programs set in the `user` namespace, so
/// a name is given the `user.` prefix there. On Windows an attribute is a named stream
/// of the file, which NTFS keeps and its other file systems do not. A link is never
/// followed: the attribute is the one on the file named.
enum ExtendedAttribute {
    /// Why an attribute was not set.
    enum Failure: Error, Equatable {
        /// The file system keeps no attributes, or has no room for this one.
        case lackOfRoom
        /// Any other failure, by the number the platform gives it.
        case other(Int32)
    }

    /// The largest value read or written. A record is a few hundred bytes; more is not one of ours.
    static let maximumSize = 1024 * 1024
    private static let fastBufferSize = 4096

    /// The name as this platform's file systems take it.
    static func platformName(_ name: String) -> String {
        #if os(Linux) || os(Android)
        "user.\(name)"
        #else
        name
        #endif
    }

    static func set(_ name: String, to data: Data, on file: URL) throws {
        guard data.count <= maximumSize else { throw Failure.lackOfRoom }
        let name = platformName(name)
        #if os(Windows)
        let status = data.withUnsafeBytes { bytes in
            file.withWindowsPath { path in
                name.withCString(encodedAs: UTF16.self) { name in
                    windows_write_stream(path, name, bytes.baseAddress, UInt32(bytes.count))
                }
            }
        }
        switch status {
        case 0: return
        case WINDOWS_SYSTEM_UNSUPPORTED, WINDOWS_SYSTEM_NO_ROOM: throw Failure.lackOfRoom
        default: throw Failure.other(status)
        }
        #else
        let descriptor: Int32
        do { descriptor = try VerifiedPath.openFile(file, allowDirectory: true) }
        catch let error as POSIXError { throw Failure.other(error.code.rawValue) }
        defer { close(descriptor) }
        let result = data.withUnsafeBytes { bytes in
            #if canImport(Darwin)
            fsetxattr(descriptor, name, bytes.baseAddress, bytes.count, 0, 0)
            #else
            fsetxattr(descriptor, name, bytes.baseAddress, bytes.count, 0)
            #endif
        }
        guard result != 0 else { return }
        let number = errno
        // Linux gives the first two one number, so they are compared as numbers.
        throw [ENOTSUP, EOPNOTSUPP, ENOSPC, E2BIG, ERANGE].contains(number) ? Failure.lackOfRoom : Failure.other(number)
        #endif
    }

    /// The value of an attribute, or nil when the file has none of that name.
    static func value(_ name: String, of file: URL) -> Data? {
        let name = platformName(name)
        #if os(Windows)
        return file.withWindowsPath { path in
            name.withCString(encodedAs: UTF16.self) { name -> Data? in
                withUnsafeTemporaryAllocation(of: UInt8.self, capacity: fastBufferSize) { buffer -> Data? in
                    let size = windows_read_stream(path, name, buffer.baseAddress, UInt32(fastBufferSize))
                    guard size >= 0, size <= Int64(maximumSize) else { return nil }
                    if size <= Int64(fastBufferSize), let baseAddress = buffer.baseAddress {
                        return Data(bytes: baseAddress, count: Int(size))
                    }
                    var data = Data(count: Int(size))
                    let read = data.withUnsafeMutableBytes { windows_read_stream(path, name, $0.baseAddress, UInt32(size)) }
                    return read == size ? data : nil
                }
            }
        }
        #else
        guard let descriptor = try? VerifiedPath.openFile(file, allowDirectory: true) else { return nil }
        defer { close(descriptor) }
        do {
            func read(into buffer: UnsafeMutableRawPointer?, _ size: Int) -> Int {
                #if canImport(Darwin)
                fgetxattr(descriptor, name, buffer, size, 0, 0)
                #else
                fgetxattr(descriptor, name, buffer, size)
                #endif
            }
            return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: fastBufferSize) { buffer -> Data? in
                let count = read(into: buffer.baseAddress, fastBufferSize)
                if count >= 0, let baseAddress = buffer.baseAddress {
                    return Data(bytes: baseAddress, count: count)
                }
                guard errno == ERANGE else { return nil }
                let size = read(into: nil, 0)
                guard size >= 0, size <= maximumSize else { return nil }
                var data = Data(count: size)
                let fullCount = data.withUnsafeMutableBytes { read(into: $0.baseAddress, size) }
                return fullCount == size ? data : nil
            }
        }
        #endif
    }

    /// Copies named extended attributes from `source` (and any descendants) onto `copy`
    /// on platforms where `FileManager.copyItem` does not preserve attributes automatically.
    /// Attributes listed in `requiredNames` fail closed on `lackOfRoom` so canonical records
    /// are never silently dropped during cross-volume relocation before source cleanup.
    static func copyPreservedAttributes(
        named names: [String],
        requiredNames: Set<String> = [StoreCodec.recordAttributeName],
        from source: URL,
        to copy: URL
    ) throws {
        #if !canImport(Darwin)
        var pairs = [(source, copy)]
        if let enumerator = FileManager.default.enumerator(atPath: source.path(percentEncoded: false)) {
            while let relative = enumerator.nextObject() as? String {
                pairs.append((source.appending(path: relative), copy.appending(path: relative)))
            }
        }
        for (from, to) in pairs {
            for name in names {
                guard let value = value(name, of: from) else { continue }
                do {
                    try set(name, to: value, on: to)
                } catch Failure.lackOfRoom where !requiredNames.contains(name) {
                    continue
                }
            }
        }
        #endif
    }
}

/// The web addresses a file came from, kept on the file where the platform's own
/// programs keep them, so its file manager and search show them.
///
/// On Apple platforms this is the attribute the Finder shows as "Where from", a
/// property list of addresses, as browsers write on what they download. On Linux it is
/// the two attributes freedesktop.org names for the same purpose: the address of the
/// content, and that of the page that referred to it. On Windows it is the stream
/// browsers write on a download, which holds the same two addresses and marks the file
/// as come from the internet, so Windows warns before it runs a program so marked.
enum WhereFrom {
    #if canImport(Darwin)
    static let attributeName = "com.apple.metadata:kMDItemWhereFroms"
    #elseif os(Windows)
    static let streamName = "Zone.Identifier"
    #else
    static let originAttributeName = "xdg.origin.url"
    static let referrerAttributeName = "xdg.referrer.url"
    #endif
    /// The number of the zone Windows calls the internet.
    static let internetZone = 3

    /// The names of the attributes the addresses are kept in on this platform.
    static var attributeNames: [String] {
        #if canImport(Darwin)
        [attributeName]
        #elseif os(Windows)
        [streamName]
        #else
        [originAttributeName, referrerAttributeName]
        #endif
    }

    /// Records up to two addresses: the content's own, then its page's.
    static func write(_ addresses: [String], on file: URL) throws {
        #if canImport(Darwin)
        let list = try PropertyListSerialization.data(fromPropertyList: addresses, format: .binary, options: 0)
        try ExtendedAttribute.set(attributeName, to: list, on: file)
        #elseif os(Windows)
        try ExtendedAttribute.set(streamName, to: Data(zoneIdentifier(addresses).utf8), on: file)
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
        #elseif os(Windows)
        return ExtendedAttribute.value(streamName, of: file)
            .map { addresses(inZoneIdentifier: String(decoding: $0, as: UTF8.self)) } ?? []
        #else
        return [originAttributeName, referrerAttributeName].compactMap { name in
            ExtendedAttribute.value(name, of: file).flatMap { String(data: $0, encoding: .utf8) }
        }
        #endif
    }

    /// What Windows keeps on a file that came from the internet: the zone it came from,
    /// then the page that referred to it and the address of the content itself.
    static func zoneIdentifier(_ addresses: [String]) -> String {
        guard addresses.allSatisfy({ $0.rangeOfCharacter(from: .controlCharacters) == nil }) else { return "" }
        var lines = ["[ZoneTransfer]", "ZoneId=\(internetZone)"]
        if let page = addresses.dropFirst().first { lines.append("ReferrerUrl=\(page)") }
        if let content = addresses.first { lines.append("HostUrl=\(content)") }
        return lines.map { "\($0)\r\n" }.joined()
    }

    /// The addresses such a record holds: the content's own, then its page's.
    static func addresses(inZoneIdentifier text: String) -> [String] {
        [
            INIParser.value(forKey: "HostUrl", inSection: "ZoneTransfer", of: text),
            INIParser.value(forKey: "ReferrerUrl", inSection: "ZoneTransfer", of: text),
        ].compactMap { $0 }
    }
}
