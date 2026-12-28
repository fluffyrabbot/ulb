// SPDX-License-Identifier: GPL-3.0-only

import CoreGraphics
import Foundation
import ImageIO
import LikeButtonCore
import UniformTypeIdentifiers

/// How what a share brings in is read and bounded, the same on the Mac and on iOS: web
/// addresses, text, and images.
public enum ShareContent {
    /// What an image's bytes were read as.
    public enum ImageReading: Sendable {
        /// The image, in a format the store keeps; TIFF is kept as PNG.
        case read(Representation)
        case tooLarge
        case unsupported
    }

    /// `url` when it is a web address without a user or password, in its normal form.
    public static func webAddress(_ url: URL?) -> URL? {
        guard let url,
              let normalized = WebURL(url)?.url,
              normalized.user() == nil,
              normalized.password() == nil
        else { return nil }
        return normalized
    }

    /// `raw` trimmed, and cut to at most `maximumBytes` of UTF-8, or nil when nothing is left.
    public static func boundedText(_ raw: String?, maximumBytes: Int) -> String? {
        guard let raw, maximumBytes > 0 else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.utf8.count <= maximumBytes {
            return trimmed
        }
        let utf8 = trimmed.utf8
        var cut = utf8.index(utf8.startIndex, offsetBy: maximumBytes)
        while cut > utf8.startIndex, cut.samePosition(in: trimmed) == nil {
            cut = utf8.index(before: cut)
        }
        let result = trimmed[..<cut].trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    /// The distinct `parts`, one to a line, within `maximumBytes`.
    public static func combinedText(_ parts: [String], maximumBytes: Int = ShareLimits.maximumTextBytes) -> String? {
        var unique: [String] = []
        for part in parts where !part.isEmpty && !unique.contains(part) {
            unique.append(part)
        }
        guard !unique.isEmpty else { return nil }
        return boundedText(unique.joined(separator: "\n"), maximumBytes: maximumBytes)
    }

    private static func maximumRasterBytes(for maximumBytes: Int) -> Int {
        guard maximumBytes > 0 else { return 0 }
        let (scaled, overflow) = maximumBytes.multipliedReportingOverflow(by: 4)
        return overflow ? ShareLimits.maximumImageBytes : min(ShareLimits.maximumImageBytes, scaled)
    }

    private static func fitsImagePixelLimits(width: Int, height: Int) -> Bool {
        guard width > 0,
              height > 0,
              width <= ShareLimits.maximumImageDimension,
              height <= ShareLimits.maximumImageDimension
        else { return false }
        let (pixelCount, overflow) = width.multipliedReportingOverflow(by: height)
        return !overflow && pixelCount <= ShareLimits.maximumImagePixelCount
    }

    private static func fitsRasterBudget(width: Int, height: Int, maximumBytes: Int) -> Bool {
        guard fitsImagePixelLimits(width: width, height: height) else {
            return false
        }
        let (pixelCount, pOverflow) = width.multipliedReportingOverflow(by: height)
        guard !pOverflow else { return false }
        let (rgbaBytes, bOverflow) = pixelCount.multipliedReportingOverflow(by: 4)
        return !bOverflow && rgbaBytes <= maximumRasterBytes(for: maximumBytes)
    }

    private enum PNGEncodeResult: Sendable {
        case encoded(Data)
        case tooLarge
        case failed
    }

    private enum PixelLimitCheck: Sendable {
        case withinLimits
        case tooLarge
        case invalid
    }

    private final class BoundedPNGSink {
        let maximumBytes: Int
        var data = Data()
        var exceededLimit = false

        init(maximumBytes: Int) {
            self.maximumBytes = maximumBytes
        }
    }

    private static func encodePNG(_ cgImage: CGImage, maximumBytes: Int) -> PNGEncodeResult {
        guard cgImage.width > 0, cgImage.height > 0 else {
            return .failed
        }
        guard maximumBytes > 0,
              fitsRasterBudget(width: cgImage.width, height: cgImage.height, maximumBytes: maximumBytes)
        else {
            return .tooLarge
        }
        let (rowTotal, overflow) = cgImage.bytesPerRow.multipliedReportingOverflow(by: cgImage.height)
        guard !overflow, rowTotal <= maximumRasterBytes(for: maximumBytes) else {
            return .tooLarge
        }
        let sink = BoundedPNGSink(maximumBytes: maximumBytes)
        return withExtendedLifetime(sink) {
            var callbacks = CGDataConsumerCallbacks(
                putBytes: { info, buffer, count in
                    guard let info else { return 0 }
                    let sink = Unmanaged<BoundedPNGSink>.fromOpaque(info).takeUnretainedValue()
                    let (nextCount, addOverflow) = sink.data.count.addingReportingOverflow(count)
                    guard !addOverflow, nextCount <= sink.maximumBytes else {
                        sink.exceededLimit = true
                        sink.data.removeAll(keepingCapacity: false)
                        return 0
                    }
                    if count > 0 {
                        sink.data.append(buffer.assumingMemoryBound(to: UInt8.self), count: count)
                    }
                    return count
                },
                releaseConsumer: nil
            )
            let info = Unmanaged.passUnretained(sink).toOpaque()
            guard let consumer = CGDataConsumer(info: info, cbks: &callbacks),
                  let destination = CGImageDestinationCreateWithDataConsumer(
                      consumer,
                      UTType.png.identifier as CFString,
                      1,
                      nil
                  )
            else {
                return .failed
            }
            CGImageDestinationAddImage(destination, cgImage, nil)
            let finalized = CGImageDestinationFinalize(destination)
            if sink.exceededLimit {
                return .tooLarge
            }
            guard finalized, !sink.data.isEmpty else {
                return .failed
            }
            return .encoded(sink.data)
        }
    }

    private static func checkImagePixelLimits(_ data: Data) -> PixelLimitCheck {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else {
            return .invalid
        }
        let frameCount = CGImageSourceGetCount(source)
        guard frameCount > 0 else {
            return .invalid
        }
        guard frameCount <= ShareLimits.maximumImageFrameCount else {
            return .tooLarge
        }
        var cumulativePixels = 0
        for index in 0..<frameCount {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, options) as? [CFString: Any],
                  let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                  width > 0, height > 0
            else {
                return .invalid
            }
            guard fitsImagePixelLimits(width: width, height: height) else {
                return .tooLarge
            }
            let (nextTotal, overflow) = cumulativePixels.addingReportingOverflow(width * height)
            if overflow || nextTotal > ShareLimits.maximumImagePixelCount {
                return .tooLarge
            }
            cumulativePixels = nextTotal
        }
        return .withinLimits
    }

