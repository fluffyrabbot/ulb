// Draws the extension's icons: the first reaction's symbol at each size the manifest names.
// Usage: swift Scripts/render_extension_icons.swift BrowserExtension/icons
import AppKit

let directory = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "BrowserExtension/icons", isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

for size in [16, 32, 48, 128] {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    bitmap.size = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let symbol = NSAttributedString(string: "👍", attributes: [.font: NSFont.systemFont(ofSize: CGFloat(size) * 0.8)])
    let bounds = symbol.size()
    symbol.draw(at: NSPoint(x: (CGFloat(size) - bounds.width) / 2, y: (CGFloat(size) - bounds.height) / 2))
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appending(path: "icon-\(size).png"))
}
