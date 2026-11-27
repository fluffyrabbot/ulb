// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Thumbnails of stored files, made by Quick Look away from the main thread and kept
/// until the file changes. Quick Look draws images, a frame of a video, the first page
/// of a document, and whatever else the system has a thumbnail extension for. An image
/// Quick Look draws no thumbnail for, as happens with some TIFF files, is scaled down
/// by ImageIO instead.
@MainActor
final class ThumbnailLoader {
    struct LoadedThumbnail {
        let image: NSImage
        let ink: PictureInk?
    }

    enum CachedState {
        case hit(LoadedThumbnail)
        case unavailable
        case miss
    }

    typealias Generator = @MainActor (_ file: URL, _ side: CGFloat, _ scale: CGFloat) async -> LoadedThumbnail?

    private struct UncheckedSendable<Value>: @unchecked Sendable {
        let value: Value
    }

    private final class CacheNode {
        let key: String
        let loaded: LoadedThumbnail?
        let cost: Int
        var previous: CacheNode?
        var next: CacheNode?

        init(key: String, loaded: LoadedThumbnail?, cost: Int) {
            self.key = key
            self.loaded = loaded
            self.cost = cost
        }
    }

    @MainActor
    private final class BoundedLRUCache {
        let maximumEntryCount: Int
        let maximumByteCost: Int
        private var nodesByKey: [String: CacheNode] = [:]
        private var head: CacheNode?
        private var tail: CacheNode?
        private(set) var totalByteCost = 0

        var count: Int { nodesByKey.count }

        init(maximumEntryCount: Int, maximumByteCost: Int) {
            self.maximumEntryCount = max(0, maximumEntryCount)
            self.maximumByteCost = max(0, maximumByteCost)
        }

        func value(forKey key: String) -> LoadedThumbnail?? {
            guard let node = nodesByKey[key] else { return nil }
            moveToHead(node)
            return .some(node.loaded)
        }

        func insert(_ loaded: LoadedThumbnail?, forKey key: String, cost: Int) {
            let entryCost = max(1, cost)
            if let existing = nodesByKey[key] {
                remove(existing)
            }
            guard maximumEntryCount > 0, entryCost <= maximumByteCost else {
                return
            }
            let node = CacheNode(key: key, loaded: loaded, cost: entryCost)
            insertAtHead(node)
            nodesByKey[key] = node
            totalByteCost += entryCost
            evictIfNeeded()
        }

        func removeAll() {
            var current = head
            while let node = current {
                current = node.next
                node.previous = nil
                node.next = nil
            }
            head = nil
            tail = nil
            nodesByKey.removeAll()
            totalByteCost = 0
        }

        private func evictIfNeeded() {
            while nodesByKey.count > maximumEntryCount || totalByteCost > maximumByteCost {
                guard let victim = tail else { break }
                remove(victim)
            }
        }

        private func insertAtHead(_ node: CacheNode) {
            node.previous = nil
            node.next = head
            head?.previous = node
            head = node
            if tail == nil {
                tail = node
            }
        }

        private func moveToHead(_ node: CacheNode) {
            guard head !== node else { return }
            let previous = node.previous
            let next = node.next
            previous?.next = next
            next?.previous = previous
            if tail === node {
                tail = previous
            }
            insertAtHead(node)
        }

        private func remove(_ node: CacheNode) {
            let previous = node.previous
            let next = node.next
            previous?.next = next
            next?.previous = previous
            if head === node {
                head = next
            }
            if tail === node {
                tail = previous
            }
            node.previous = nil
            node.next = nil
            nodesByKey.removeValue(forKey: node.key)
            totalByteCost -= node.cost
        }
    }

    @MainActor
    private final class InFlightLoad {
        var waiters: [UUID: CheckedContinuation<LoadedThumbnail?, Never>] = [:]
        var task: Task<Void, Never>?
        var isCancelled = false
    }

