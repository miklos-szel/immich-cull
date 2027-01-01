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
        // Defaults to Newest First (date descending).
        XCTAssertEqual(session.sortOrder, .newestFirst)
        XCTAssertEqual(session.candidates.map(\.id), ["b2", "b3", "b1"])

        session.sortOrder = .bestMatch
        session.rebuildCandidates()
        XCTAssertEqual(session.candidates.map(\.id), ["b2", "b1", "b3"])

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

    private let expenses = ImmichAlbum(id: "alb-expenses", albumName: "Expenses", assetCount: 0,
                                       albumThumbnailAssetId: nil, startDate: nil, endDate: nil, updatedAt: nil)

    private func scannedSession(_ count: Int, members: [String] = []) async -> BillsSession {
        let ids = (0..<count).map { "b\($0)" }
        for id in ids { server.add(.init(id: id, fileName: "\(id).jpg")) }
        server.setSmartSearchResults(ids)
        server.addAlbum(id: "alb-expenses", name: "Expenses", members: members)
        let session = BillsSession(client: MockImmich.client())
        await session.scan(tags: defaultTags)
        return session
    }

    func testUndoingAMoveKeepsAMembershipThatWasAlreadyThere() async throws {
        let session = await scannedSession(2, members: ["b0"])
        try await session.moveToAlbum(session.candidates, album: expenses)
        session.undo()
        await session.waitForTagging()
        XCTAssertEqual(server.members(of: "alb-expenses"), ["b0"])
        XCTAssertEqual(session.candidates.map(\.id), ["b0", "b1"])
    }

    func testAPhotoTheAlbumRefusesStaysInTheList() async throws {
        let session = await scannedSession(2)
        server.albumRejects = ["b0"]
        try await session.moveToAlbum(session.candidates, album: expenses)
        await session.waitForTagging()
        XCTAssertEqual(session.candidates.map(\.id), ["b0"])
        XCTAssertFalse(server.isTagged("b0", with: "bills-reviewed"))
    }

    func testDeckStaysPutWhileAMoveIsInFlight() async throws {
        let session = await scannedSession(3)
        let deck = BillsDeckSession(session: session)
        deck.keepCurrent()
        let move = try XCTUnwrap(deck.moveCurrent(to: expenses))
        // At once, before the move's task has had a chance to run.
        deck.keepCurrent()
        deck.goToPrevious()
        deck.jump(to: deck.queue[1])
        deck.pickCompareLeft()
        let moved = try await move.value
        XCTAssertTrue(moved)
        XCTAssertEqual(deck.queue.map(\.id), ["b2"])
        XCTAssertEqual(server.members(of: "alb-expenses"), ["b1"])
        XCTAssertEqual(deck.movedCount, 1)
        XCTAssertEqual(deck.keptCount, 1)
        XCTAssertFalse(deck.isMoving)
        // Or its tag writes land on the next test's server.
        await session.waitForTagging()
    }

    func testDeckBackThenActAgainCountsAndQueuesOnce() async {
        let session = await scannedSession(2)
        let deck = BillsDeckSession(session: session)
        deck.keepCurrent()
        deck.goToPrevious()
        deck.keepCurrent()
        XCTAssertEqual(deck.keptCount, 1)
        deck.goToPrevious()
        deck.trashCurrent()
        XCTAssertEqual(deck.keptCount, 0)
        XCTAssertEqual(deck.trashedCount, 1)
        deck.undo()
        deck.undo()
        XCTAssertEqual(deck.queue.map(\.id), ["b0", "b1"])
        XCTAssertEqual(deck.keptCount, 1, "the first keep is still in effect")
        XCTAssertEqual(deck.totalCount, 2)
        XCTAssertTrue(session.marked.isEmpty)
        // Or its tag writes land on the next test's server.
        await session.waitForTagging()
    }

    func testDeckCannotUndoATrashThatWasSent() async throws {
        let session = await scannedSession(3)
        let deck = BillsDeckSession(session: session)
        deck.trashCurrent()
        _ = try await session.commitMarked()
        XCTAssertFalse(deck.canUndo)
        deck.keepCurrent()
        deck.undo()
        deck.undo()
        XCTAssertEqual(deck.queue.map(\.id), ["b1", "b2"])
        // Or its tag writes land on the next test's server.
        await session.waitForTagging()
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
