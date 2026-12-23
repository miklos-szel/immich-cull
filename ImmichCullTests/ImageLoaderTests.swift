import XCTest
import AppKit

/// Verifies `ImageLoader` waiter deduplication and cancellation semantics so
/// cancelling a scrolled-off or replaced view never poisons another view
/// requesting the same URL.
final class ImageLoaderTests: XCTestCase {
    private final class StubImageProtocol: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data, TimeInterval))?

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        private var workItem: DispatchWorkItem?

        override func startLoading() {
            guard let handler = Self.handler, let url = request.url else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let (status, data, delay) = handler(request)
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let response = HTTPURLResponse(url: url, statusCode: status,
                                               httpVersion: "HTTP/1.1", headerFields: nil)!
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: data)
                self.client?.urlProtocolDidFinishLoading(self)
            }
            workItem = item
            if delay > 0 {
                DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: item)
            } else {
                DispatchQueue.global().async(execute: item)
            }
        }

        override func stopLoading() {
            workItem?.cancel()
            workItem = nil
        }
    }

    private static let pngData: Data = {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        return rep.representation(using: .png, properties: [:])!
    }()

    private func makeLoader() -> ImageLoader {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubImageProtocol.self]
        config.urlCache = nil
        return ImageLoader(configuration: config)
    }

    override func tearDown() {
        StubImageProtocol.handler = nil
        super.tearDown()
    }

    /// Bad Photos reads `badResponse` as "this file is corrupt".
    func testAServerErrorIsNotReportedAsABadImage() async {
        StubImageProtocol.handler = { _ in (503, Data(), 0) }
        do {
            _ = try await makeLoader().image(at: URL(string: "https://img.test/a")!, apiKey: "k")
            XCTFail("expected an error")
        } catch ImmichError.http(let status, _) {
            XCTAssertEqual(status, 503)
        } catch {
            XCTFail("got \(error)")
        }
    }

    func testCancellingOneWaiterDoesNotFailOtherWaiterForSameURL() async throws {
        let loader = makeLoader()
        let url = URL(string: "http://mock.local/api/assets/1/thumbnail?size=preview")!
        let countLock = NSLock()
        nonisolated(unsafe) var requestCount = 0
        StubImageProtocol.handler = { _ in
            countLock.withLock { requestCount += 1 }
            return (200, Self.pngData, 0.12)
        }

        let waiter1 = Task { try await loader.image(at: url, apiKey: "k") }
        let waiter2 = Task { try await loader.image(at: url, apiKey: "k") }

        try await Task.sleep(for: .milliseconds(20))
        waiter1.cancel()

        let img = try await waiter2.value
        XCTAssertGreaterThan(img.size.width, 0)
        XCTAssertEqual(countLock.withLock { requestCount }, 1, "should deduplicate into one network fetch")
    }

    func testCancellingSoleWaiterDoesNotPoisonSubsequentCaller() async throws {
        let loader = makeLoader()
        let url = URL(string: "http://mock.local/api/assets/2/thumbnail?size=preview")!
        StubImageProtocol.handler = { _ in (200, Self.pngData, 0.08) }

        let first = Task { try await loader.image(at: url, apiKey: "k") }
        try await Task.sleep(for: .milliseconds(15))
        first.cancel()

        // Immediately start a new caller for the same URL: must NOT attach to
        // the cancelled task and fail.
        let img = try await loader.image(at: url, apiKey: "k")
        XCTAssertGreaterThan(img.size.width, 0)
    }
}
