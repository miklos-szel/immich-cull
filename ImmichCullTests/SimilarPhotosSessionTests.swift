import XCTest

/// The Similar Photos / Duplicates session: deciding only marks, one commit
/// sends everything, kept photos receive the dedicated review tag (decoupled
/// from `culled`), and reviewed groups stay hidden unless `offerReviewed` is on.
@MainActor
final class SimilarPhotosSessionTests: XCTestCase {
    private var server: MockImmich { MockImmich.current }

    override func setUp() async throws {
        MockImmich.current = MockImmich()
    }

    private func add(_ id: String, size: Int64?) {
        server.add(MockImmich.Asset(id: id, fileName: "\(id).jpg", fileSize: size))
    }

    private func loadedSession() async -> SimilarPhotosSession {
        let session = SimilarPhotosSession(client: MockImmich.client())
        await session.loadDuplicates(tags: tags)
        return session
    }

    private let tags = ToolReviewTagSettings(reviewTagName: "similar-reviewed", offerReviewed: false)

    private var trashRequests: Int { server.requests("DELETE", "/api/assets").count }

    func testTrashedShotsStayGoneWhenStrictnessChanges() async throws {
        for (index, id) in ["s1", "s2", "s3"].enumerated() {
            server.add(MockImmich.Asset(id: id, fileName: "\(id).jpg",
                                        localDateTime: "2026-06-10T12:00:0\(index).000Z"))
        }
        let session = SimilarPhotosSession(client: MockImmich.client())
        await session.scanSimilarShots(in: .entireLibrary, maxGap: 10, strictness: .loose, tags: tags)
        let group = try XCTUnwrap(session.groups.first)
        let trashed = Set(session.mark(group).map(\.id))
        XCTAssertFalse(trashed.isEmpty)
        _ = try await session.commitMarked()

        session.reclusterLocally(strictness: .loose, offerReviewed: true)

        let offered = Set(session.groups.flatMap(\.assets).map(\.id))
        XCTAssertTrue(offered.isDisjoint(with: trashed), "offered again: \(offered.intersection(trashed))")
        await session.waitForTagging()
    }

    func testExactCopiesAreMarkedThenTrashedInOneRequest() async throws {
        add("a1", size: 100); add("a2", size: 100); add("a3", size: 100)
        server.addAlbum(id: "trip", name: "Trip", members: ["a1", "a2", "a3"])
        server.addDuplicateGroup(id: "g", members: ["a1", "a2", "a3"], keep: ["a2"])

        let session = await loadedSession()
        XCTAssertEqual(session.exactDuplicateGroups.map(\.id), ["g"])
        session.markExactDuplicates()

        XCTAssertEqual(Set(session.marked.map(\.id)), ["a1", "a3"])
        XCTAssertTrue(session.groups.isEmpty)
        XCTAssertEqual(trashRequests, 0, "marking must not touch the server")
        XCTAssertFalse(server.asset("a1")!.isTrashed)

        let trashed = try await session.commitMarked()
        XCTAssertEqual(Set(trashed.map(\.id)), ["a1", "a3"])
        XCTAssertEqual(trashRequests, 1)
        XCTAssertFalse(server.asset("a2")!.isTrashed, "the suggested copy is kept")
        XCTAssertTrue(server.asset("a1")!.isTrashed)
        XCTAssertTrue(session.marked.isEmpty)
    }

    func testDifferentSizesOrAlbumsAreLeftAlone() async throws {
        add("s1", size: 100); add("s2", size: 200)
        server.addDuplicateGroup(id: "size", members: ["s1", "s2"])
        add("b1", size: 100); add("b2", size: 100)
        server.addAlbum(id: "only-b1", name: "Only B1", members: ["b1"])
        server.addDuplicateGroup(id: "albums", members: ["b1", "b2"])
        add("u1", size: nil); add("u2", size: nil)
        server.addDuplicateGroup(id: "unknown", members: ["u1", "u2"])
        add("e1", size: 300); add("e2", size: 300)
        server.addDuplicateGroup(id: "exact", members: ["e1", "e2"])

        let session = await loadedSession()
        XCTAssertEqual(session.exactDuplicateGroups.map(\.id), ["exact"])
        XCTAssertEqual(session.markExactDuplicates().map(\.id), ["e2"], "no suggestion: the first copy is kept")
        XCTAssertEqual(Set(session.groups.map(\.id)), ["size", "albums", "unknown"])
    }

