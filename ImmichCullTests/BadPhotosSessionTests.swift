import XCTest

/// Verifies `BadPhotosSession`: flagging, instant sensitivity re-evaluation,
/// batch marking + commit, `bad-reviewed` tagging, filtering, and undo.
@MainActor
final class BadPhotosSessionTests: XCTestCase {
    private var server: MockImmich { MockImmich.current }

    override func setUp() async throws {
        MockImmich.current = MockImmich()
    }

    private let defaultTags = ToolReviewTagSettings(reviewTagName: "bad-reviewed", offerReviewed: false)

    private nonisolated static let goodMetrics = PhotoQualityMetrics(
        peakSharpness: 400, meanSharpness: 250, darkFraction: 0.02, brightFraction: 0.02,
        lumaStdDev: 55, aestheticsScore: 0.5, isUtility: false, faceQuality: nil,
        pixelWidth: 4000, pixelHeight: 3000, hasMediaError: false
    )
    private nonisolated static let blurryMetrics = PhotoQualityMetrics(
        peakSharpness: 20, meanSharpness: 15, darkFraction: 0.05, brightFraction: 0.05,
        lumaStdDev: 35, aestheticsScore: 0.0, isUtility: false, faceQuality: nil,
        pixelWidth: 4000, pixelHeight: 3000, hasMediaError: false
    )
    private nonisolated static let documentMetrics = PhotoQualityMetrics(
        peakSharpness: 20, meanSharpness: 15, darkFraction: 0.05, brightFraction: 0.05,
        lumaStdDev: 35, aestheticsScore: 0.0, isUtility: true, faceQuality: nil,
        pixelWidth: 4000, pixelHeight: 3000, hasMediaError: false
    )
    private nonisolated static let mildMetrics = PhotoQualityMetrics(
        peakSharpness: 120, meanSharpness: 90, darkFraction: 0.05, brightFraction: 0.05,
        lumaStdDev: 40, aestheticsScore: -0.05, isUtility: false, faceQuality: nil,
        pixelWidth: 4000, pixelHeight: 3000, hasMediaError: false
    )

    func testScanFlagsBadPhotosAndSensitivityReevaluatesWithoutRescanning() async {
        server.add(.init(id: "good", fileName: "good.jpg"))
        server.add(.init(id: "blur", fileName: "blur.jpg"))
        server.add(.init(id: "mild", fileName: "mild.jpg"))

        let metricsByID: [String: PhotoQualityMetrics] = [
            "good": Self.goodMetrics,
            "blur": Self.blurryMetrics,
            "mild": Self.mildMetrics,
        ]
        let session = BadPhotosSession(client: MockImmich.client()) { asset, _ in
            metricsByID[asset.id] ?? .empty
        }

        await session.scan(in: .entireLibrary, sensitivity: .balanced, tags: defaultTags)
        XCTAssertEqual(session.candidates.map(\.id), ["blur"])
        XCTAssertEqual(session.issueCounts[.blurry], 1)

        let requestsBefore = server.requests("POST", "/api/search/metadata").count
        session.sensitivity = .aggressive
        session.rebuildCandidates()
        XCTAssertEqual(Set(session.candidates.map(\.id)), ["blur", "mild"])
        XCTAssertEqual(server.requests("POST", "/api/search/metadata").count, requestsBefore,
                       "changing sensitivity must re-evaluate locally without hitting the server")
    }

    func testMarkAsReviewedTagsBadReviewedAndHidesUntilFilterEnabled() async {
        server.add(.init(id: "b1", fileName: "b1.jpg"))
        server.add(.init(id: "b2", fileName: "b2.jpg"))
        server.addTag("bad-reviewed", on: ["b2"])

        let session = BadPhotosSession(client: MockImmich.client()) { _, _ in Self.blurryMetrics }
        await session.scan(in: .entireLibrary, sensitivity: .balanced, tags: defaultTags)
        // b2 was already reviewed so it was skipped.
        XCTAssertEqual(session.candidates.map(\.id), ["b1"])
        XCTAssertEqual(session.skippedReviewedCount, 1)

        // Mark b1 as Keep (Reviewed).
        session.markAsReviewed([session.candidates[0].asset])
        await session.waitForTagging()
        XCTAssertTrue(session.candidates.isEmpty)
        XCTAssertTrue(server.isTagged("b1", with: "bad-reviewed"))
        XCTAssertFalse(server.isTagged("b1", with: "culled"))

        // Undo removes the tag it wrote and puts b1 back.
        let focus = session.undo()
        await session.waitForTagging()
        XCTAssertEqual(focus, "b1")
        XCTAssertFalse(server.isTagged("b1", with: "bad-reviewed"))
        XCTAssertEqual(session.candidates.map(\.id), ["b1"])

        // Enabling Offer Already-Reviewed brings b2 back into the scan.
        let offering = ToolReviewTagSettings(reviewTagName: "bad-reviewed", offerReviewed: true)
        await session.scan(in: .entireLibrary, sensitivity: .balanced, tags: offering, forceRefresh: true)
        XCTAssertEqual(Set(session.candidates.map(\.id)), ["b1", "b2"])
    }

