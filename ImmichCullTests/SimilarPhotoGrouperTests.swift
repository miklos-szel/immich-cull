import XCTest

/// The grouping rules behind "Similar Photos", with made-up times and
/// distances so each rule can fail on its own.
final class SimilarPhotoGrouperTests: XCTestCase {
    private func photo(_ id: String, at seconds: Int, favorite: Bool = false) -> ImmichAsset {
        let date = Date(timeIntervalSince1970: 1_750_000_000 + TimeInterval(seconds))
        return ImmichAsset(id: id, type: .image, originalFileName: "\(id).jpg",
                           localDateTime: Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date),
                           isFavorite: favorite, isTrashed: false, originalMimeType: "image/jpeg",
                           exifInfo: nil, tags: nil, livePhotoVideoId: nil, deviceAssetId: nil,
                           deviceId: nil, fileCreatedAt: nil)
    }

    private func ids(_ groups: [[ImmichAsset]]) -> [[String]] { groups.map { $0.map(\.id) } }

    func testBurstsChainShotsWithinTheGap() {
        let photos = [photo("a", at: 0), photo("b", at: 3), photo("c", at: 7), photo("d", at: 30), photo("e", at: 32)]
        XCTAssertEqual(ids(SimilarPhotoGrouper.bursts(photos, maxGap: 5)), [["a", "b", "c"], ["d", "e"]])
    }

    func testBurstsIgnoreInputOrderAndDropSingles() {
        let photos = [photo("late", at: 100), photo("b", at: 2), photo("a", at: 0), photo("alone", at: 50)]
        XCTAssertEqual(ids(SimilarPhotoGrouper.bursts(photos, maxGap: 5)), [["a", "b"]])
    }

    func testSplitBreaksWhereNeighboursLookDifferent() {
        let burst = [photo("a", at: 0), photo("b", at: 1), photo("c", at: 2), photo("d", at: 3)]
        // a≈b, b≠c, c≈d
        let distances: [String: Float] = ["a-b": 0.3, "b-c": 1.0, "c-d": 0.4]
        let groups = SimilarPhotoGrouper.split(burst, threshold: 0.7) { distances["\($0.id)-\($1.id)"] }
        XCTAssertEqual(ids(groups), [["a", "b"], ["c", "d"]])
    }

    /// A photo that couldn't be analysed stays with its neighbours rather than
    /// splitting a burst that is already close in time.
    func testUnknownDistanceKeepsNeighboursTogether() {
        let burst = [photo("a", at: 0), photo("b", at: 1), photo("c", at: 2)]
        let groups = SimilarPhotoGrouper.split(burst, threshold: 0.7) { _, _ in nil }
        XCTAssertEqual(ids(groups), [["a", "b", "c"]])
    }

    func testSplitDropsLoneShots() {
        let burst = [photo("a", at: 0), photo("b", at: 1), photo("c", at: 2)]
        let groups = SimilarPhotoGrouper.split(burst, threshold: 0.7) { _, _ in 1.0 }
        XCTAssertTrue(groups.isEmpty)
    }

    func testSuggestionPrefersFavouritesThenScoreThenFirst() {
        let a = photo("a", at: 0), b = photo("b", at: 1, favorite: true), c = photo("c", at: 2)
        XCTAssertEqual(SimilarPhotoGrouper.suggestedKeepers(in: [a, b, c], scores: ["c": 0.9]), ["b"])
        let plain = [a, c]
        XCTAssertEqual(SimilarPhotoGrouper.suggestedKeepers(in: plain, scores: ["a": -0.2, "c": 0.4]), ["c"])
        XCTAssertEqual(SimilarPhotoGrouper.suggestedKeepers(in: plain, scores: [:]), ["a"])
    }

    /// A group is never preselected for the trash in full.
    func testGroupAlwaysKeepsSomething() {
        let group = SimilarGroup(id: "g", assets: [photo("a", at: 0), photo("b", at: 1)],
                                 suggestedKeepIDs: ["not-in-group"])
        XCTAssertEqual(group.suggestedKeepIDs, ["a"])
    }
}
