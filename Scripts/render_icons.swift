// SPDX-License-Identifier: MIT
// Renders the macOS application icon asset catalog, web page favicon, and browser
// extension icons from the bundled Tabler "thumb-up" outline.
// Usage: swift Scripts/render_icons.swift
//        swift Scripts/render_icons.swift --extension-only BrowserExtension/icons
import AppKit
import CoreGraphics
import CoreText
import Foundation
import SwiftUI

struct Failure: Error, CustomStringConvertible { let description: String }

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
let resources = root.appending(path: "Sources/LikeButtonCore/Resources/TablerIcons", directoryHint: .isDirectory)
let assetCatalog = root.appending(path: "Application/Assets.xcassets", directoryHint: .isDirectory)
let appIconSet = assetCatalog.appending(path: "AppIcon.appiconset", directoryHint: .isDirectory)
let pageIcon = root.appending(path: "docs/icon.png")
let defaultExtensionIconsDirectory = root.appending(path: "BrowserExtension/icons", directoryHint: .isDirectory)

let catalogData = try Data(contentsOf: resources.appending(path: "tabler-icons.json"))
let catalogObject = try JSONSerialization.jsonObject(with: catalogData) as? [String: Any]
guard let entries = catalogObject?["icons"] as? [[Any]] else {
    throw Failure(description: "tabler-icons.json has no list of icons")
}

var thumbCodePoint: UInt32?
for entry in entries {
    if let name = entry.first as? String, name == "thumb-up", let codePoint = entry.dropFirst().first as? Int {
        thumbCodePoint = UInt32(codePoint)
        break
    }
}
guard let codePoint = thumbCodePoint, let scalar = Unicode.Scalar(codePoint) else {
    throw Failure(description: "thumb-up not found in tabler-icons.json")
}
guard let provider = CGDataProvider(url: resources.appending(path: "tabler-icons.ttf") as CFURL),
      let graphicsFont = CGFont(provider) else {
    throw Failure(description: "tabler-icons.ttf cannot be read")
}

let font = CTFontCreateWithGraphicsFont(graphicsFont, 240, nil, nil)
let characters = Array(String(Character(scalar)).utf16)
var glyphs = [CGGlyph](repeating: 0, count: characters.count)
guard CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count), glyphs[0] != 0,
      let rawGlyphPath = CTFontCreatePathForGlyph(font, glyphs[0], nil) else {
    throw Failure(description: "no outline for thumb-up")
}

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: red / 255, green: green / 255, blue: blue / 255, alpha: alpha)
}

func renderIcon(pixels: Int) throws -> Data {
    let sideLength = CGFloat(pixels)
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0
    ) else {
        throw Failure(description: "could not allocate bitmap for \(pixels)px")
    }
    bitmap.size = NSSize(width: sideLength, height: sideLength)

    guard let graphicsContext = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw Failure(description: "could not create graphics context for \(pixels)px")
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphicsContext
    defer { NSGraphicsContext.restoreGraphicsState() }

    let context = graphicsContext.cgContext
    context.clear(CGRect(x: 0, y: 0, width: sideLength, height: sideLength))
    context.setAllowsAntialiasing(true)
    context.setShouldAntialias(true)

    // Standard macOS App Icon grid inset and continuous squircle silhouette.
    let inset = sideLength * 0.098
    let tileRect = CGRect(x: inset, y: inset, width: sideLength - 2 * inset, height: sideLength - 2 * inset)
    let cornerRadius = tileRect.width * 0.225
    let squirclePath = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).path(in: tileRect).cgPath

    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    // Outer shadow under the squircle tile.
    context.saveGState()
    context.setShadow(
        offset: CGSize(width: 0, height: -sideLength * 0.014),
        blur: sideLength * 0.028,
        color: color(0, 0, 0, 0.22)
    )
    context.addPath(squirclePath)
    context.setFillColor(color(0, 87, 217))
    context.fillPath()
    context.restoreGState()

    // Gradient fill inside the squircle clip.
    context.saveGState()
    context.addPath(squirclePath)
    context.clip()
    let tileGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [color(47, 149, 255), color(0, 87, 217)] as CFArray,
        locations: [0, 1]
    )!
    // In CG coordinates (origin bottom-left), start at top -> end at bottom.
    context.drawLinearGradient(
        tileGradient,
        start: CGPoint(x: tileRect.midX, y: tileRect.maxY),
        end: CGPoint(x: tileRect.midX, y: tileRect.minY),
        options: []
    )
    context.addPath(squirclePath)
    context.setStrokeColor(color(255, 255, 255, 0.24))
    context.setLineWidth(max(1, sideLength * 0.008))
    context.strokePath()
    context.restoreGState()

    // Centered floating circular reaction button disc.
    let discDiameter = tileRect.width * 0.62
    let discRect = CGRect(
        x: tileRect.midX - discDiameter / 2,
        y: tileRect.midY - discDiameter / 2,
        width: discDiameter,
        height: discDiameter
    )
    let discPath = CGPath(ellipseIn: discRect, transform: nil)

    context.saveGState()
    context.setShadow(
        offset: CGSize(width: 0, height: -sideLength * 0.012),
        blur: sideLength * 0.024,
        color: color(0, 0, 0, 0.18)
    )
    context.addPath(discPath)
    context.setFillColor(color(255, 255, 255))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(discPath)
    context.clip()
    let discGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [color(255, 255, 255), color(242, 245, 250)] as CFArray,
        locations: [0, 1]
    )!
    context.drawLinearGradient(
        discGradient,
        start: CGPoint(x: discRect.midX, y: discRect.maxY),
        end: CGPoint(x: discRect.midX, y: discRect.minY),
        options: []
    )
    context.restoreGState()

    // Centered Tabler "thumb-up" glyph inside the white disc.
    let glyphBox = rawGlyphPath.boundingBoxOfPath
    let targetGlyphSpan = discDiameter * 0.56
    let scale = targetGlyphSpan / max(glyphBox.width, glyphBox.height)
    var transform = CGAffineTransform.identity
        .translatedBy(x: discRect.midX, y: discRect.midY)
        .scaledBy(x: scale, y: scale)
        .translatedBy(x: -glyphBox.midX, y: -glyphBox.midY)
    if let positionedGlyph = rawGlyphPath.copy(using: &transform) {
        context.addPath(positionedGlyph)
        context.setFillColor(color(0, 94, 224))
        context.fillPath()
    }

    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw Failure(description: "could not encode PNG for \(pixels)px")
    }
    return png
}

