import Foundation

enum AlbumSelection: Identifiable, Hashable, Sendable {
    case entireLibrary
    case albums([ImmichAlbum])
    /// Assets that belong to no album — the "unsorted" pile.
    case notInAnyAlbum
    /// Screenshots across the library (detected via `ScreenshotDetector`).
    case screenshots

    var id: String {
        switch self {
        case .entireLibrary:
            "entire-library"
        case .albums(let albums):
            albums.map(\.id).joined(separator: ",")
        case .notInAnyAlbum:
            "not-in-any-album"
        case .screenshots:
            "screenshots"
        }
    }

    /// Album IDs to pass to the search endpoint; nil means no album filter.
    var albumIDs: [String]? {
        switch self {
        case .entireLibrary, .notInAnyAlbum, .screenshots:
            nil
        case .albums(let albums):
            albums.map(\.id)
        }
    }

    /// `true` when the run should fetch only assets in no album.
    var isNotInAlbum: Bool {
        if case .notInAnyAlbum = self { return true }
        return false
    }

    /// Whether EXIF metadata is needed when fetching pages for this selection.
    var needsExif: Bool {
        if case .screenshots = self { return true }
        return false
    }

    /// Client-side filter applied to fetched assets for this selection.
    func includesAsset(_ asset: ImmichAsset) -> Bool {
        switch self {
        case .screenshots:
            ScreenshotDetector.isScreenshot(asset)
        case .entireLibrary, .albums, .notInAnyAlbum:
            asset.type == .image || asset.type == .video
        }
    }

    var title: String {
        switch self {
        case .entireLibrary:
            String(localized: "Entire Library")
        case .albums(let albums):
            albums.map(\.displayName).joined(separator: ", ")
        case .notInAnyAlbum:
            String(localized: "Not in Any Album")
        case .screenshots:
            String(localized: "Screenshots")
        }
    }
}
