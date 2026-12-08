import XCTest

@MainActor
final class BillsSessionTests: XCTestCase {
    private var server: MockImmich { MockImmich.current }

    override func setUp() async throws {
        MockImmich.current = MockImmich()
    }

    private let defaultTags = ToolReviewTagSettings(reviewTagName: "bills-reviewed", offerReviewed: false)

    func testScanAndSortOrders() async {
        server.add(.init(id: "b1", fileName: "b1.jpg", localDateTime: "2026-06-01T10:00:00.000Z", fileSize: 100))
        server.add(.init(id: "b2", fileName: "b2.jpg", localDateTime: "2026-06-03T10:00:00.000Z", fileSize: 50))
        server.add(.init(id: "b3", fileName: "b3.jpg", localDateTime: "2026-06-02T10:00:00.000Z", fileSize: 300))
        server.setSmartSearchResults(["b2", "b1", "b3"])

        let session = BillsSession(client: MockImmich.client())
        await session.scan(tags: defaultTags)
        XCTAssertEqual(session.candidates.map(\.id), ["b2", "b1", "b3"])

        session.sortOrder = .newestFirst
        session.rebuildCandidates()
        XCTAssertEqual(session.candidates.map(\.id), ["b2", "b3", "b1"])

        session.sortOrder = .oldestFirst
        session.rebuildCandidates()
        XCTAssertEqual(session.candidates.map(\.id), ["b1", "b3", "b2"])

        session.sortOrder = .largestFirst
        session.rebuildCandidates()
        XCTAssertEqual(session.candidates.map(\.id), ["b3", "b1", "b2"])
    }

    func testMoveToAlbumAndUndo() async throws {
        server.add(.init(id: "b1", fileName: "b1.jpg"))
        server.add(.init(id: "b2", fileName: "b2.jpg"))
        server.setSmartSearchResults(["b1", "b2"])
        server.addAlbum(id: "alb-expenses", name: "Expenses")

        let session = BillsSession(client: MockImmich.client())
        await session.scan(tags: defaultTags)
        XCTAssertEqual(session.candidates.map(\.id), ["b1", "b2"])

        let album = ImmichAlbum(id: "alb-expenses", albumName: "Expenses", assetCount: 0,
                                albumThumbnailAssetId: nil, startDate: nil, endDate: nil, updatedAt: nil)
        try await session.moveToAlbum([session.candidates[0]], album: album)
        await session.waitForTagging()

        XCTAssertEqual(session.candidates.map(\.id), ["b2"])
        XCTAssertTrue(server.isTagged("b1", with: "bills-reviewed"))
        XCTAssertEqual(server.requests("PUT", "/api/albums/alb-expenses/assets").count, 1)

        let focus = session.undo()
        await session.waitForTagging()
        XCTAssertEqual(focus, "b1")
        XCTAssertEqual(session.candidates.map(\.id), ["b1", "b2"])
        XCTAssertFalse(server.isTagged("b1", with: "bills-reviewed"))
        XCTAssertEqual(server.requests("DELETE", "/api/albums/alb-expenses/assets").count, 1)
    }

    func testMarkForDeletionAndCommit() async throws {
        server.add(.init(id: "b1", fileName: "b1.jpg"))
        server.add(.init(id: "b2", fileName: "b2.jpg"))
        server.setSmartSearchResults(["b1", "b2"])

        let session = BillsSession(client: MockImmich.client())
        await session.scan(tags: defaultTags)

        session.markForDeletion([session.candidates[0]])
        XCTAssertEqual(session.candidates.map(\.id), ["b2"])
        XCTAssertEqual(session.marked.map(\.id), ["b1"])

        let trashed = try await session.commitMarked()
        XCTAssertEqual(trashed.map(\.id), ["b1"])
        XCTAssertTrue(session.marked.isEmpty)
        XCTAssertEqual(server.requests("DELETE", "/api/assets").count, 1)
    }

    func testScreenshotsSelectionFiltersNonScreenshots() async {
        server.add(.init(id: "photo", fileName: "IMG_0001.jpg", mimeType: "image/jpeg", cameraMake: "Apple"))
        server.add(.init(id: "shotName", fileName: "Screenshot 2026-06-01.png", mimeType: "image/png"))
        server.add(.init(id: "shotPNG", fileName: "IMG_0002.PNG", mimeType: "image/png"))

        let settings = SettingsStore()
        settings.alsoDeleteFromPhotos = false
        let session = CullSession(settings: settings, client: MockImmich.client(), selection: .screenshots)
        await session.start()

        XCTAssertEqual(Set(session.queue.map(\.id)), ["shotName", "shotPNG"])
    }
}
