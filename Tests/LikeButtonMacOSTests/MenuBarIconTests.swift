import AppKit
import Testing
@testable import LikeButtonMacOS

@MainActor
@Suite struct MenuBarIconTests {
    @Test func theImageIsATemplateTheSystemColours() throws {
        let image = try #require(MenuBarIcon.image())
        #expect(image.isTemplate)
        #expect(image.accessibilityDescription == "Universal Like Button")
    }

    /// A size in whole points, of even height, sits on whole pixels in a bar of ordinary density.
    @Test func theImageSitsOnWholePixels() throws {
        let size = try #require(MenuBarIcon.image()).size
        #expect(size.width == size.width.rounded() && size.height == size.height.rounded())
        #expect(Int(size.height).isMultiple(of: 2))
        #expect(size.height <= NSStatusBar.system.thickness)
    }

    /// An emoji has colours of its own; a flat symbol has one colour at varying opacity.
    @Test func theImageHasNoColourOfItsOwn() throws {
        let image = try #require(MenuBarIcon.image())
        let side = 64
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()

        var drawnPixelCount = 0
        for x in 0..<side {
            for y in 0..<side {
                guard let colour = bitmap.colorAt(x: x, y: y), colour.alphaComponent > 0.5 else { continue }
                drawnPixelCount += 1
                #expect(abs(colour.redComponent - colour.greenComponent) < 0.02 && abs(colour.greenComponent - colour.blueComponent) < 0.02)
            }
        }
        #expect(drawnPixelCount > 100)
        if let directory = ProcessInfo.processInfo.environment["LIKE_BUTTON_RENDER_DIRECTORY"] {
            let url = URL(fileURLWithPath: directory, isDirectory: true).appending(path: "menu-bar-icon.png")
            try bitmap.representation(using: .png, properties: [:])?.write(to: url)
        }
    }
}
