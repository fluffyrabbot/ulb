// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import SwiftUI

/// What there is to see of a picture that may be partly see-through: how much of it
/// is drawn at all, and how light what is drawn is.
struct PictureInk: Equatable, Sendable {
    /// The part of the picture that is drawn, from 0, wholly see-through, to 1, opaque.
    let coverage: Double
    /// How light the drawn part is, from 0, black, to 1, white.
    let luminance: Double

    init(coverage: Double, luminance: Double) {
        self.coverage = coverage
        self.luminance = luminance
    }

    /// Measures a picture, scaled down to a few pixels: the average is all that is asked.
    init?(_ image: CGImage) {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard isDrawn else { return nil }
        var alpha = 0.0
        var light = 0.0
        for pixel in stride(from: 0, to: pixels.count, by: 4) {
            // The colours are already multiplied by how much of the pixel is drawn.
            light += 0.2126 * Double(pixels[pixel]) + 0.7152 * Double(pixels[pixel + 1]) + 0.0722 * Double(pixels[pixel + 2])
            alpha += Double(pixels[pixel + 3])
        }
        coverage = alpha / Double(side * side * 255)
        luminance = alpha > 0 ? light / alpha : 0
    }

    init?(_ image: NSImage) {
        guard let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        self.init(picture)
    }
}

/// What is drawn behind a picture so that it can be seen. A diagram or a logo is often
/// lines on nothing, made for the page it was on: black ones vanish in the dark
/// appearance and white ones in the light.
enum ThumbnailBacking: Equatable, Sendable {
    /// Paper, for dark lines in the dark appearance.
    case light
    /// Slate, for light lines in the light appearance.
    case dark

    /// A picture drawn over less of itself than this is lines on nothing. One that is
    /// only edged with nothing, as a picture of a window is by its shadow, is left on
    /// the window's own background.
    static let greatestCoverage = 0.6
    /// Lines darker than this are lost in the dark appearance.
    static let darkestSeenInDark = 0.4
    /// Lines lighter than this are lost in the light appearance.
    static let lightestSeenInLight = 0.7

    /// The backing a picture needs in an appearance; nil when it can be seen as it is.
    init?(of ink: PictureInk, inDarkAppearance isDark: Bool) {
        guard ink.coverage > 0, ink.coverage < Self.greatestCoverage else { return nil }
        if isDark, ink.luminance < Self.darkestSeenInDark {
            self = .light
        } else if !isDark, ink.luminance > Self.lightestSeenInLight {
            self = .dark
        } else {
            return nil
        }
    }

    var color: Color {
        switch self {
        case .light: Color(white: 0.94)
        case .dark: Color(white: 0.17)
        }
    }
}