    func testMarksFromManyGroupsCommitTogether() async throws {
        for group in ["x", "y"] {
            add("\(group)1", size: 1); add("\(group)2", size: 2)
            server.addDuplicateGroup(id: group, members: ["\(group)1", "\(group)2"], keep: ["\(group)1"])
        }
        let session = await loadedSession()
        for group in session.groups { session.mark(group) }

        XCTAssertEqual(Set(session.marked.map(\.id)), ["x2", "y2"])
        _ = try await session.commitMarked()
        XCTAssertEqual(trashRequests, 1)
    }

    func testUndoMarkRestoresTheGroupAndItsChoices() async throws {
        add("k1", size: 1); add("k2", size: 2); add("k3", size: 3)
        server.addDuplicateGroup(id: "g", members: ["k1", "k2", "k3"], keep: ["k1"])
        let session = await loadedSession()
        let group = session.groups[0]
        session.toggleKeep(group.assets[1], in: group)
        session.mark(group)
        XCTAssertEqual(session.marked.map(\.id), ["k3"])

        session.undoMark()
        XCTAssertTrue(session.marked.isEmpty)
        XCTAssertEqual(session.groups.map(\.id), ["g"])
        XCTAssertTrue(session.isKept(group.assets[1], in: group), "the user's own choice comes back")
        XCTAssertFalse(session.canUndoMark)
    }

    func testRescanLeavesMarkedPhotosOutAndHidesReviewedKeepersUntilEnabled() async throws {
        add("r1", size: 1); add("r2", size: 2); add("r3", size: 3)
        server.addDuplicateGroup(id: "g", members: ["r1", "r2", "r3"], keep: ["r1"])
        let session = await loadedSession()
        let group = session.groups[0]
        session.keepOnly(group.assets[0], in: group)
        session.toggleKeep(group.assets[1], in: group)   // keep r1 & r2, mark r3
        session.mark(group)

        await session.waitForTagging()

        // The keepers are tagged similar-reviewed (and NOT culled), so the group isn't re-offered.
        XCTAssertTrue(server.isTagged("r1", with: "similar-reviewed"))
        XCTAssertTrue(server.isTagged("r2", with: "similar-reviewed"))
        XCTAssertFalse(server.isTagged("r1", with: "culled"))

        await session.loadDuplicates(tags: tags)
        XCTAssertTrue(session.groups.isEmpty)
        XCTAssertEqual(session.hiddenReviewedGroupCount, 1)
        XCTAssertEqual(session.marked.map(\.id), ["r3"])

        // When Offer Already-Reviewed is enabled, the 2 kept photos reappear; the marked one stays out.
        let offering = ToolReviewTagSettings(reviewTagName: "similar-reviewed", offerReviewed: true)
        await session.loadDuplicates(tags: offering)
        XCTAssertEqual(session.groups.first?.assets.map(\.id), ["r1", "r2"])
    }

    func testKeptPhotosReceiveReviewTagAndUndoRemovesOnlyNewTags() async throws {
        add("p1", size: 1); add("p2", size: 2); add("p3", size: 3)
        server.addTag("similar-reviewed", on: ["p2"])
        server.addDuplicateGroup(id: "g", members: ["p1", "p2", "p3"], keep: ["p1"])
        let session = await loadedSession()
        let group = session.groups[0]
        session.toggleKeep(group.assets[1], in: group)   // keep p1, p2; reject p3
        session.mark(group)
        await session.waitForTagging()

        XCTAssertTrue(server.isTagged("p1", with: "similar-reviewed"))
        XCTAssertTrue(server.isTagged("p2", with: "similar-reviewed"))
        XCTAssertFalse(server.isTagged("p3", with: "similar-reviewed"), "a rejected photo isn't tagged reviewed")

        session.undoMark()
        await session.waitForTagging()
        XCTAssertFalse(server.isTagged("p1", with: "similar-reviewed"), "undo takes back the tag it wrote")
        XCTAssertTrue(server.isTagged("p2", with: "similar-reviewed"), "…but not one that was there before")
    }