    func testMarkForDeletionAndCommitSendsOneBatchRequest() async throws {
        server.add(.init(id: "d1", fileName: "d1.jpg"))
        server.add(.init(id: "d2", fileName: "d2.jpg"))

        let session = BadPhotosSession(client: MockImmich.client()) { _, _ in Self.blurryMetrics }
        await session.scan(in: .entireLibrary, sensitivity: .balanced, tags: defaultTags)

        session.markForDeletion([session.candidates[0].asset])
        session.markForDeletion([session.candidates[0].asset])
        XCTAssertEqual(session.marked.count, 2)
        XCTAssertTrue(session.candidates.isEmpty)
        XCTAssertEqual(server.requests("DELETE", "/api/assets").count, 0)

        let trashed = try await session.commitMarked()
        XCTAssertEqual(Set(trashed.map(\.id)), ["d1", "d2"])
        XCTAssertEqual(server.requests("DELETE", "/api/assets").count, 1)
        XCTAssertTrue(session.marked.isEmpty)
    }

    func testDeckSessionRotatesToStartAssetAndDrivesKeepTrashBackUndo() async {
        server.add(.init(id: "a", fileName: "a.jpg"))
        server.add(.init(id: "b", fileName: "b.jpg"))
        server.add(.init(id: "c", fileName: "c.jpg"))

        let session = BadPhotosSession(client: MockImmich.client()) { _, _ in Self.blurryMetrics }
        await session.scan(in: .entireLibrary, sensitivity: .balanced, tags: defaultTags)

        let ids = session.candidates.map(\.id)
        let deck = BadPhotosDeckSession(session: session, startAssetID: ids[1])
        XCTAssertEqual(deck.queue.map(\.id), [ids[1], ids[2], ids[0]])
        XCTAssertEqual(deck.totalCount, 3)

        // Keep first -> moves to backStack & recentReviewed, tags bad-reviewed.
        deck.keepCurrent()
        await session.waitForTagging()
        XCTAssertEqual(deck.keptCount, 1)
        XCTAssertEqual(deck.current?.id, ids[2])
        XCTAssertEqual(deck.recentReviewed.map(\.id), [ids[1]])
        XCTAssertTrue(server.isTagged(ids[1], with: "bad-reviewed"))

        // Trash next -> marks for deletion.
        deck.trashCurrent()
        XCTAssertEqual(deck.trashedCount, 1)
        XCTAssertEqual(session.marked.map(\.id), [ids[2]])
        XCTAssertEqual(deck.current?.id, ids[0])

        // Undo restores trashed item to front of queue.
        deck.undo()
        XCTAssertEqual(deck.trashedCount, 0)
        XCTAssertTrue(session.marked.isEmpty)
        XCTAssertEqual(deck.current?.id, ids[2])

        // Back steps to previously kept item and suppresses undo.
        XCTAssertTrue(deck.canGoToPrevious)
        deck.goToPrevious()
        XCTAssertEqual(deck.current?.id, ids[1])
        XCTAssertFalse(deck.canUndo)
    }

    func testDeckBackThenActAgainCountsAndQueuesOnce() async throws {
        for id in ["a", "b", "c"] { server.add(.init(id: id, fileName: "\(id).jpg")) }
        let session = BadPhotosSession(client: MockImmich.client()) { _, _ in Self.blurryMetrics }
        await session.scan(in: .entireLibrary, sensitivity: .balanced, tags: defaultTags)
        let deck = BadPhotosDeckSession(session: session)
        let ids = deck.queue.map(\.id)

        deck.keepCurrent()
        deck.trashCurrent()
        deck.goToPrevious()
        XCTAssertEqual(session.marked.map(\.id), [ids[1]], "stepping back leaves the mark alone")
        deck.trashCurrent()
        XCTAssertEqual(deck.keptCount, 0)
        deck.undo()
        deck.undo()
        XCTAssertEqual(deck.queue.map(\.id), [ids[0], ids[2]])
        XCTAssertEqual(session.marked.map(\.id), [ids[1]])
        XCTAssertEqual(deck.totalCount, 3)

        _ = try await session.commitMarked()
        deck.undo()
        XCTAssertEqual(deck.queue.map(\.id), [ids[0], ids[2]])
        // Or its tag writes land on the next test's server.
        await session.waitForTagging()
    }

