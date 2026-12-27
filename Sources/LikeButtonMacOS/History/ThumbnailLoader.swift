// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import ImageIO
import LikeButtonCore
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Bounded thumbnail cache for locally available store files.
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
        weak var previous: CacheNode?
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
        let generation: UInt64

        init(generation: UInt64) { self.generation = generation }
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
    private let generate: @MainActor (_ file: URL, _ side: CGFloat, _ scale: CGFloat, _ bindingID: RootBindingID?) async -> LoadedThumbnail?
    private let isDataless: @MainActor (URL) -> Bool
    private let usesCustomDatalessCheck: Bool
    private var generation: UInt64 = 0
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
        isDataless: (@MainActor (URL) -> Bool)? = nil,
        generate: Generator? = nil
    ) {
        self.usesCustomDatalessCheck = isDataless != nil
        self.isDataless = isDataless ?? FileAvailability.isDataless
        self.gate = ConcurrencyGate(limit: maxConcurrentLoads)
        if let generate {
            self.generate = { file, side, scale, _ in
                await generate(file, side, scale)
            }
        } else {
            self.generate = { file, side, scale, bindingID in
                await Self.defaultGenerate(of: file, side: side, scale: scale, bindingID: bindingID)
            }
        }
        // Cap cached bitmaps by entry count and approximate pixel-byte budget (default 128 MB)
        // so rapid grid scrolling over large libraries stays bounded on memory.
        self.cache = BoundedLRUCache(
            maximumEntryCount: maximumEntryCount,
            maximumByteCost: maximumByteCost
        )
    }

    func clearCache() {
        generation &+= 1
        for entry in inFlight.values { entry.task?.cancel() }
        inFlight.removeAll()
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

    private func requestKey(of file: URL, side: CGFloat, scale: CGFloat, modified: Date?, unavailable: Bool) -> String {
        let timestamp = (modified ?? (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate)?.timeIntervalSince1970 ?? 0
        return "\(file.path(percentEncoded: false))|\(timestamp)|\(side)|\(scale)|\(unavailable)|\(generation)"
    }

    private func isUnavailable(_ file: URL) -> Bool {
        if PreviewSafety.isExcludedFromSystemPreview(url: file) {
            return true
        }
        guard let metadata = SnapshotEntryCache.FileStat.of(file), !metadata.isDirectory, !metadata.hasDatalessFlag else {
            return true
        }
        return isDataless(file) || FileAvailability.hasCloudPlaceholder(for: file)
    }

    private nonisolated static func checkOffMainUnavailable(_ file: URL, bindingID: RootBindingID?) async -> Bool {
        if PreviewSafety.isExcludedFromSystemPreview(url: file) {
            return true
        }
        return await Task.detached(priority: .utility) {
            let probe: @Sendable () -> Bool = {
                guard let metadata = SnapshotEntryCache.FileStat.of(file),
                      !metadata.isDirectory,
                      !metadata.hasDatalessFlag
                else {
                    return true
                }
                return FileAvailability.isDataless(file) || FileAvailability.hasCloudPlaceholder(for: file)
            }
            if let bindingID {
                return (try? RootIOExecutor.shared.perform(for: bindingID, probe)) ?? true
            }
            return probe()
        }.value
    }

    /// Derive the task identity and display state without blocking `MainActor` on filesystem
    /// `stat()` syscalls when snapshot metadata (`modified` and `isDataless`) is already known.
    func lookup(
        of file: URL,
        side: CGFloat,
        scale: CGFloat,
        modified: Date? = nil,
        isDataless knownDataless: Bool? = nil
    ) -> (version: String, state: CachedState) {
        if PreviewSafety.isExcludedFromSystemPreview(url: file) {
            let key = requestKey(of: file, side: side, scale: scale, modified: modified, unavailable: true)
            return (key, .unavailable)
        }
        if knownDataless == true {
            let key = requestKey(of: file, side: side, scale: scale, modified: modified, unavailable: true)
            return (key, .unavailable)
        }
        if !usesCustomDatalessCheck, knownDataless == false, let modified {
            let key = requestKey(of: file, side: side, scale: scale, modified: modified, unavailable: false)
            guard let hit = cache.value(forKey: key) else { return (key, .miss) }
            return (key, hit.map(CachedState.hit) ?? .unavailable)
        }
        let unavailable = isUnavailable(file)
        let key = requestKey(of: file, side: side, scale: scale, modified: modified, unavailable: unavailable)
        guard !unavailable else { return (key, .unavailable) }
        guard let hit = cache.value(forKey: key) else { return (key, .miss) }
        return (key, hit.map(CachedState.hit) ?? .unavailable)
    }

    /// A thumbnail of a file fitting a square of `side` points, or nil when Quick Look
    /// can draw none.
    func thumbnail(
        of file: URL,
        side: CGFloat,
        scale: CGFloat,
        modified: Date? = nil,
        isDataless knownDataless: Bool? = nil,
        bindingID: RootBindingID? = nil
    ) async -> NSImage? {
        await load(of: file, side: side, scale: scale, modified: modified, isDataless: knownDataless, bindingID: bindingID)?.image
    }

    /// Loads a thumbnail together with its precomputed picture ink (off the main actor).
    func load(
        of file: URL,
        side: CGFloat,
        scale: CGFloat,
        modified: Date? = nil,
        isDataless knownDataless: Bool? = nil,
        bindingID: RootBindingID? = nil
    ) async -> LoadedThumbnail? {
        guard !PreviewSafety.isExcludedFromSystemPreview(url: file), knownDataless != true else { return nil }
        let deferAvailabilityOffMain = !usesCustomDatalessCheck && knownDataless == false && modified != nil
        if !deferAvailabilityOffMain {
            guard !isUnavailable(file) else { return nil }
        }
        let keyString = requestKey(of: file, side: side, scale: scale, modified: modified, unavailable: false)
        if let hit = cache.value(forKey: keyString) {
            return hit
        }
        guard !Task.isCancelled else { return nil }

        let entry: InFlightLoad
        if let existing = inFlight[keyString] {
            entry = existing
        } else {
            let created = InFlightLoad(generation: generation)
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
                let unavailableBefore: Bool
                if deferAvailabilityOffMain {
                    unavailableBefore = await Self.checkOffMainUnavailable(file, bindingID: bindingID)
                } else {
                    unavailableBefore = false
                }
                let loaded: LoadedThumbnail? = (Task.isCancelled || created.isCancelled || unavailableBefore)
                    ? nil
                    : await self.generate(file, side, scale, bindingID)
                await self.gate.release()
                let unavailableAfter: Bool
                if unavailableBefore {
                    unavailableAfter = true
                } else if deferAvailabilityOffMain {
                    unavailableAfter = await Self.checkOffMainUnavailable(file, bindingID: bindingID)
                } else {
                    unavailableAfter = self.isUnavailable(file)
                }
                let cancelled = Task.isCancelled || created.isCancelled || unavailableAfter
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
        let obsolete = cancelled || entry.generation != generation
        if !obsolete {
            cache.insert(
                result,
                forKey: key,
                cost: result.map { Self.cost(of: $0.image) } ?? 1
            )
        }
        let pending = entry.waiters
        entry.waiters.removeAll()
        let delivered = obsolete ? nil : result
        for continuation in pending.values {
            continuation.resume(returning: delivered)
        }
    }

    private static func defaultGenerate(
        of file: URL,
        side: CGFloat,
        scale: CGFloat,
        bindingID: RootBindingID? = nil
    ) async -> LoadedThumbnail? {
        guard !PreviewSafety.isExcludedFromSystemPreview(url: file) else { return nil }
        let isPicture = isPictureFile(file)
        if isPicture, let scaled = await scaledCGImage(of: file, pixels: Int(side * scale), bindingID: bindingID) {
            return Task.isCancelled ? nil : LoadedThumbnail(image: NSImage(cgImage: scaled.cgImage, size: .zero), ink: scaled.ink)
        }
        guard !Task.isCancelled else { return nil }

        // Quick Look may reopen its input in another process. Give it only a private local copy,
        // routing mounted-root reads through that binding's isolated worker lane.
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let localFile = await Task.detached(priority: .utility) {
            let stage: @Sendable () throws -> URL = {
                try VerifiedPath.withLocalFileAccess {
                    guard !FileAvailability.isDataless(file), !FileAvailability.hasCloudPlaceholder(for: file) else {
                        throw LocalFileReadError.datalessCloudFile
                    }
                    return try VerifiedPath.stageRegularFile(
                        file, into: directory, fileName: file.lastPathComponent, maximumBytes: 250 * 1024 * 1024,
                        preserveMetadata: false
                    ).url
                }
            }
            if let bindingID {
                return try? RootIOExecutor.shared.perform(for: bindingID, stage)
            }
            return try? stage()
        }.value
        guard let localFile, !Task.isCancelled else { return nil }
        let request = QLThumbnailGenerator.Request(
            fileAt: localFile, size: CGSize(width: side, height: side), scale: scale, representationTypes: .thumbnail
        )
        let boxedRequest = UncheckedSendable(value: request)
        let representation = await withTaskCancellationHandler {
            try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(boxedRequest.value)
        }
        guard !Task.isCancelled, let representation else { return nil }
        let image = representation.nsImage
        let graphic = representation.cgImage
        let ink = isPicture ? await Task.detached(priority: .utility) { PictureInk(graphic) }.value : nil
        return Task.isCancelled ? nil : LoadedThumbnail(image: image, ink: ink)
    }

    /// An image file scaled down so its longer side is at most `pixels`, read away from
    /// the main thread (and on the binding's isolated worker when mounted); nil for a file
    /// that is not an image ImageIO can read.
    private nonisolated static func scaledCGImage(
        of file: URL,
        pixels: Int,
        bindingID: RootBindingID? = nil
    ) async -> (cgImage: CGImage, ink: PictureInk?)? {
        let decode = Task.detached(priority: .utility) { () -> (cgImage: CGImage, ink: PictureInk?)? in
            guard !Task.isCancelled else { return nil }
            let data: Data?
            if let bindingID {
                data = try? RootIOExecutor.shared.perform(for: bindingID) {
                    try VerifiedPath.localData(file, limit: 50 * 1024 * 1024)
                }
            } else {
                data = try? VerifiedPath.localData(file, limit: 50 * 1024 * 1024)
            }
            guard let data, !Task.isCancelled,
                  let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels,
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  !Task.isCancelled else { return nil }
            return (cgImage, PictureInk(cgImage))
        }
        return await withTaskCancellationHandler {
            await decode.value
        } onCancel: {
            decode.cancel()
        }
    }
}
