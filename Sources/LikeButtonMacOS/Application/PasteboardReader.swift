// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import LikeButtonCore
import UniformTypeIdentifiers

/// Turns the contents of a pasteboard into captures.
@MainActor
enum PasteboardReader {
    /// The pasteboard types the reaction button accepts as a drag destination.
    static var acceptedTypes: [NSPasteboard.PasteboardType] {
        let imageTypes = (CaptureClassifier.preferredImageTypes + [CaptureClassifier.leastPreferredImageType])
            .map { NSPasteboard.PasteboardType($0) }
        let promiseTypes = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
        return [.fileURL, .URL, .string] + imageTypes + promiseTypes
    }

    /// One capture for each pasteboard item that holds a file, an image, a web address or text.
    static func captures(from pasteboard: NSPasteboard, convertingImages: Bool = true) -> [Capture] {
        (pasteboard.pasteboardItems ?? []).compactMap { item in
            guard let capture = CaptureClassifier.capture(from: representations(of: item)) else { return nil }
            return convertingImages ? convertingTIFFToPNG(capture) : capture
        }
    }

    /// The representations the classifier reads. Other types are left on the pasteboard unread.
    static func representations(of item: NSPasteboardItem) -> [Representation] {
        let textTypes: Set<String> = [
            CaptureClassifier.fileURLType, CaptureClassifier.urlType,
            CaptureClassifier.urlNameType, CaptureClassifier.plainTextType,
        ]
        return item.types.compactMap { type in
            let isImage = UTType(type.rawValue)?.conforms(to: .image) ?? false
            guard textTypes.contains(type.rawValue) || isImage, let data = item.data(forType: type) else { return nil }
            guard data.count <= (isImage ? 64 << 20 : 1 << 20) else { return nil }
            return Representation(typeIdentifier: type.rawValue, data: data)
        }
    }

    /// The receivers for files a drag source has promised but not yet written.
    static func filePromiseReceivers(in pasteboard: NSPasteboard) -> [NSFilePromiseReceiver] {
        pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver] ?? []
    }

    /// AppKit offers TIFF for every image; PNG holds the same pixels in far fewer bytes.
    private static func convertingTIFFToPNG(_ capture: Capture) -> Capture {
        guard case .image(let data, CaptureClassifier.leastPreferredImageType) = capture.content,
              let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
        else { return capture }
        var converted = capture
        converted.content = .image(png, typeIdentifier: UTType.png.identifier)
        return converted
    }
}

/// Files a drag source promised, received into a directory.
///
/// Receiving starts in the initializer, which must run while the drag operation is
/// being performed. The source writes the files afterwards.
@MainActor
final class PromisedFiles {
    private var remaining: Int
    private var received: [URL] = []
    private var isFinished = false
    private var waiters: [CheckedContinuation<[URL], Never>] = []
    private nonisolated(unsafe) var timeoutTask: Task<Void, Never>?

    init(receivers: [NSFilePromiseReceiver], directory: URL, timeout: Duration = .seconds(30)) {
        remaining = receivers.reduce(0) { $0 + max($1.fileTypes.count, 1) }
        if remaining == 0 { isFinished = true }
        for receiver in receivers {
            receiver.receivePromisedFiles(atDestination: directory, options: [:], operationQueue: .main) { url, error in
                MainActor.assumeIsolated {
                    let parent = url.deletingLastPathComponent().standardizedFileURL
                    self.record(error == nil && parent == directory.standardizedFileURL ? url : nil)
                }
            }
        }
        if !isFinished {
            timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                self?.finish()
            }
        }
    }

    deinit {
        timeoutTask?.cancel()
    }

    /// The files received, once every promise is kept or the timeout passes.
    func urls() async -> [URL] {
        if isFinished { return received }
        return await withCheckedContinuation { waiters.append($0) }
    }

    private func record(_ url: URL?) {
        guard !isFinished else { return }
        if let url { received.append(url) }
        remaining -= 1
        if remaining <= 0 { finish() }
    }

    private func finish() {
        guard !isFinished else { return }
        isFinished = true
        timeoutTask?.cancel()
        timeoutTask = nil
        for waiter in waiters { waiter.resume(returning: received) }
        waiters.removeAll()
    }
}