    func testFullyReviewedGroupsAreNotOfferedAgainUnlessFilterEnabled() async throws {
        add("c1", size: 1); add("c2", size: 2)
        server.addDuplicateGroup(id: "kept", members: ["c1", "c2"])
        add("n1", size: 1); add("n2", size: 2)
        server.addTag("similar-reviewed", on: ["n1"])   // only one of them reviewed
        server.addDuplicateGroup(id: "half", members: ["n1", "n2"])

        let session = await loadedSession()
        XCTAssertEqual(Set(session.groups.map(\.id)), ["kept", "half"])
        session.keepAll(of: session.groups.first { $0.id == "kept" }!)
        await session.waitForTagging()

        await session.loadDuplicates(tags: tags)
        XCTAssertEqual(session.groups.map(\.id), ["half"], "the decided group stays gone")

        let offering = ToolReviewTagSettings(reviewTagName: "similar-reviewed", offerReviewed: true)
        await session.loadDuplicates(tags: offering)
        XCTAssertEqual(Set(session.groups.map(\.id)), ["kept", "half"])
    }

    func testKeepAllRemainsUndoableAndReturnsGroupID() async throws {
        add("ka1", size: 1); add("ka2", size: 2)
        server.addDuplicateGroup(id: "g-keep", members: ["ka1", "ka2"], keep: ["ka1"])

        let session = await loadedSession()
        let group = try XCTUnwrap(session.groups.first)
        session.keepAll(of: group)

        XCTAssertTrue(session.marked.isEmpty)
        XCTAssertTrue(session.canUndoMark, "Keep All must remain undoable")
        let restoredID = session.undoMark()
        XCTAssertEqual(restoredID, "g-keep")
        XCTAssertEqual(session.groups.map(\.id), ["g-keep"])
    }

    func testRescanPreservesAtLeastOneKeeperWhenSuggestedWasMarked() async throws {
        add("m1", size: 1); add("m2", size: 2); add("m3", size: 3)
        server.addDuplicateGroup(id: "g", members: ["m1", "m2", "m3"], keep: ["m1"])

        let session = await loadedSession()
        let group = try XCTUnwrap(session.groups.first)
        session.keepOnly(group.assets[1], in: group)
        session.toggleKeep(group.assets[2], in: group)
        session.mark(group)
        await session.waitForTagging()

        let offering = ToolReviewTagSettings(reviewTagName: "similar-reviewed", offerReviewed: true)
        await session.loadDuplicates(tags: offering)

        let rescanned = try XCTUnwrap(session.groups.first)
        XCTAssertEqual(rescanned.assets.map(\.id), ["m2", "m3"])
        XCTAssertTrue(rescanned.assets.contains { session.isKept($0, in: rescanned) },
                      "a remaining group must keep at least one photo by default")
    }

    func testSortOrderSortsSimilarAndDuplicateGroupsByDateAndPassesFetchOrder() async {
        server.add(.init(id: "old1", fileName: "old1.jpg", localDateTime: "2025-01-01T10:00:00.000Z"))
        server.add(.init(id: "old2", fileName: "old2.jpg", localDateTime: "2025-01-01T10:00:01.000Z"))
        server.add(.init(id: "new1", fileName: "new1.jpg", localDateTime: "2026-06-01T10:00:00.000Z"))
        server.add(.init(id: "new2", fileName: "new2.jpg", localDateTime: "2026-06-01T10:00:01.000Z"))
        server.addDuplicateGroup(id: "g-old", members: ["old1", "old2"])
        server.addDuplicateGroup(id: "g-new", members: ["new1", "new2"])

        let dupSession = SimilarPhotosSession(client: MockImmich.client(), initialSortOrder: .oldestFirst)
        await dupSession.loadDuplicates(tags: tags)
        XCTAssertEqual(dupSession.groups.map(\.id), ["g-old", "g-new"])

        dupSession.sortOrder = .newestFirst
        dupSession.resortGroups()
        XCTAssertEqual(dupSession.groups.map(\.id), ["g-new", "g-old"])

        let simSession = SimilarPhotosSession(client: MockImmich.client(), initialSortOrder: .oldestFirst)
        await simSession.scanSimilarShots(in: .entireLibrary, maxGap: 10, strictness: .loose, tags: tags)
        let searchBody = server.requests("POST", "/api/search/metadata")
            .first { $0.body["tagIds"] == nil }?.body
        XCTAssertEqual(searchBody?["order"] as? String, "asc")
        XCTAssertEqual(simSession.groups.map(\.takenAt?.description),
                       simSession.groups.sorted { ($0.takenAt ?? .distantFuture) < ($1.takenAt ?? .distantFuture) }.map(\.takenAt?.description))

        simSession.sortOrder = .newestFirst
        simSession.resortGroups()
        XCTAssertEqual(simSession.groups.map(\.takenAt?.description),
                       simSession.groups.sorted { ($0.takenAt ?? .distantPast) > ($1.takenAt ?? .distantPast) }.map(\.takenAt?.description))
    }
}
