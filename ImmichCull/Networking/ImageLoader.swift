#if canImport(UIKit)
import UIKit
/// The platform's bitmap image type. iOS uses `UIImage`; macOS uses `NSImage`.
public typealias PlatformImage = UIImage
#else
import AppKit
import ImageIO
public typealias PlatformImage = NSImage
#endif

/// Limits concurrent image fetches and decodes so mounting 60–150 grid cells
/// on initial load never stampedes the server, CPU cores, or main thread.
/// High-priority requests (deck cards, Similar Photos previews) jump ahead of
/// background grid/sidebar thumbnails so the active photo never stalls behind
/// a queue of list thumbnails.
private actor ImageFetchLimiter {
    private let limit: Int
    private var active = 0
    private var highPriorityWaiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []
    private var normalWaiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    init(limit: Int) {
        self.limit = limit
    }

    func acquire(highPriority: Bool) async throws {
        try Task.checkCancellation()
        if active < limit {
            active += 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if highPriority {
                    highPriorityWaiters.append((id, continuation))
                } else {
                    normalWaiters.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    func release() {
        if !highPriorityWaiters.isEmpty {
            let next = highPriorityWaiters.removeFirst()
            next.continuation.resume()
            return
        }
        if !normalWaiters.isEmpty {
            let next = normalWaiters.removeFirst()
            next.continuation.resume()
            return
        }
        active = max(0, active - 1)
    }

    private func cancelWaiter(id: UUID) {
        if let index = highPriorityWaiters.firstIndex(where: { $0.id == id }) {
            let waiter = highPriorityWaiters.remove(at: index)
            waiter.continuation.resume(throwing: CancellationError())
            return
        }
        if let index = normalWaiters.firstIndex(where: { $0.id == id }) {
            let waiter = normalWaiters.remove(at: index)
            waiter.continuation.resume(throwing: CancellationError())
        }
    }
}

/// Fetches authenticated Immich images, cached in memory only (see `init`).
///
/// Maintains both a memory-only `URLCache` for raw responses and an in-memory
/// `NSCache` of pre-decoded bitmaps so prefetched cards and recycled grid cells
/// display immediately without blocking the main thread on JPEG/HEIC decoding.
/// Downloads are bounded to 8 concurrent slots, deduplicated per URL, and
/// cancelled automatically when all callers awaiting a scrolled-off URL cancel.
final class ImageLoader: @unchecked Sendable {
    static let shared = ImageLoader()

    private struct SendableImage: @unchecked Sendable {
        let value: PlatformImage
    }

    private struct InFlightEntry {
        let id: UUID
        let task: Task<SendableImage, Error>
        var waiters: Set<UUID>
    }

    private let session: URLSession
    private let limiter = ImageFetchLimiter(limit: 8)
    private let decodedCache: NSCache<NSURL, PlatformImage> = {
        let cache = NSCache<NSURL, PlatformImage>()
        cache.countLimit = 600
        cache.totalCostLimit = 128 * 1024 * 1024
        return cache
    }()
    private let lock = NSLock()
    private var cacheGeneration: UInt64 = 0
    private var inFlight: [URL: InFlightEntry] = [:]
    private var prefetchTasks: [URL: Task<Void, Never>] = [:]

    /// `configuration` is injected by unit tests; production uses `shared`.
    init(configuration: URLSessionConfiguration? = nil) {
        if let configuration {
            session = URLSession(configuration: configuration)
        } else {
            // Memory-only: these are the user's private photos fetched with an API
            // key, so nothing is persisted to disk where it would outlive a sign-out.
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = URLCache(memoryCapacity: 128 * 1024 * 1024, diskCapacity: 0)
            config.requestCachePolicy = .returnCacheDataElseLoad
            config.httpMaximumConnectionsPerHost = 8
            config.timeoutIntervalForRequest = 30
            session = URLSession(configuration: config)
        }
    }

    /// Synchronous decoded-cache lookup so views can render prefetched cards
    /// immediately without flashing a placeholder frame.
    func cachedImage(for url: URL) -> PlatformImage? {
        decodedCache.object(forKey: url as NSURL)
    }

    /// Drops every cached image and cancels pending downloads; call when the
    /// server or account changes.
    func clearCache() {
        let (inFlightTasks, pendingPrefetches): ([Task<SendableImage, Error>], [Task<Void, Never>]) = lock.withLock {
            cacheGeneration &+= 1
            let active = inFlight.values.map(\.task)
            inFlight.removeAll()
            let pending = Array(prefetchTasks.values)
            prefetchTasks.removeAll()
            return (active, pending)
        }
        for task in inFlightTasks { task.cancel() }
        for task in pendingPrefetches { task.cancel() }
        decodedCache.removeAllObjects()
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    func image(at url: URL, apiKey: String) async throws -> PlatformImage {
        if let cached = decodedCache.object(forKey: url as NSURL) {
            return cached
        }
        try Task.checkCancellation()

        let waiterID = UUID()
        let highPriority = url.query()?.contains("size=thumbnail") != true
        let (entryID, task): (UUID, Task<SendableImage, Error>) = lock.withLock {
            if var existing = inFlight[url], !existing.task.isCancelled {
                existing.waiters.insert(waiterID)
                inFlight[url] = existing
                return (existing.id, existing.task)
            }
            let gen = cacheGeneration
            let newID = UUID()
            let created = Task.detached(priority: highPriority ? .userInitiated : .medium) { [self] in
                try await fetchAndDecode(url: url, apiKey: apiKey, generation: gen,
                                         entryID: newID, highPriority: highPriority)
            }
            inFlight[url] = InFlightEntry(id: newID, task: created, waiters: [waiterID])
            return (newID, created)
        }

        defer { removeWaiter(waiterID, for: url, entryID: entryID) }

        let result = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            // Idempotent waiter removal: once the last waiter cancels, immediately
            // evict and cancel the task so neither the limiter slot nor any new
            // caller for the same URL is blocked by a doomed task.
            self.removeWaiter(waiterID, for: url, entryID: entryID)
        }
        return result.value
    }

    /// Fire-and-forget warm-up of the decoded cache for upcoming cards.
    func prefetch(url: URL, apiKey: String) {
        if decodedCache.object(forKey: url as NSURL) != nil { return }
        lock.withLock {
            guard prefetchTasks[url] == nil, inFlight[url] == nil else { return }
            let task = Task.detached(priority: .utility) { [self] in
                _ = try? await image(at: url, apiKey: apiKey)
                lock.withLock { _ = prefetchTasks.removeValue(forKey: url) }
            }
            prefetchTasks[url] = task
        }
    }

    private func removeWaiter(_ waiterID: UUID, for url: URL, entryID: UUID) {
        let taskToCancel: Task<SendableImage, Error>? = lock.withLock {
            guard var entry = inFlight[url], entry.id == entryID else { return nil }
            entry.waiters.remove(waiterID)
            if entry.waiters.isEmpty {
                inFlight.removeValue(forKey: url)
                return entry.task
            }
            inFlight[url] = entry
            return nil
        }
        taskToCancel?.cancel()
    }

    private func fetchAndDecode(url: URL, apiKey: String, generation: UInt64,
                                entryID: UUID, highPriority: Bool) async throws -> SendableImage {
        defer {
            lock.withLock {
                if inFlight[url]?.id == entryID {
                    inFlight.removeValue(forKey: url)
                }
            }
        }
        try await limiter.acquire(highPriority: highPriority)
        defer { Task { await limiter.release() } }
        try Task.checkCancellation()

        var request = URLRequest(url: url)
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()

        guard let http = response as? HTTPURLResponse else { throw ImmichError.badResponse }
        // Immich 404s previews it hasn't generated (and assets that are gone),
        // which callers handle by falling back to the original.
        guard http.statusCode != 404 else { throw ImmichError.notFound }
        // Kept apart from `badResponse` (undecodable data), which Bad Photos
        // reads as a corrupt file: a struggling server says nothing about it.
        guard (200..<300).contains(http.statusCode) else {
            throw ImmichError.http(status: http.statusCode, message: nil)
        }

        let maxPixelSize = url.query()?.contains("size=thumbnail") == true ? 600 : 2560
        guard let (ready, cost) = Self.decodeOffMainThread(data, maxPixelSize: maxPixelSize) else {
            throw ImmichError.badResponse
        }

        let stillCurrent = lock.withLock { cacheGeneration == generation }
        if stillCurrent {
            decodedCache.setObject(ready, forKey: url as NSURL, cost: max(1, cost))
        }
        return SendableImage(value: ready)
    }

    /// Forces bitmap decompression (and downsampling of huge originals) on the
    /// calling background thread so SwiftUI never stalls `@MainActor` or blows
    /// up RAM decoding 48MP originals during draw.
    private static func decodeOffMainThread(_ data: Data, maxPixelSize: Int) -> (PlatformImage, Int)? {
        #if canImport(UIKit)
        guard let decoded = UIImage(data: data) else { return nil }
        let ready = decoded.preparingForDisplay() ?? decoded
        let cost = Int(ready.size.width * ready.scale * ready.size.height * ready.scale * 4)
        return (ready, cost)
        #else
        if let source = CGImageSourceCreateWithData(data as CFData, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                let size = NSSize(width: cgImage.width, height: cgImage.height)
                let image = NSImage(cgImage: cgImage, size: size)
                let cost = cgImage.bytesPerRow * cgImage.height
                return (image, cost)
            }
        }
        guard let fallback = NSImage(data: data) else { return nil }
        return (fallback, max(data.count, Int(fallback.size.width * fallback.size.height * 4)))
        #endif
    }
}
