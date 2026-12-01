// SPDX-License-Identifier: MIT

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A single bounded read. A short frame on a pipe must be delivered while the writer remains open.
package func readAvailableBytes(from handle: FileHandle, maximumCount: Int) throws -> Data? {
    guard maximumCount > 0, maximumCount <= 65_536 else { throw CocoaError(.fileReadTooLarge) }
    #if os(Windows)
    guard let data = try handle.read(upToCount: maximumCount), !data.isEmpty else { return nil }
    return data
    #else
    var bytes = [UInt8](repeating: 0, count: maximumCount)
    var count: Int
    repeat {
        count = read(handle.fileDescriptor, &bytes, maximumCount)
    } while count < 0 && errno == EINTR
    guard count >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    return count == 0 ? nil : Data(bytes.prefix(count))
    #endif
}
