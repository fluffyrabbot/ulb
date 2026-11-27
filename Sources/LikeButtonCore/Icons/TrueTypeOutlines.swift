// SPDX-License-Identifier: MIT

import Foundation

/// The outlines of a TrueType font's glyphs, read from the font's own tables, so an
/// icon font can be drawn on a platform with nothing to draw fonts with.
///
/// Only what the Tabler font holds is read: glyphs made of contours of their own, not
/// of other glyphs, found through a table that gives each character one glyph (a
/// `cmap` table of format 12). Anything else reads as no font or no glyph.
struct TrueTypeOutlines: Sendable {
    struct Point: Equatable, Sendable {
        var x: Double
        var y: Double
    }

    /// One step of an outline, in the font's units, with the vertical axis pointing up.
    enum Segment: Equatable, Sendable {
        case move(Point)
        case line(Point)
        /// A quadratic curve.
        case curve(control: Point, to: Point)
        case close
    }

    /// How many of the font's units make the side of the square a glyph is designed on.
    let unitsPerEm: Double
    /// How far the font reaches above the baseline, and, as a negative number, below it.
    let ascender: Double
    let descender: Double

    private let data: Data
    private let glyphCount: Int
    private let glyphTable: Int
    private let locationTable: Int
    private let locationsAreLong: Bool
    /// Runs of characters given consecutive glyphs: the first and last character, and
    /// the first one's glyph.
    private let characterGroups: [(first: UInt32, last: UInt32, glyph: UInt32)]

    init?(_ data: Data) {
        self.data = data
        func unsigned16(_ offset: Int) -> Int? { Self.unsigned16(data, offset) }
        func unsigned32(_ offset: Int) -> Int? { Self.unsigned32(data, offset) }

        guard let tableCount = unsigned16(4) else { return nil }
        var tables: [String: Int] = [:]
        for index in 0..<tableCount {
            let record = 12 + 16 * index
            guard record + 16 <= data.count, let offset = unsigned32(record + 8) else { return nil }
            let start = data.startIndex + record
            tables[String(decoding: data[start..<(start + 4)], as: UTF8.self)] = offset
        }
        guard let head = tables["head"], let horizontalHeader = tables["hhea"], let maximumProfile = tables["maxp"],
              let characterMap = tables["cmap"], let locationTable = tables["loca"], let glyphTable = tables["glyf"],
              let unitsPerEm = unsigned16(head + 18), unitsPerEm > 0,
              let locationFormat = unsigned16(head + 50),
              let ascender = Self.signed16(data, horizontalHeader + 4),
              let descender = Self.signed16(data, horizontalHeader + 6),
              let glyphCount = unsigned16(maximumProfile + 4),
              let subtableCount = unsigned16(characterMap + 2)
        else { return nil }
        self.unitsPerEm = Double(unitsPerEm)
        self.ascender = Double(ascender)
        self.descender = Double(descender)
        self.glyphCount = glyphCount
        self.glyphTable = glyphTable
        self.locationTable = locationTable
        locationsAreLong = locationFormat != 0

        var groups: [(first: UInt32, last: UInt32, glyph: UInt32)] = []
        for index in 0..<subtableCount {
            guard let offset = unsigned32(characterMap + 4 + 8 * index + 4) else { return nil }
            let subtable = characterMap + offset
            guard unsigned16(subtable) == 12, let groupCount = unsigned32(subtable + 12) else { continue }
            for group in 0..<groupCount {
                let record = subtable + 16 + 12 * group
                guard let first = unsigned32(record), let last = unsigned32(record + 4), let glyph = unsigned32(record + 8) else { return nil }
                groups.append((UInt32(first), UInt32(last), UInt32(glyph)))
            }
            break
        }
        guard !groups.isEmpty else { return nil }
        characterGroups = groups
    }

    private func byte(at offset: Int) -> UInt8? {
        guard offset >= 0, offset < data.count else { return nil }
        return data[data.startIndex + offset]
    }

