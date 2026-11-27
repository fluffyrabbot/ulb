// SPDX-License-Identifier: MIT

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif os(Windows)
import CWindowsHost
#endif

/// A single bounded read. A short frame on a pipe must be delivered while the writer remains open.
package func readAvailableBytes(from handle: FileHandle, maximumCount: Int) throws -> Data? {
    guard maximumCount > 0, maximumCount <= 65_536 else { throw CocoaError(.fileReadTooLarge) }
    var bytes = [UInt8](repeating: 0, count: maximumCount)
    #if os(Windows)
    let count = Int(windows_read_available(handle.fileDescriptor, &bytes, UInt32(maximumCount)))
    guard count >= 0 else { throw CocoaError(.fileReadUnknown) }
    #else
    var count: Int
    repeat {
        count = read(handle.fileDescriptor, &bytes, maximumCount)
    } while count < 0 && errno == EINTR
    guard count >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    #endif
    return count == 0 ? nil : Data(bytes.prefix(count))
}