    private actor ConcurrencyGate {
        private let limit: Int
        private var running = 0
        private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

        init(limit: Int) {
            self.limit = max(1, limit)
        }

        func acquire() async -> Bool {
            if Task.isCancelled { return false }
            if running < limit {
                running += 1
                return true
            }
            let id = UUID()
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if Task.isCancelled {
                        continuation.resume(returning: false)
                    } else {
                        waiters.append((id, continuation))
                    }
                }
            } onCancel: {
                Task { await cancelWaiter(id: id) }
            }
        }

        func release() {
            if !waiters.isEmpty {
                let next = waiters.removeFirst()
                next.continuation.resume(returning: true)
            } else if running > 0 {
                running -= 1
            }
        }

        private func cancelWaiter(id: UUID) {
            guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
            let waiter = waiters.remove(at: index)
            waiter.continuation.resume(returning: false)
        }
    }

    private let cache: BoundedLRUCache
    private let gate: ConcurrencyGate
    private let generate: Generator
    private var inFlight: [String: InFlightLoad] = [:]

    var maximumEntryCount: Int { cache.maximumEntryCount }
    var maximumByteCost: Int { cache.maximumByteCost }
    var totalCostLimit: Int { cache.maximumByteCost }
    var cachedEntryCount: Int { cache.count }
    var cachedByteCost: Int { cache.totalByteCost }
    var inFlightCount: Int { inFlight.count }

    init(
        maxConcurrentLoads: Int = 5,
        maximumEntryCount: Int = 500,
        maximumByteCost: Int = 128 * 1024 * 1024,
        generate: Generator? = nil
    ) {
        self.gate = ConcurrencyGate(limit: maxConcurrentLoads)
        self.generate = generate ?? { file, side, scale in
            await Self.defaultGenerate(of: file, side: side, scale: scale)
        }
        // Cap cached bitmaps by entry count and approximate pixel-byte budget (default 128 MB)
        // so rapid grid scrolling over large libraries stays bounded on memory.
        self.cache = BoundedLRUCache(
            maximumEntryCount: maximumEntryCount,
            maximumByteCost: maximumByteCost
        )
    }

    func clearCache() {
        cache.removeAll()
    }

    nonisolated static func isPictureFile(_ file: URL) -> Bool {
        UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true
    }

    /// The memory a thumbnail takes, in bytes: four for each of its pixels.
    private static func cost(of image: NSImage) -> Int {
        let pixels = image.representations.map { $0.pixelsWide * $0.pixelsHigh }.max() ?? 0
        if pixels > 0 {
            return max(1, pixels * 4)
        }
        let fallbackPixels = Int(ceil(image.size.width)) * Int(ceil(image.size.height))
        return max(1, fallbackPixels * 4)
    }

    /// The cache key: the file, when it last changed, and the size asked for. A file
    /// replaced or edited in the Finder gets a new thumbnail.
    private func cacheKeyString(of file: URL, side: CGFloat, modified: Date?) -> String {
        let timestamp = (modified ?? (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate)?.timeIntervalSince1970 ?? 0
        return "\(file.path(percentEncoded: false))|\(timestamp)|\(side)"
    }

    func cachedState(of file: URL, side: CGFloat, modified: Date? = nil) -> CachedState {
        let key = cacheKeyString(of: file, side: side, modified: modified)
        guard let hit = cache.value(forKey: key) else { return .miss }
        return hit.map(CachedState.hit) ?? .unavailable
    }

    /// The thumbnail already made for a file at a size, without waiting for one.
    func cachedThumbnail(of file: URL, side: CGFloat, modified: Date? = nil) -> NSImage? {
        cachedEntry(of: file, side: side, modified: modified)?.image
    }

    /// The thumbnail and measured picture ink already cached for a file at a size.
    func cachedEntry(of file: URL, side: CGFloat, modified: Date? = nil) -> LoadedThumbnail? {
        if case .hit(let loaded) = cachedState(of: file, side: side, modified: modified) {
            return loaded
        }
        return nil
    }

    /// A thumbnail of a file fitting a square of `side` points, or nil when Quick Look
    /// can draw none.
    func thumbnail(of file: URL, side: CGFloat, scale: CGFloat, modified: Date? = nil) async -> NSImage? {
        await load(of: file, side: side, scale: scale, modified: modified)?.image
    }

    /// Loads a thumbnail together with its precomputed picture ink (off the main actor).
    func load(of file: URL, side: CGFloat, scale: CGFloat, modified: Date? = nil) async -> LoadedThumbnail? {
        let keyString = cacheKeyString(of: file, side: side, modified: modified)
        if let hit = cache.value(forKey: keyString) {
            return hit
        }
        guard !Task.isCancelled else { return nil }

        let entry: InFlightLoad
        if let existing = inFlight[keyString] {
            entry = existing
        } else {
            let created = InFlightLoad()
            inFlight[keyString] = created
            created.task = Task<Void, Never> { @MainActor [weak self, created] in
                guard let self else {
                    let pending = created.waiters
                    created.waiters.removeAll()
                    pending.values.forEach { $0.resume(returning: nil) }
                    return
                }
                guard await self.gate.acquire() else {
                    self.completeLoad(key: keyString, entry: created, result: nil, cancelled: true)
                    return
                }
                let loaded: LoadedThumbnail? = (Task.isCancelled || created.isCancelled)
                    ? nil
                    : await self.generate(file, side, scale)
                await self.gate.release()
                let cancelled = Task.isCancelled || created.isCancelled
                self.completeLoad(key: keyString, entry: created, result: cancelled ? nil : loaded, cancelled: cancelled)
            }
            entry = created
        }

        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || entry.isCancelled {
                    continuation.resume(returning: nil)
                    if entry.waiters.isEmpty {
                        cancelWaiter(waiterID, key: keyString, entry: entry)
                    }
                    return
                }
                entry.waiters[waiterID] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelWaiter(waiterID, key: keyString, entry: entry)
            }
        }
    }

    private func cancelWaiter(_ waiterID: UUID, key: String, entry: InFlightLoad) {
        if let continuation = entry.waiters.removeValue(forKey: waiterID) {
            continuation.resume(returning: nil)
        }
        if entry.waiters.isEmpty {
            entry.isCancelled = true
            entry.task?.cancel()
            entry.task = nil
            if inFlight[key] === entry {
                inFlight[key] = nil
            }
        }
    }

    private func completeLoad(key: String, entry: InFlightLoad, result: LoadedThumbnail?, cancelled: Bool) {
        if inFlight[key] === entry {
            inFlight[key] = nil
        }
        entry.task = nil
        if !cancelled {
            cache.insert(
                result,
                forKey: key,
                cost: result.map { Self.cost(of: $0.image) } ?? 1
            )
        }
        let pending = entry.waiters
        entry.waiters.removeAll()
        let delivered = cancelled ? nil : result
        for continuation in pending.values {
            continuation.resume(returning: delivered)
        }
    }

    private static func defaultGenerate(of file: URL, side: CGFloat, scale: CGFloat) async -> LoadedThumbnail? {
        let request = QLThumbnailGenerator.Request(
            fileAt: file, size: CGSize(width: side, height: side), scale: scale, representationTypes: .thumbnail
        )
        let boxedRequest = UncheckedSendable(value: request)
        let isPicture = isPictureFile(file)
        let representation = await withTaskCancellationHandler {
            try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(boxedRequest.value)
        }
        guard !Task.isCancelled else { return nil }
        if let representation {
            let image = representation.nsImage
            let cgImage = representation.cgImage
            let ink = isPicture ? await Task.detached(priority: .utility) { PictureInk(cgImage) }.value : nil
            return Task.isCancelled ? nil : LoadedThumbnail(image: image, ink: ink)
        }
        guard !Task.isCancelled, let scaled = await scaledCGImage(of: file, pixels: Int(side * scale)) else {
            return nil
        }
        return LoadedThumbnail(image: NSImage(cgImage: scaled.cgImage, size: .zero), ink: scaled.ink)
    }

    /// An image file scaled down so its longer side is at most `pixels`, read away from
    /// the main thread; nil for a file that is not an image ImageIO can read.
    private nonisolated static func scaledCGImage(of file: URL, pixels: Int) async -> (cgImage: CGImage, ink: PictureInk?)? {
        guard isPictureFile(file) else { return nil }
        return await Task.detached(priority: .utility) { () -> (cgImage: CGImage, ink: PictureInk?)? in
            guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels,
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return (cgImage, PictureInk(cgImage))
        }.value
    }
}
