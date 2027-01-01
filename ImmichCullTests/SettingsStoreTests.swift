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

    func testAlbumSortAndSkipTrashDefaultsAndPersistence() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "albumSortOrder")
        defaults.removeObject(forKey: "skipTrashConfirmation")

        let settings = SettingsStore()
        XCTAssertEqual(settings.albumSortOrder, .dateDesc)
        XCTAssertFalse(settings.skipTrashConfirmation)

        settings.albumSortOrder = .nameAsc
        settings.skipTrashConfirmation = true

        let reloaded = SettingsStore()
        XCTAssertEqual(reloaded.albumSortOrder, .nameAsc)
        XCTAssertTrue(reloaded.skipTrashConfirmation)

        defaults.removeObject(forKey: "albumSortOrder")
        defaults.removeObject(forKey: "skipTrashConfirmation")
    }
}