    private static func unsigned16(_ data: Data, _ offset: Int) -> Int? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        let base = data.startIndex + offset
        return Int(data[base]) << 8 | Int(data[base + 1])
    }

    private static func signed16(_ data: Data, _ offset: Int) -> Int? {
        unsigned16(data, offset).map { Int(Int16(truncatingIfNeeded: $0)) }
    }

    private static func unsigned32(_ data: Data, _ offset: Int) -> Int? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let base = data.startIndex + offset
        return Int(data[base]) << 24 | Int(data[base + 1]) << 16 | Int(data[base + 2]) << 8 | Int(data[base + 3])
    }

    /// The glyph the font draws for a character, or nil when it has none.
    func glyph(of codePoint: UInt32) -> Int? {
        var low = 0
        var high = characterGroups.count - 1
        while low <= high {
            let middle = (low + high) / 2
            let group = characterGroups[middle]
            if codePoint < group.first {
                high = middle - 1
            } else if codePoint > group.last {
                low = middle + 1
            } else {
                let glyph = Int(group.glyph + (codePoint - group.first))
                return glyph > 0 && glyph < glyphCount ? glyph : nil
            }
        }
        return nil
    }

    /// Where a glyph's description starts in the glyph table, as the location table gives it.
    private func location(ofGlyph glyph: Int) -> Int? {
        locationsAreLong
            ? Self.unsigned32(data, locationTable + 4 * glyph)
            : Self.unsigned16(data, locationTable + 2 * glyph).map { $0 * 2 }
    }

    /// The outline of a glyph: each contour as a move, its lines and curves, and a
    /// close. Empty for a glyph that draws nothing; nil for one that cannot be read.
    func outline(ofGlyph glyph: Int) -> [Segment]? {
        guard glyph >= 0, glyph < glyphCount,
              let start = location(ofGlyph: glyph), let end = location(ofGlyph: glyph + 1), start <= end
        else { return nil }
        if start == end { return [] }
        let description = glyphTable + start
        // A negative count marks a glyph made of other glyphs.
        guard let contourCount = Self.signed16(data, description), contourCount >= 0 else { return nil }
        var lastPoints: [Int] = []
        for contour in 0..<contourCount {
            guard let last = Self.unsigned16(data, description + 10 + 2 * contour) else { return nil }
            lastPoints.append(last)
        }
        guard let pointCount = lastPoints.last.map({ $0 + 1 }) else { return [] }
        guard let instructionCount = Self.unsigned16(data, description + 10 + 2 * contourCount) else { return nil }
        var cursor = description + 10 + 2 * contourCount + 2 + instructionCount

        // One flag per point; a flag may say how many more times it repeats.
        var flags: [UInt8] = []
        flags.reserveCapacity(pointCount)
        while flags.count < pointCount {
            guard let flag = byte(at: cursor) else { return nil }
            cursor += 1
            flags.append(flag)
            if flag & 0x08 != 0 {
                guard let repeatCount = byte(at: cursor) else { return nil }
                flags.append(contentsOf: repeatElement(flag, count: Int(repeatCount)))
                cursor += 1
            }
        }
        guard flags.count == pointCount else { return nil }

        // Each coordinate is the difference from the point before, in one byte with its
        // sign in the flag, in two bytes, or left out when it does not change.
        func coordinates(isShort: UInt8, isSameOrPositive: UInt8) -> [Double]? {
            var values: [Double] = []
            values.reserveCapacity(flags.count)
            var value = 0
            for flag in flags {
                if flag & isShort != 0 {
                    guard let delta = byte(at: cursor) else { return nil }
                    value += flag & isSameOrPositive != 0 ? Int(delta) : -Int(delta)
                    cursor += 1
                } else if flag & isSameOrPositive == 0 {
                    guard let difference = Self.signed16(data, cursor) else { return nil }
                    value += difference
                    cursor += 2
                }
                values.append(Double(value))
            }
            return values
        }
        guard let horizontal = coordinates(isShort: 0x02, isSameOrPositive: 0x10),
              let vertical = coordinates(isShort: 0x04, isSameOrPositive: 0x20)
        else { return nil }

        var segments: [Segment] = []
        var first = 0
        for last in lastPoints {
            guard last >= first, last < pointCount else { return nil }
            let points = (first...last).map { (point: Point(x: horizontal[$0], y: vertical[$0]), isOnCurve: flags[$0] & 0x01 != 0) }
            segments.append(contentsOf: Self.segments(ofContour: points))
            first = last + 1
        }
        return segments
    }

    /// A contour's points as lines and quadratic curves. A point on the curve ends a
    /// segment; a point off it is a curve's control point, and between two of those in
    /// a row the curve passes through their middle.
    static func segments(ofContour points: [(point: Point, isOnCurve: Bool)]) -> [Segment] {
        guard let first = points.first, let last = points.last else { return [] }
        func middle(_ one: Point, _ other: Point) -> Point { Point(x: (one.x + other.x) / 2, y: (one.y + other.y) / 2) }

        // The contour starts at a point on the curve: its first, else its last, else
        // the middle of those two.
        let start: Point
        var rest = points[...]
        if first.isOnCurve {
            start = first.point
            rest = rest.dropFirst()
        } else if last.isOnCurve {
            start = last.point
            rest = rest.dropLast()
        } else {
            start = middle(last.point, first.point)
        }

        var segments: [Segment] = [.move(start)]
        var control: Point?
        for (point, isOnCurve) in rest {
            if isOnCurve {
                segments.append(control.map { .curve(control: $0, to: point) } ?? .line(point))
                control = nil
            } else {
                if let pending = control { segments.append(.curve(control: pending, to: middle(pending, point))) }
                control = point
            }
        }
        if let control { segments.append(.curve(control: control, to: start)) }
        segments.append(.close)
        return segments
    }
}
