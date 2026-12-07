import Foundation

/// One released version and what changed in it. Newest first in `Changelog`.
struct ReleaseNote: Identifiable {
    let version: String
    let date: String
    let changes: [String]
    var id: String { version }
}

enum Changelog {
    /// The app's marketing version, read from the bundle.
    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }

    static let releases: [ReleaseNote] = [
        ReleaseNote(version: "1.2.1", date: "2026-12-07", changes: [
            "Fixed the macOS library grid stopping at 500 items instead of loading further pages as you scroll.",
            "Fixed the macOS app becoming unresponsive while scrolling large libraries by replacing per-cell geometry tracking and per-tile spinners with lightweight layout math and offscreen thumbnail release.",
            "Fixed photos occasionally appearing blank in Similar Photos by fixing image-loader cancellation deduplication, prioritizing compare previews over background thumbnails, and showing cached thumbnails immediately while full previews load.",
        ]),
        ReleaseNote(version: "1.2.0", date: "2026-12-07", changes: [
            "New Similar Photos tool: finds shots taken seconds apart that look alike, suggests the best one, and lets you mark rejects and delete them in one batch.",
            "New Duplicates tool: works through Immich's duplicate detection side-by-side, plus “Mark Exact Copies” for groups matching in file size and album membership.",
            "Similar Photos and Duplicates: resize previews with the slider or ⌘− / ⌘= (remembered), inspect file size and album memberships, auto-tag kept photos as culled, undo marks, and use your Trash key there too.",
            "Zoom into photos in the culling deck (Z or double-click, with drag to pan) and press I to inspect EXIF metadata, file details, and albums.",
            "Action confirmation HUD and live toggle labels in the culling deck.",
            "Right-click photos in the grid or deck to trash, add to an album, or start culling from that shot, plus Image → Move to Trash in the menu bar.",
            "Hide already-culled photos directly from the browse grid filter menu.",
            "Albums are listed alphabetically in the sidebar and menus, and blank-titled albums show as “Untitled” with their date range.",
            "Faster image loading and smoother scrolling with pre-decoded memory caching, bounded concurrent downloads, and incremental grid paging.",
            "Grid navigation polish: Shift-arrow grows selections, arrows scroll to follow focus, drag-select focuses the first selected shot, and the media filter survives returning from the deck.",
            "More reliable error recovery and cleaner toolbars: dismissible deck errors, Retry preserving your starting photo, and safe rollback on failed grid trashes.",
        ]),
        ReleaseNote(version: "1.1", date: "2026-09-30", changes: [
            "Turn “offer already-culled photos” on or off from the filter menu, in the deck and the grid.",
            "Libraries over 5,000 items no longer stall once the first 5,000 are culled.",
            "Trashed items are removed from Photos when you leave culling, even mid-run.",
            "A trash or undo the server rejects is rolled back instead of silently counted.",
            "Safer Photos matching: a photo with no capture date is never matched by filename alone.",
            "Restoring a Live Photo from the trash restores its motion too.",
            "Nested tags (e.g. Trips/culled) are matched and written correctly.",
            "The grid shows album-membership badges, follows the review order, and names the active filter.",
            "Add selected photos to an album straight from the browse grid.",
            "Search field to narrow down the album list in the sidebar.",
            "Press Space in the grid to start culling from the focused photo.",
            "Returning from the deck scrolls the grid back to where you were, not the top.",
        ]),
        ReleaseNote(version: "1.0.1", date: "2026-07-22", changes: [
            "Fixed a crash when a video appeared in the culling deck.",
            "The culling window can now be resized freely.",
            "Press Space to play or pause a video while culling.",
        ]),
        ReleaseNote(version: "1.0", date: "2026-07-22", changes: [
            "First macOS release — keyboard-first culling sharing the iOS app's engine.",
            "Split-view home over the whole library, the unsorted pile, or any album, with a trash bin.",
            "Browse grid with macOS-Photos multi-select (click, ⌘/⇧-click, drag-marquee, ⌘A, arrow keys) and a configurable thumbnail size.",
            "Configurable keyboard shortcuts for every action, in Settings → Shortcuts.",
            "Removes culled items from this Mac's Photos library.",
        ]),
    ]
}
