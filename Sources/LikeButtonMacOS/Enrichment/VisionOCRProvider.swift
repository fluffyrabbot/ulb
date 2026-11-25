import CoreGraphics
import Foundation
import ImageIO
import LikeButtonCore
import PDFKit
import Vision

/// On-device Apple Vision OCR (`VNRecognizeTextRequest`) for saved images and PDFs.
public struct VisionOCRProvider: OCRProviding {
    public var isAvailable: Bool { true }
    public static let maximumPDFPagesToOCR = 12

    public init() {}

    public func recognizeText(at fileURL: URL) async throws -> String? {
        try Task.checkCancellation()
        let ext = fileURL.pathExtension.lowercased()
        if ext == "pdf" {
            return try await Task.detached(priority: .utility) {
                try Self.recognizePDF(at: fileURL)
            }.value
        }
        guard ImageFormat.isImage(filenameExtension: ext) else {
            return nil
        }
        return try await Task.detached(priority: .utility) {
            try Self.recognizeImage(at: fileURL)
        }.value
    }

    private static func recognizeImage(at fileURL: URL) throws -> String {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return "" }
        return try recognize(cgImage: cgImage)
    }

    private static func recognizePDF(at fileURL: URL) throws -> String {
        try Task.checkCancellation()
        guard let document = PDFDocument(url: fileURL) else { return "" }

        var embeddedParts: [String] = []
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            if let text = document.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty
            {
                embeddedParts.append(text)
            }
        }
        let embedded = embeddedParts.joined(separator: "\n")
        if !embedded.isEmpty {
            return embedded
        }

        // Fall back to rasterized Vision OCR for scanned PDFs without embedded text.
        var ocrParts: [String] = []
        let pageLimit = min(document.pageCount, maximumPDFPagesToOCR)
        for index in 0..<pageLimit {
            try Task.checkCancellation()
            guard let page = document.page(at: index) else { continue }
            let bounds = page.bounds(for: .mediaBox)
            guard bounds.width > 0, bounds.height > 0 else { continue }
            let scale: CGFloat = 2.0
            let width = max(1, Int((bounds.width * scale).rounded()))
            let height = max(1, Int((bounds.height * scale).rounded()))
            guard let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
            ) else { continue }
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: scale, y: scale)
            page.draw(with: .mediaBox, to: context)
            guard let image = context.makeImage() else { continue }
            let recognized = try recognize(cgImage: image)
            if !recognized.isEmpty {
                ocrParts.append(recognized)
            }
        }
        return ocrParts.joined(separator: "\n")
    }

    private static func recognize(cgImage: CGImage) throws -> String {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])
        let observations = request.results ?? []
        let lines = observations.compactMap { observation -> String? in
            let text = observation.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines)
            return (text?.isEmpty == false) ? text : nil
        }
        return lines.joined(separator: "\n")
    }
}
