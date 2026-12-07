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
private actor ImageFetchLimiter {
    private let limit: Int
    private var active = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    init(limit: Int) {
        self.limit = limit
    }

    func acquire() async throws {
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
                } else {
                    waiters.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    func release() {
        while !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume()
            return
        }
        active = max(0, active - 1)
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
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
        let task: Task<SendableImage, Error>
        var waiters: Int
    }

    private let session: URLSession
    private let limiter = ImageFetchLimiter(limit: 4)
    private let decodedCache: NSCache<NSURL, PlatformImage> = {
        let cache = NSCache<NSURL, PlatformImage>()
        cache.countLimit = 300
        cache.totalCostLimit = 128 * 1024 * 1024
        return cache
    }()
    private let lock = NSLock()
    private var cacheGeneration: UInt64 = 0
    private var inFlight: [URL: InFlightEntry] = [:]
    private var prefetchTasks: [URL: Task<Void, Never>] = [:]

    private init() {
        // Memory-only: these are the user's private photos fetched with an API
        // key, so nothing is persisted to disk where it would outlive a sign-out.
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = URLCache(memoryCapacity: 128 * 1024 * 1024, diskCapacity: 0)
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpMaximumConnectionsPerHost = 8
        session = URLSession(configuration: config)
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

        let task: Task<SendableImage, Error> = lock.withLock {
            if var existing = inFlight[url] {
                existing.waiters += 1
                inFlight[url] = existing
                return existing.task
            }
            let gen = cacheGeneration
            let created = Task.detached(priority: .medium) { [self] in
                try await fetchAndDecode(url: url, apiKey: apiKey, generation: gen)
            }
            inFlight[url] = InFlightEntry(task: created, waiters: 1)
            return created
        }

        defer { decrementWaiter(for: url, task: task) }

        let result = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            // Decrement early on cancellation so scrolling past rows frees
            // network/decode slots immediately once no view wants this URL.
            self.cancelIfNoOtherWaiters(for: url, task: task)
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

    private func decrementWaiter(for url: URL, task: Task<SendableImage, Error>) {
        let shouldCancel: Bool = lock.withLock {
            guard var entry = inFlight[url], entry.task == task else { return false }
            entry.waiters = max(0, entry.waiters - 1)
            if entry.waiters == 0 {
                inFlight.removeValue(forKey: url)
                return true
            }
            inFlight[url] = entry
            return false
        }
        if shouldCancel { task.cancel() }
    }

    private func cancelIfNoOtherWaiters(for url: URL, task: Task<SendableImage, Error>) {
        let shouldCancel: Bool = lock.withLock {
            guard let entry = inFlight[url], entry.task == task else { return false }
            return entry.waiters <= 1
        }
        if shouldCancel { task.cancel() }
    }

    private func fetchAndDecode(url: URL, apiKey: String, generation: UInt64) async throws -> SendableImage {
        defer {
            lock.withLock { _ = inFlight.removeValue(forKey: url) }
        }
        try await limiter.acquire()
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
        guard (200..<300).contains(http.statusCode) else {
            throw ImmichError.badResponse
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
