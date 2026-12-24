import XCTest

/// `CullSession` against `MockImmich`. Each test pins down one way the
/// session's local bookkeeping and the server have drifted apart before.
///
/// Counters are asserted exactly. The lifetime `StatsStore` persists across
/// runs, so it is asserted as a *delta* from a snapshot.
@MainActor
final class CullSessionTests: XCTestCase {
    private var server: MockImmich { MockImmich.current }

    override func setUp() async throws {
        MockImmich.current = MockImmich()
    }

    // MARK: Counters and stats

    func testSkipBackThenSkipAgainCountsThePhotoOnce() async {
        server.addAssets(3)
        let stats = StatsStore()
        let before = snapshot(stats)
        let session = makeSession(stats: stats)
        await session.start()

        session.skipCurrent()
        session.goToPreviousImage()
        session.skipCurrent()
        await session.close()

        XCTAssertEqual(session.reviewedCount, 1)
        XCTAssertEqual(session.skippedCount, 1)
        XCTAssertEqual(snapshot(stats) - before, CullCounters(skipped: 1))
    }

    func testRemovingAPreexistingAlbumMemberThenUndoingLeavesNoCount() async {
        let ids = server.addAssets(3)
        server.addAlbum(id: "dest", name: "Keepers", members: [ids[0]])
        let stats = StatsStore()
        let before = snapshot(stats)
        let session = makeSession(stats: stats) { $0.destinationAlbumID = "dest" }
        await session.start(focusAssetID: ids[0])
        XCTAssertEqual(session.current?.id, ids[0])

        session.saveCurrentToAlbum()   // already a member → removes
        XCTAssertEqual(session.savedToAlbumCount, 0)
        session.undo()
        await session.close()

        XCTAssertEqual(session.savedToAlbumCount, 0, "clamped decrement + full increment used to leave 1")
        XCTAssertEqual(snapshot(stats) - before, CullCounters())
        XCTAssertEqual(server.members(of: "dest"), [ids[0]])
    }

    func testFavoriteThenBackThenToggleOffNetsToZero() async {
        server.addAssets(2)
        let stats = StatsStore()
        let before = snapshot(stats)
        let session = makeSession(stats: stats)
        await session.start()
        let first = session.current!.id

        session.favoriteCurrent()
        XCTAssertEqual(session.favoritedCount, 1)
        session.goToPreviousImage()
        session.favoriteCurrent()      // shown favourited → un-favourites
        await session.close()

        XCTAssertEqual(session.favoritedCount, 0)
        XCTAssertEqual(session.reviewedCount, 1)
        XCTAssertEqual(snapshot(stats) - before, CullCounters())
        XCTAssertEqual(server.asset(first)?.isFavorite, false)
    }

    func testBinRestoreTakesBackTheStatButPermanentDeleteKeepsIt() async {
        server.addAssets(3)
        let stats = StatsStore()
        let before = snapshot(stats)
        let session = makeSession(stats: stats)
        await session.start()
        let restored = session.current!.id
        session.trashCurrent()
        let deleted = session.current!.id
        session.trashCurrent()
        XCTAssertEqual(snapshot(stats) - before, CullCounters(trashed: 2))

        XCTAssertEqual(session.forgetTrashedAssets(ids: [restored], restored: true), 1)
        XCTAssertEqual(session.forgetTrashedAssets(ids: [deleted, "not-ours"], restored: false), 1)
        await session.close()

        XCTAssertEqual(session.trashedCount, 0)
        XCTAssertFalse(session.canUndo, "forgotten trashes can't be undone")
        XCTAssertEqual(snapshot(stats) - before, CullCounters(trashed: 1))
    }

    // MARK: Server failures and ordering

    func testFailedTrashIsRolledBackAndRequeued() async {
        server.addAssets(3)
        server.failTrash = true
        let stats = StatsStore()
        let before = snapshot(stats)
        let session = makeSession(stats: stats)
        await session.start()
        let first = session.current!.id

        session.trashCurrent()
        await session.close()   // drains the queued request

        XCTAssertEqual(session.trashedCount, 0, "a failed trash must not be deleted locally at the end")
        XCTAssertEqual(session.reviewedCount, 0)
        XCTAssertEqual(session.queue.last?.id, first, "the asset comes back to be dealt with")
        XCTAssertNotNil(session.errorMessage)
        XCTAssertEqual(snapshot(stats) - before, CullCounters())
    }

