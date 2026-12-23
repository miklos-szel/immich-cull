import XCTest

@MainActor
final class SettingsStoreTests: XCTestCase {
    func testSigningOutForgetsEveryAlbumOfThatServer() {
        let settings = SettingsStore()
        settings.destinationAlbumID = "a"
        settings.screenshotsAlbumID = "b"
        settings.screenshotsAlbumName = "B"
        settings.invoicesAlbumID = "c"
        settings.invoicesAlbumName = "C"
        settings.recordRecentAlbum("d")

        settings.signOut()

        XCTAssertEqual([settings.destinationAlbumID, settings.screenshotsAlbumID, settings.screenshotsAlbumName,
                        settings.invoicesAlbumID, settings.invoicesAlbumName], ["", "", "", "", ""])
        XCTAssertTrue(settings.recentAlbumIDs.isEmpty)
    }
}
