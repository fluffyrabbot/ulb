// SPDX-License-Identifier: MIT

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// The SHA-256 digest of what an item holds: of a file's bytes, and of a picture's bytes
/// less the record the store embeds in them, so that every save of one picture has one
/// digest whatever each save records.
public struct ContentDigest: Hashable, Sendable, CustomStringConvertible {
    public static let byteCount = 32

    private let first: UInt64
    private let second: UInt64
    private let third: UInt64
    private let fourth: UInt64

    /// Nil unless there are exactly `byteCount` bytes.
    public init?(bytes: some Collection<UInt8>) {
        guard bytes.count == Self.byteCount else { return nil }
        var words: [UInt64] = []
        words.reserveCapacity(4)
        var word: UInt64 = 0
        for (position, byte) in bytes.enumerated() {
            word = word << 8 | UInt64(byte)
            if position % 8 == 7 {
                words.append(word)
                word = 0
            }
        }
        first = words[0]
        second = words[1]
        third = words[2]
        fourth = words[3]
    }

    /// The digest of bytes held in memory.
    public init(of data: Data) {
        var digester = ContentDigester()
        digester.update(data)
        self = digester.finalized()
    }

    public var bytes: [UInt8] {
        [first, second, third, fourth].flatMap { word in
            stride(from: 56, through: 0, by: -8).map { UInt8(truncatingIfNeeded: word >> UInt64($0)) }
        }
    }

    /// The digest in lowercase hexadecimal, as `shasum -a 256` prints it.
    public var description: String {
        let digits = Array("0123456789abcdef")
        return String(bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] })
    }
}

/// Takes the digest of bytes fed in any number of pieces: with the system's SHA-256
/// where there is one, and with `SecureHashAlgorithm256` elsewhere.
struct ContentDigester {
    #if canImport(CryptoKit)
    private var hasher = SHA256()
    #else
    private var hasher = SecureHashAlgorithm256()
    #endif

    mutating func update(_ data: Data) {
        #if canImport(CryptoKit)
        hasher.update(data: data)
        #else
        data.withUnsafeBytes { hasher.update($0) }
        #endif
    }

    func finalized() -> ContentDigest {
        #if canImport(CryptoKit)
        ContentDigest(bytes: Array(hasher.finalize()))!
        #else
        ContentDigest(bytes: hasher.finalized())!
        #endif
    }
}

/// SHA-256 as FIPS 180-4 defines it, for the platforms whose system has none to offer.
struct SecureHashAlgorithm256 {
    private static let roundConstants: [UInt32] = [
        0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5,
        0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174,
        0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
        0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7, 0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967,
        0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
        0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
        0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
        0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
    ]
    private static let blockSize = 64

    private var state: [UInt32] = [
        0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a, 0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
    ]
    private var schedule = [UInt32](repeating: 0, count: 64)
    /// The bytes fed in that do not yet fill a block.
    private var pending: [UInt8] = []
    private var byteCount: UInt64 = 0

    mutating func update(_ bytes: UnsafeRawBufferPointer) {
        byteCount &+= UInt64(bytes.count)
        var remaining = bytes[...]
        if !pending.isEmpty {
            let taken = remaining.prefix(Self.blockSize - pending.count)
            pending.append(contentsOf: taken)
            remaining = remaining.dropFirst(taken.count)
            guard pending.count == Self.blockSize else { return }
            pending.withUnsafeBytes { compress($0[...]) }
            pending.removeAll(keepingCapacity: true)
        }
        while remaining.count >= Self.blockSize {
            compress(remaining.prefix(Self.blockSize))
            remaining = remaining.dropFirst(Self.blockSize)
        }
        pending.append(contentsOf: remaining)
    }

    func finalized() -> [UInt8] {
        var copy = self
        var padding: [UInt8] = [0x80]
        let lengthPosition = Self.blockSize - 8
        let filled = (pending.count + 1) % Self.blockSize
        padding.append(contentsOf: [UInt8](
            repeating: 0,
            count: filled <= lengthPosition ? lengthPosition - filled : Self.blockSize - filled + lengthPosition
        ))
        let bitCount = byteCount &* 8
        padding.append(contentsOf: stride(from: 56, through: 0, by: -8).map { UInt8(truncatingIfNeeded: bitCount >> UInt64($0)) })
        padding.withUnsafeBytes { copy.update($0) }
        return copy.state.flatMap { word in
            stride(from: 24, through: 0, by: -8).map { UInt8(truncatingIfNeeded: word >> UInt32($0)) }
        }
    }

    private mutating func compress(_ block: Slice<UnsafeRawBufferPointer>) {
        for index in 0..<16 {
            let start = block.startIndex + index * 4
            schedule[index] = UInt32(block[start]) << 24 | UInt32(block[start + 1]) << 16
                | UInt32(block[start + 2]) << 8 | UInt32(block[start + 3])
        }
        for index in 16..<64 {
            let early = schedule[index - 15]
            let late = schedule[index - 2]
            let smallSigma0 = Self.rotated(early, by: 7) ^ Self.rotated(early, by: 18) ^ (early >> 3)
            let smallSigma1 = Self.rotated(late, by: 17) ^ Self.rotated(late, by: 19) ^ (late >> 10)
            schedule[index] = schedule[index - 16] &+ smallSigma0 &+ schedule[index - 7] &+ smallSigma1
        }
        var a = state[0], b = state[1], c = state[2], d = state[3]
        var e = state[4], f = state[5], g = state[6], h = state[7]
        for index in 0..<64 {
            let bigSigma1 = Self.rotated(e, by: 6) ^ Self.rotated(e, by: 11) ^ Self.rotated(e, by: 25)
            let choice = (e & f) ^ (~e & g)
            let first = h &+ bigSigma1 &+ choice &+ Self.roundConstants[index] &+ schedule[index]
            let bigSigma0 = Self.rotated(a, by: 2) ^ Self.rotated(a, by: 13) ^ Self.rotated(a, by: 22)
            let majority = (a & b) ^ (a & c) ^ (b & c)
            let second = bigSigma0 &+ majority
            h = g
            g = f
            f = e
            e = d &+ first
            d = c
            c = b
            b = a
            a = first &+ second
        }
        state[0] &+= a
        state[1] &+= b
        state[2] &+= c
        state[3] &+= d
        state[4] &+= e
        state[5] &+= f
        state[6] &+= g
        state[7] &+= h
    }

    private static func rotated(_ value: UInt32, by count: UInt32) -> UInt32 {
        value >> count | value << (32 - count)
    }
}