    func testUndoQueuedBehindItsTrashStillRunsAfterTheSessionIsReleased() async throws {
        server.addAssets(2)
        var session: CullSession? = makeSession()
        await session!.start()
        let first = session!.current!.id

        session!.trashCurrent()
        session!.undo()
        session = nil   // the deck closed

        try await waitUntil { !self.server.requests("POST", "/api/trash/restore/assets").isEmpty }
        XCTAssertEqual(server.asset(first)?.isTrashed, false,
                       "with a weak capture the restore was silently dropped")
    }

    func testTrashingALivePhotoTrashesItsMotionPart() async {
        server.add(.init(id: "still", fileName: "IMG_1.HEIC", livePhotoVideoId: "motion"))
        server.add(.init(id: "motion", type: "VIDEO", fileName: "IMG_1.MOV"))
        let session = makeSession()
        await session.start()
        session.jump(toID: "still")

        session.trashCurrent()
        await session.close()

        XCTAssertEqual(server.asset("still")?.isTrashed, true)
        XCTAssertEqual(server.asset("motion")?.isTrashed, true)
    }

    // MARK: Loading

    func testNestedTagIsMatchedAndWrittenByValue() async {
        let ids = server.addAssets(3)
        server.addTag("culled", on: [ids[0]])          // a different tag with the same leaf
        server.addTag("Trips/culled", on: [ids[1]])
        let tagsBefore = server.tagValues
        let session = makeSession {
            $0.checkedTagNames = ["Trips/culled"]
            $0.markTagName = "Trips/culled"
        }
        await session.start()

        XCTAssertEqual(Set(session.queue.map(\.id)), [ids[0], ids[2]])
        let skipped = session.current!.id
        session.skipCurrent()
        await session.close()

        XCTAssertTrue(server.isTagged(skipped, with: "Trips/culled"))
        XCTAssertEqual(server.tagValues, tagsBefore, "upserting by leaf name created a new root tag")
    }

    func testStartingFromAnAlreadyCulledAssetOpensOnIt() async {
        let ids = server.addAssets(3)
        server.addTag("culled", on: [ids[1]])
        let session = makeSession()
        await session.start(focusAssetID: ids[1])

        XCTAssertEqual(session.current?.id, ids[1])
        XCTAssertEqual(session.queue.count, 3)
        XCTAssertTrue(session.state(for: session.current!).isChecked)
    }

    func testDeletedDestinationAlbumIsClearedForTheRun() async {
        server.addAssets(2)
        let session = makeSession { $0.destinationAlbumID = "deleted-album" }
        await session.start()

        XCTAssertFalse(session.hasDestinationAlbum)
        XCTAssertNotNil(session.errorMessage)
        session.saveCurrentToAlbum()
        XCTAssertEqual(session.reviewedCount, 0, "must not pretend the add worked")
    }

    func testFilterChangeDoesNotBringBackReviewedAssets() async {
        server.addAssets(3)
        server.add(.init(id: "v0", type: "VIDEO", fileName: "MOV_0.mov"))
        let session = makeSession()
        await session.start()
        let reviewed = session.current!.id
        session.skipCurrent()

        session.setMediaFilter(.videosOnly)
        session.setMediaFilter(.all)
        await session.close()

        XCTAssertFalse(session.queue.contains { $0.id == reviewed })
        XCTAssertEqual(session.totalCount, 4)
    }

    // MARK: Offering already-culled photos

    func testTurningOnOffersCulledMidRunFetchesAndAppendsThem() async {
        let ids = server.addAssets(4)
        server.addTag("culled", on: [ids[1], ids[2]])
        let session = makeSession()
        await session.start()
        XCTAssertEqual(Set(session.queue.map(\.id)), [ids[0], ids[3]])
        let head = session.current!.id

        await session.setOffersCulled(true)

        XCTAssertTrue(session.offersCulled)
        XCTAssertEqual(session.current?.id, head, "the card on screen stays put")
        XCTAssertEqual(Set(session.queue.suffix(2).map(\.id)), [ids[1], ids[2]], "appended, not merged")
        XCTAssertTrue(session.state(for: session.queue.last!).isChecked)
        XCTAssertEqual(session.totalCount, 4)

        await session.setOffersCulled(false)
        XCTAssertEqual(Set(session.queue.map(\.id)), [ids[0], ids[3]])
    }