    /// The image in `data`, known by its first bytes or else by `typeIdentifier`, within
    /// `maximumBytes` and the pixel limits, without decoding it unless it is TIFF.
    public static func image(
        from data: Data,
        typeIdentifier: String,
        maximumBytes: Int
    ) -> ImageReading {
        guard !data.isEmpty else { return .unsupported }
        let resolvedType: String
        if let sniffed = ImageFormat.typeIdentifier(ofFileStartingWith: data) {
            resolvedType = sniffed
        } else if typeIdentifier != UTType.image.identifier, ImageFormat.isImage(typeIdentifier: typeIdentifier) {
            resolvedType = typeIdentifier
        } else {
            return .unsupported
        }
        guard maximumBytes > 0, data.count <= maximumBytes else { return .tooLarge }

        if resolvedType != "public.svg-image" {
            switch checkImagePixelLimits(data) {
            case .withinLimits:
                break
            case .tooLarge:
                return .tooLarge
            case .invalid:
                return .unsupported
            }
        }

        if resolvedType == CaptureClassifier.leastPreferredImageType {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, options),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
                  let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                  width > 0, height > 0
            else {
                return .unsupported
            }
            guard fitsRasterBudget(width: width, height: height, maximumBytes: maximumBytes) else {
                return .tooLarge
            }
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, options) else {
                return .unsupported
            }
            switch encodePNG(cgImage, maximumBytes: maximumBytes) {
            case .encoded(let png):
                return .read(Representation(typeIdentifier: UTType.png.identifier, data: png))
            case .tooLarge:
                return .tooLarge
            case .failed:
                return .unsupported
            }
        }
        return .read(Representation(typeIdentifier: resolvedType, data: data))
    }
}