    func testDeckSessionJumpAndComparePicks() async {
        server.add(.init(id: "p1", fileName: "p1.jpg"))
        server.add(.init(id: "p2", fileName: "p2.jpg"))
        server.add(.init(id: "p3", fileName: "p3.jpg"))

        let session = BadPhotosSession(client: MockImmich.client()) { _, _ in Self.blurryMetrics }
        await session.scan(in: .entireLibrary, sensitivity: .balanced, tags: defaultTags)

        let deck = BadPhotosDeckSession(session: session)
        let last = deck.queue[2]
        deck.jump(to: last)
        XCTAssertEqual(deck.current?.id, last.id)

        let left = deck.current!
        let right = deck.upNext!
        deck.pickCompareLeft()
        XCTAssertEqual(deck.keptCount, 1)
        XCTAssertEqual(deck.trashedCount, 1)
        XCTAssertEqual(session.marked.map(\.id), [right.id])
        XCTAssertEqual(deck.recentReviewed.last?.id, left.id)
        // Or its tag writes land on the next test's server.
        await session.waitForTagging()
    }

    func testScanExcludesScreenshotsAndBills() async {
        server.add(.init(id: "blurPhoto", fileName: "IMG_0001.jpg", mimeType: "image/jpeg", cameraMake: "Apple"))
        server.add(.init(id: "shot", fileName: "Screenshot 2026-06-01.png", mimeType: "image/png"))
        server.add(.init(id: "pngNoExif", fileName: "IMG_0002.PNG", mimeType: "image/png"))
        server.add(.init(id: "bill", fileName: "IMG_0003.jpg", mimeType: "image/jpeg", cameraMake: "Apple"))
        // Smart search ranks the whole library, so ordinary photos are in it too.
        server.setSmartSearchResults(["bill", "blurPhoto"])

        let session = BadPhotosSession(client: MockImmich.client()) { asset, _ in
            asset.id == "bill" ? Self.documentMetrics : Self.blurryMetrics
        }
        await session.scan(in: .entireLibrary, sensitivity: .balanced, tags: defaultTags)

        XCTAssertEqual(session.candidates.map(\.id), ["blurPhoto"])
    }

    func testScanPassesDateOrderAndSortsCandidatesNewestOldestWorstFirst() async {
        server.add(.init(id: "old", fileName: "old.jpg", localDateTime: "2026-01-01T10:00:00.000Z"))
        server.add(.init(id: "new", fileName: "new.jpg", localDateTime: "2026-06-01T10:00:00.000Z"))
        server.add(.init(id: "mid", fileName: "mid.jpg", localDateTime: "2026-03-01T10:00:00.000Z"))

        let metricsByID: [String: PhotoQualityMetrics] = [
            "old": Self.blurryMetrics,
            "mid": PhotoQualityMetrics(
                peakSharpness: 5, meanSharpness: 4, darkFraction: 0.95, brightFraction: 0.0,
                lumaStdDev: 4, aestheticsScore: -0.9, isUtility: true, faceQuality: nil,
                pixelWidth: 640, pixelHeight: 480, hasMediaError: true
            ),
            "new": Self.blurryMetrics,
        ]
        let session = BadPhotosSession(client: MockImmich.client(), initialSortOrder: .oldestFirst) { asset, _ in
            metricsByID[asset.id] ?? .empty
        }
        await session.scan(in: .entireLibrary, sensitivity: .balanced, tags: defaultTags, order: .oldestFirst)

        let searchBody = server.requests("POST", "/api/search/metadata")
            .first { $0.body["tagIds"] == nil }?.body
        XCTAssertEqual(searchBody?["order"] as? String, "asc")
        XCTAssertEqual(session.candidates.map(\.id), ["old", "mid", "new"])

        session.sortOrder = .newestFirst
        session.rebuildCandidates()
        XCTAssertEqual(session.candidates.map(\.id), ["new", "mid", "old"])

        session.sortOrder = .worstFirst
        session.rebuildCandidates()
        XCTAssertEqual(session.candidates.first?.id, "mid")
    }
}