    func testReviewedCulledPhotoIsNotOfferedAgainAfterToggling() async {
        let ids = server.addAssets(3)
        server.addTag("culled", on: [ids[1]])
        let session = makeSession { $0.reOfferChecked = true }
        await session.start(focusAssetID: ids[1])
        session.skipCurrent()   // reviews the culled photo

        await session.setOffersCulled(false)
        await session.setOffersCulled(true)
        await session.close()

        XCTAssertFalse(session.queue.contains { $0.id == ids[1] })
        XCTAssertEqual(session.reviewedCount, 1)
    }

    func testTheCulledPhotoYouStartedFromSurvivesTurningItOff() async {
        let ids = server.addAssets(3)
        server.addTag("culled", on: [ids[1], ids[2]])
        let session = makeSession()
        await session.start(focusAssetID: ids[1])

        await session.setOffersCulled(true)
        await session.setOffersCulled(false)

        XCTAssertEqual(session.current?.id, ids[1], "picked explicitly, so it stays")
        XCTAssertFalse(session.queue.contains { $0.id == ids[2] })
    }

    /// Regression test: failing trash + immediate undo while offline must NOT
    /// run restore and re-apply the never-executed trash into `trashedAssets`
    /// (which would delete an untrashed photo from local Photos on close).
    func testFailedTrashThenImmediateUndoWhileOfflineLeavesAssetUntrashed() async {
        server.addAssets(2)
        server.failTrash = true
        server.failRestore = true
        let stats = StatsStore()
        let before = snapshot(stats)
        let session = makeSession(stats: stats)
        await session.start()
        let first = session.current!.id

        session.trashCurrent()
        session.undo()
        await session.close()

        XCTAssertEqual(session.trashedCount, 0, "must never mark an untrashed asset for local deletion")
        XCTAssertEqual(session.current?.id, first)
        XCTAssertEqual(snapshot(stats) - before, CullCounters())
        XCTAssertTrue(server.requests("POST", "/api/trash/restore/assets").isEmpty,
                      "revert should skip calling restore when the original trash failed")
    }

    func testUndoEnforcesSuppressionInternallyAfterBackStep() async {
        server.addAssets(3)
        let session = makeSession()
        await session.start()

        session.skipCurrent()
        session.skipCurrent()
        session.goToPreviousImage()
        XCTAssertFalse(session.canUndo)

        let headBefore = session.current?.id
        session.undo()
        await session.close()

        XCTAssertEqual(session.current?.id, headBefore, "undo() must be a no-op while suppressed")
    }

    func testLoadCulledAssetsShortCircuitsWhenNoneAreCulled() async {
        server.addAssets(3)
        let session = makeSession()
        await session.start()
        let searchesBefore = server.requests("POST", "/api/search/metadata").count

        await session.setOffersCulled(true)

        XCTAssertTrue(session.offersCulled)
        XCTAssertEqual(server.requests("POST", "/api/search/metadata").count, searchesBefore,
                       "no search needed when culledAtLoad is empty")
    }

    // MARK: Helpers

    func testSaveCurrentToArbitraryAlbumAndUndo() async throws {
        server.addAssets(2)
        server.addAlbum(id: "other-album", name: "Vacation", members: [])
        let session = makeSession()
        await session.start()
        let first = try XCTUnwrap(session.current)

        session.saveCurrent(toAlbum: "other-album")
        XCTAssertEqual(session.savedToAlbumCount, 1)
        try await waitUntil { self.server.members(of: "other-album").contains(first.id) }
        XCTAssertTrue(server.isTagged(first.id, with: "culled"))

        session.undo()
        XCTAssertEqual(session.savedToAlbumCount, 0)
        XCTAssertEqual(session.current?.id, first.id)
        try await waitUntil { !self.server.members(of: "other-album").contains(first.id) }
        XCTAssertFalse(server.isTagged(first.id, with: "culled"))
        await session.close()
    }

    func testUndoingASaveKeepsAMembershipThatWasAlreadyThere() async throws {
        let ids = server.addAssets(1)
        server.addAlbum(id: "other-album", name: "Vacation", members: ids)
        let session = makeSession()
        await session.start()
        session.saveCurrent(toAlbum: "other-album")
        session.undo()
        await session.close()
        XCTAssertEqual(server.members(of: "other-album"), Set(ids))
        XCTAssertFalse(server.isTagged(ids[0], with: "culled"))
    }

