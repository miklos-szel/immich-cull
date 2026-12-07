import XCTest

/// The Similar Photos / Duplicates session: deciding only marks, one commit
/// sends everything, and the exact-duplicate rule touches only groups whose
/// copies match in size *and* albums.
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

    private let tags = CullTagSettings(markTagName: "culled", checkedTagNames: ["culled"], offerCulled: false)

    private var trashRequests: Int { server.requests("DELETE", "/api/assets").count }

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
        // Same albums (none), different sizes.
        add("s1", size: 100); add("s2", size: 200)
        server.addDuplicateGroup(id: "size", members: ["s1", "s2"])
        // Same size, different albums: the copies were organised differently.
        add("b1", size: 100); add("b2", size: 100)
        server.addAlbum(id: "only-b1", name: "Only B1", members: ["b1"])
        server.addDuplicateGroup(id: "albums", members: ["b1", "b2"])
        // Unknown size never counts as equal.
        add("u1", size: nil); add("u2", size: nil)
        server.addDuplicateGroup(id: "unknown", members: ["u1", "u2"])
        // The one that qualifies.
        add("e1", size: 300); add("e2", size: 300)
        server.addDuplicateGroup(id: "exact", members: ["e1", "e2"])

        let session = await loadedSession()
        XCTAssertEqual(session.exactDuplicateGroups.map(\.id), ["exact"])
        XCTAssertEqual(session.markExactDuplicates().map(\.id), ["e2"], "no suggestion: the first copy is kept")
        XCTAssertEqual(Set(session.groups.map(\.id)), ["size", "albums", "unknown"])
    }

    /// Several groups decided one by one still go out as one request — which
    /// is what keeps the Photos-library confirmation to a single prompt.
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
        session.toggleKeep(group.assets[1], in: group)   // keep k2 too
        session.mark(group)
        XCTAssertEqual(session.marked.map(\.id), ["k3"])

        session.undoMark()
        XCTAssertTrue(session.marked.isEmpty)
        XCTAssertEqual(session.groups.map(\.id), ["g"])
        XCTAssertTrue(session.isKept(group.assets[1], in: group), "the user's own choice comes back")
        XCTAssertFalse(session.canUndoMark)
    }

    /// Marked photos are still on the server, so a rescan finds them again;
    /// they must not reappear as undecided.
    func testRescanLeavesMarkedPhotosOut() async throws {
        add("r1", size: 1); add("r2", size: 2); add("r3", size: 3)
        server.addDuplicateGroup(id: "g", members: ["r1", "r2", "r3"], keep: ["r1"])
        let session = await loadedSession()
        let group = session.groups[0]
        session.keepOnly(group.assets[0], in: group)
        session.toggleKeep(group.assets[1], in: group)   // keep r1, r2; mark r3
        session.mark(group)

        await session.waitForTagging()

        // The keepers are culled now, so the decided group isn't offered…
        await session.loadDuplicates(tags: tags)
        XCTAssertTrue(session.groups.isEmpty)
        XCTAssertEqual(session.marked.map(\.id), ["r3"])

        // …and when culled photos are offered, the marked one still isn't.
        let offering = CullTagSettings(markTagName: "culled", checkedTagNames: ["culled"], offerCulled: true)
        await session.loadDuplicates(tags: offering)
        XCTAssertEqual(session.groups.first?.assets.map(\.id), ["r1", "r2"])
    }

    // MARK: Keepers become culled

    func testKeptPhotosAreTaggedCulledAndUndoRemovesOnlyThatTag() async throws {
        add("p1", size: 1); add("p2", size: 2); add("p3", size: 3)
        server.addTag("culled", on: ["p2"])   // culled in an earlier run
        server.addDuplicateGroup(id: "g", members: ["p1", "p2", "p3"], keep: ["p1"])
        let session = await loadedSession()
        let group = session.groups[0]
        session.toggleKeep(group.assets[1], in: group)   // keep p1, p2; reject p3
        session.mark(group)
        await session.waitForTagging()

        XCTAssertTrue(server.isTagged("p1", with: "culled"))
        XCTAssertTrue(server.isTagged("p2", with: "culled"))
        XCTAssertFalse(server.isTagged("p3", with: "culled"), "a rejected photo isn't culled")

        session.undoMark()
        await session.waitForTagging()
        XCTAssertFalse(server.isTagged("p1", with: "culled"), "undo takes back the tag it wrote")
        XCTAssertTrue(server.isTagged("p2", with: "culled"), "…but not one that was there before")
    }

    /// A group where every photo is culled has been decided: a rescan must
    /// not offer it again — unless culled photos are asked for.
    func testFullyCulledGroupsAreNotOfferedAgain() async throws {
        add("c1", size: 1); add("c2", size: 2)
        server.addDuplicateGroup(id: "kept", members: ["c1", "c2"])
        add("n1", size: 1); add("n2", size: 2)
        server.addTag("culled", on: ["n1"])   // only one of them culled
        server.addDuplicateGroup(id: "half", members: ["n1", "n2"])

        let session = await loadedSession()
        XCTAssertEqual(Set(session.groups.map(\.id)), ["kept", "half"])
        session.keepAll(of: session.groups.first { $0.id == "kept" }!)
        await session.waitForTagging()

        await session.loadDuplicates(tags: tags)
        XCTAssertEqual(session.groups.map(\.id), ["half"], "the decided group stays gone")

        let offering = CullTagSettings(markTagName: "culled", checkedTagNames: ["culled"], offerCulled: true)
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
        // User overrides suggestion: keeps m2 and m3, marks suggested m1.
        session.keepOnly(group.assets[1], in: group)
        session.toggleKeep(group.assets[2], in: group)
        session.mark(group)
        await session.waitForTagging()

        let offering = CullTagSettings(markTagName: "culled", checkedTagNames: ["culled"], offerCulled: true)
        await session.loadDuplicates(tags: offering)

        let rescanned = try XCTUnwrap(session.groups.first)
        XCTAssertEqual(rescanned.assets.map(\.id), ["m2", "m3"])
        XCTAssertTrue(rescanned.assets.contains { session.isKept($0, in: rescanned) },
                      "a remaining group must keep at least one photo by default")
    }
}
