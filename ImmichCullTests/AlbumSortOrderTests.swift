import XCTest

final class AlbumSortOrderTests: XCTestCase {
    private func album(id: String, name: String, endDate: String? = nil, startDate: String? = nil,
                       updatedAt: String? = nil) -> ImmichAlbum {
        ImmichAlbum(id: id, albumName: name, assetCount: 1, albumThumbnailAssetId: nil,
                    startDate: startDate, endDate: endDate, updatedAt: updatedAt)
    }

    func testDateDescendingAndAscendingKeepUndatedLast() {
        let albums = [
            album(id: "undated", name: "Empty"),
            album(id: "mid", name: "Album 10", endDate: "2026-05-01T12:00:00.000Z"),
            album(id: "old", name: "Album 2", endDate: "2025-01-01T12:00:00.000Z"),
            album(id: "new", name: "Trip", endDate: "2026-12-01T12:00:00.000Z"),
        ]

        XCTAssertEqual(albums.sorted(by: .dateDesc).map(\.id), ["new", "mid", "old", "undated"])
        XCTAssertEqual(albums.sorted(by: .dateAsc).map(\.id), ["old", "mid", "new", "undated"])
    }

    func testNameAscendingAndDescendingUseNaturalOrder() {
        let albums = [
            album(id: "a10", name: "Album 10"),
            album(id: "a2", name: "Album 2"),
            album(id: "z", name: "Zoo"),
        ]

        XCTAssertEqual(albums.sorted(by: .nameAsc).map(\.id), ["a2", "a10", "z"])
        XCTAssertEqual(albums.sorted(by: .nameDesc).map(\.id), ["z", "a10", "a2"])
    }
}
