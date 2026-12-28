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
    let data = handle.availableData
    return data.isEmpty ? nil : data
    #else
    var data = Data(count: maximumCount)
    var count: Int = 0
    data.withUnsafeMutableBytes { rawBuffer in
        guard let base = rawBuffer.baseAddress else { return }
        repeat {
            count = read(handle.fileDescriptor, base, maximumCount)
        } while count < 0 && errno == EINTR
    }
    guard count >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    guard count > 0 else { return nil }
    data.count = count
    return data
    #endif
}