    /// The album gained the photo after this run looked, so saving it is a no-op.
    func testAlbumBadgeIsCorrectedEvenAfterUndoAndAnotherAction() async throws {
        let ids = server.addAssets(1)
        server.addAlbum(id: "dest", name: "Dest")
        let session = makeSession { $0.destinationAlbumID = "dest" }
        await session.start()
        let asset = try XCTUnwrap(session.current)
        server.addAlbum(id: "dest", name: "Dest", members: ids)

        session.saveCurrentToAlbum()
        session.undo()
        session.favoriteCurrent()
        await session.close()

        XCTAssertEqual(server.members(of: "dest"), Set(ids))
        XCTAssertTrue(session.state(for: asset).isInDestinationAlbum)
        XCTAssertTrue(session.state(for: asset).isFavorite)
        XCTAssertEqual(session.savedToAlbumCount, 0)
    }

    func testAPhotoTheAlbumRefusesGoesBackInTheQueue() async throws {
        let ids = server.addAssets(1)
        server.addAlbum(id: "other-album", name: "Vacation")
        server.albumRejects = Set(ids)
        let session = makeSession()
        await session.start()
        session.saveCurrent(toAlbum: "other-album")
        await session.close()
        XCTAssertEqual(session.current?.id, ids[0])
        XCTAssertEqual(session.savedToAlbumCount, 0)
        XCTAssertNotNil(session.errorMessage)
        XCTAssertFalse(server.isTagged(ids[0], with: "culled"))
    }

    func testProgressiveStartupStreamsRemainingPagesWithoutDuplicates() async throws {
        server.addAssets(600)
        let session = makeSession()
        await session.start()

        // Active immediately after page 1 (250 items), before page 2/3 finish.
        XCTAssertEqual(session.phase, .active)
        XCTAssertGreaterThanOrEqual(session.queue.count, 250)

        await session.waitForBackgroundLoad()
        XCTAssertFalse(session.isLoadingMoreAssets)
        XCTAssertEqual(session.queue.count, 600)
        XCTAssertEqual(Set(session.queue.map(\.id)).count, 600)
        await session.close()
    }

    func testTrashingWhilePagesLoadSkipsNothing() async throws {
        server.addAssets(700)
        let session = makeSession()
        await session.start()
        for _ in 0..<40 { session.trashCurrent() }
        await session.waitForBackgroundLoad()
        await session.close()
        XCTAssertEqual(session.trashedCount, 40)
        XCTAssertEqual(session.queue.count, 660)
    }

    func testABriefSearchFailureDoesNotEndPaging() async throws {
        server.addAssets(600)
        let session = makeSession()
        session.pagingRetryDelay = .milliseconds(1)
        await session.start()
        server.failingSearches = 2
        await session.waitForBackgroundLoad()
        XCTAssertFalse(session.pagingFailed)
        XCTAssertEqual(session.queue.count, 600)
        await session.close()
    }

    func testPagingThatKeepsFailingSaysSoAndCanResume() async throws {
        server.addAssets(600)
        let session = makeSession()
        session.pagingRetryDelay = .milliseconds(1)
        await session.start()
        server.failingSearches = .max
        await session.waitForBackgroundLoad()
        XCTAssertTrue(session.pagingFailed)
        XCTAssertNotNil(session.errorMessage)
        XCTAssertEqual(session.queue.count, 250)

        server.failingSearches = 0
        session.resumeLoading()
        await session.waitForBackgroundLoad()
        XCTAssertFalse(session.pagingFailed)
        XCTAssertEqual(session.queue.count, 600)
        await session.close()
    }

    private func makeSession(stats: StatsStore? = nil,
                             configure: (SettingsStore) -> Void = { _ in }) -> CullSession {
        let settings = SettingsStore()
        settings.order = .newestFirst
        settings.checkedTagNames = ["culled"]
        settings.markTagName = "culled"
        settings.destinationAlbumID = ""
        settings.reOfferChecked = false
        settings.includePhotos = true
        settings.includeVideos = true
        // Never touch the real Photos library from a test.
        settings.alsoDeleteFromPhotos = false
        configure(settings)
        return CullSession(settings: settings, client: MockImmich.client(), selection: .entireLibrary,
                           stats: stats)
    }

    private func snapshot(_ stats: StatsStore) -> CullCounters {
        CullCounters(trashed: stats.trashed, skipped: stats.skipped,
                     savedToAlbum: stats.savedToAlbum, favorited: stats.favorited)
    }

    private func waitUntil(timeout: Duration = .seconds(3),
                           _ condition: @escaping () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                return XCTFail("condition not met within \(timeout)")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
