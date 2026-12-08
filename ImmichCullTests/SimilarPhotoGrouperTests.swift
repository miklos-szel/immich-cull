import XCTest

/// The grouping and keeper-ranking rules behind "Similar Photos", tested with
/// deterministic synthetic times, distances, and quality metrics.
final class SimilarPhotoGrouperTests: XCTestCase {
    private func photo(_ id: String, at seconds: Int, favorite: Bool = false,
                       width: Int? = nil, height: Int? = nil) -> ImmichAsset {
        let date = Date(timeIntervalSince1970: 1_750_000_000 + TimeInterval(seconds))
        let exif = (width != nil || height != nil)
            ? AssetExif(exifImageWidth: width, exifImageHeight: height)
            : nil
        return ImmichAsset(id: id, type: .image, originalFileName: "\(id).jpg",
                           localDateTime: Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date),
                           isFavorite: favorite, isTrashed: false, originalMimeType: "image/jpeg",
                           exifInfo: exif, tags: nil, livePhotoVideoId: nil, deviceAssetId: nil,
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

    func testBurstsBoundTotalSpanToPreventLongChains() {
        // Every consecutive pair is 10s apart (<= maxGap 15), but span cap is 25s.
        let photos = [photo("a", at: 0), photo("b", at: 10), photo("c", at: 20),
                      photo("d", at: 30), photo("e", at: 40)]
        let groups = SimilarPhotoGrouper.bursts(photos, maxGap: 15, maxSpan: 25)
        XCTAssertEqual(ids(groups), [["a", "b", "c"], ["d", "e"]])
    }

    func testClusterPreventsChainingDrift() {
        // a≈b (0.5), b≈c (0.5), but a≠c (1.1): complete-linkage must NOT merge a and c.
        let burst = [photo("a", at: 0), photo("b", at: 1), photo("c", at: 2)]
        let distances: [String: Float] = ["a-b": 0.5, "b-c": 0.5, "a-c": 1.1]
        let groups = SimilarPhotoGrouper.cluster(burst, threshold: 0.7) {
            distances["\($0.id)-\($1.id)"] ?? distances["\($1.id)-\($0.id)"]
        }
        XCTAssertEqual(ids(groups), [["a", "b"]])
    }

    func testClusterCatchesInterleavedRetakes() {
        // User takes a, turns away for x, then retakes a2 of the same scene.
        let burst = [photo("a", at: 0), photo("x", at: 1), photo("a2", at: 2)]
        let distances: [String: Float] = ["a-x": 1.1, "x-a2": 1.1, "a-a2": 0.35]
        let groups = SimilarPhotoGrouper.cluster(burst, threshold: 0.7) {
            distances["\($0.id)-\($1.id)"] ?? distances["\($1.id)-\($0.id)"]
        }
        XCTAssertEqual(ids(groups), [["a", "a2"]])
    }

    func testUnknownDistanceOnlyPairsVeryCloseShots() {
        // Within 2s -> grouped; 10s apart with unknown distance -> not blindly merged.
        let tight = [photo("a", at: 0), photo("b", at: 1)]
        XCTAssertEqual(ids(SimilarPhotoGrouper.cluster(tight, threshold: 0.7) { _, _ in nil }), [["a", "b"]])

        let wide = [photo("a", at: 0), photo("b", at: 10)]
        XCTAssertTrue(SimilarPhotoGrouper.cluster(wide, threshold: 0.7) { _, _ in nil }.isEmpty)
    }

    func testClusterDropsLoneShots() {
        let burst = [photo("a", at: 0), photo("b", at: 1), photo("c", at: 2)]
        let groups = SimilarPhotoGrouper.cluster(burst, threshold: 0.7) { _, _ in 1.0 }
        XCTAssertTrue(groups.isEmpty)
    }

    func testSuggestionPrefersFavouritesThenCompositeQualityThenResolution() {
        let a = photo("a", at: 0, width: 1000, height: 1000)
        let b = photo("b", at: 1, favorite: true, width: 1000, height: 1000)
        let c = photo("c", at: 2, width: 4000, height: 3000)

        let sharpGood = PhotoQualityMetrics(
            peakSharpness: 320, meanSharpness: 180, darkFraction: 0.05, brightFraction: 0.05,
            lumaStdDev: 45, aestheticsScore: 0.4, isUtility: false, faceQuality: 0.8,
            pixelWidth: 4000, pixelHeight: 3000, hasMediaError: false
        )
        let blurryUtility = PhotoQualityMetrics(
            peakSharpness: 25, meanSharpness: 15, darkFraction: 0.05, brightFraction: 0.05,
            lumaStdDev: 30, aestheticsScore: 0.4, isUtility: true, faceQuality: 0.2,
            pixelWidth: 4000, pixelHeight: 3000, hasMediaError: false
        )

        // Favorites always win.
        XCTAssertEqual(SimilarPhotoGrouper.suggestedKeepers(in: [a, b, c], qualities: ["c": sharpGood]), ["b"])
        // Without favorites, sharp non-utility with better face quality beats blurry utility.
        XCTAssertEqual(SimilarPhotoGrouper.suggestedKeepers(in: [a, c], qualities: ["a": blurryUtility, "c": sharpGood]), ["c"])
        // Without metrics, higher resolution beats lower resolution.
        XCTAssertEqual(SimilarPhotoGrouper.suggestedKeepers(in: [a, c], qualities: [:]), ["c"])
    }

    /// A group is never preselected for the trash in full.
    func testGroupAlwaysKeepsSomething() {
        let group = SimilarGroup(id: "g", assets: [photo("a", at: 0), photo("b", at: 1)],
                                 suggestedKeepIDs: ["not-in-group"])
        XCTAssertEqual(group.suggestedKeepIDs, ["a"])
    }

    /// The suggested keeper always comes first so the user compares from #1.
    func testSuggestedKeeperIsPlacedFirst() {
        let group = SimilarGroup(id: "g",
                                 assets: [photo("a", at: 0), photo("b", at: 1), photo("c", at: 2)],
                                 suggestedKeepIDs: ["b"])
        XCTAssertEqual(group.assets.map(\.id), ["b", "a", "c"])
    }
}