let arguments = Array(CommandLine.arguments.dropFirst())
let extensionOnly: URL? = if arguments.first == "--extension-only" {
    URL(fileURLWithPath: arguments.dropFirst().first ?? "BrowserExtension/icons", isDirectory: true)
} else {
    nil
}
// An argument that is not understood is refused: taken for none, it would render every
// icon where only the extension's were asked for.
guard arguments.isEmpty || (extensionOnly != nil && arguments.count <= 2) else {
    FileHandle.standardError.write(Data("usage: render_icons.swift [--extension-only [directory]]\n".utf8))
    exit(2)
}

var cache: [Int: Data] = [:]
func cachedIcon(pixels: Int) throws -> Data {
    if let existing = cache[pixels] { return existing }
    let rendered = try renderIcon(pixels: pixels)
    cache[pixels] = rendered
    return rendered
}

func writeExtensionIcons(to directory: URL) throws -> [Int] {
    let extensionSizes = [16, 32, 48, 128]
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for pixels in extensionSizes {
        try cachedIcon(pixels: pixels).write(to: directory.appending(path: "icon-\(pixels).png"))
    }
    return extensionSizes
}

if let extensionDirectory = extensionOnly {
    let sizes = try writeExtensionIcons(to: extensionDirectory)
    print("Wrote \(sizes.count) extension icons to \(extensionDirectory.path)")
} else {
    try FileManager.default.createDirectory(at: appIconSet, withIntermediateDirectories: true)

    let slots: [(size: String, scale: String, pixels: Int, filename: String)] = [
        ("16x16", "1x", 16, "icon_16x16.png"),
        ("16x16", "2x", 32, "icon_16x16@2x.png"),
        ("32x32", "1x", 32, "icon_32x32.png"),
        ("32x32", "2x", 64, "icon_32x32@2x.png"),
        ("128x128", "1x", 128, "icon_128x128.png"),
        ("128x128", "2x", 256, "icon_128x128@2x.png"),
        ("256x256", "1x", 256, "icon_256x256.png"),
        ("256x256", "2x", 512, "icon_256x256@2x.png"),
        ("512x512", "1x", 512, "icon_512x512.png"),
        ("512x512", "2x", 1024, "icon_512x512@2x.png"),
    ]

    for slot in slots {
        try cachedIcon(pixels: slot.pixels).write(to: appIconSet.appending(path: slot.filename))
    }

    let rootCatalog = """
    {
      "info" : {
        "author" : "xcode",
        "version" : 1
      }
    }
    """
    try (rootCatalog + "\n").write(to: assetCatalog.appending(path: "Contents.json"), atomically: true, encoding: .utf8)

    let imagesJSON = slots.map { slot in
        [
            "filename": slot.filename,
            "idiom": "mac",
            "scale": slot.scale,
            "size": slot.size,
        ]
    }
    let iconSetJSON: [String: Any] = [
        "images": imagesJSON,
        "info": [
            "author": "xcode",
            "version": 1,
        ],
    ]
    let iconSetData = try JSONSerialization.data(withJSONObject: iconSetJSON, options: [.prettyPrinted, .sortedKeys])
    try (iconSetData + Data("\n".utf8)).write(to: appIconSet.appending(path: "Contents.json"))

    // Keep the web page favicon and browser extension icons in sync with the macOS app icon.
    try cachedIcon(pixels: 128).write(to: pageIcon)
    let extensionSizes = try writeExtensionIcons(to: defaultExtensionIconsDirectory)

    print("Wrote \(slots.count) macOS icons to \(appIconSet.path), favicon to \(pageIcon.path), and \(extensionSizes.count) extension icons to \(defaultExtensionIconsDirectory.path)")
}
