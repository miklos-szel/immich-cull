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
        ReleaseNote(version: "1.9.1", date: "2026-12-23", changes: [
            "Move to Album: a photo Immich refuses to add now stays in its source album (it used to be removed anyway) and stays selected, and the app says what went wrong.",
            "Undoing an album add no longer removes a photo that was already in that album before you filed it.",
            "Bad Photos and Bills & Invoices decks: going back and deciding again no longer counts or queues a photo twice, moving to an album can't act on the wrong card, and Undo no longer brings back photos already sent to the trash.",
            "Album counts refresh after a move that only partly succeeded, and the in-album badge stays right after a quick undo.",
            "Trashing or moving photos while a grid or deck is still loading no longer makes it skip the same number of photos further down.",
            "A network hiccup no longer cuts a culling run short: loading retries, and if photos are still missing the summary says so and offers Load the Rest. Clearing every loaded photo in a grid now loads the next page instead of showing \"Nothing here\".",
            "Bad Photos finds photos again: it was skipping up to 500 photos (in a small library, all of them) as supposed bills. It also no longer uses a full CPU core in a narrow window; Offer Already-Reviewed moved into the sensitivity menu.",
            "Titles, messages and delete confirmations show plurals properly instead of raw formatting codes.",
            "Quitting now waits for trashing, moves, tags and the Photos cleanup to finish, and warns if photos are still marked for deletion.",
            "Similar Photos no longer offers photos you already trashed after changing the strictness, and Bad Photos no longer flags healthy photos as unreadable when the server has errors.",
            "A failed album refresh no longer replaces the grid with an error, a failed check for culled photos now says so, and signing out forgets the Screenshots, Invoices and recent albums of that server.",
        ]),
        ReleaseNote(version: "1.9.0", date: "2026-12-08", changes: [
            "Grid Move to Album across every view: Entire Library, Not in Any Album, every Album, Screenshots, Bills & Invoices, and Bad Photos now support moving selected items to any album via the searchable picker or context menu (removing them from the source album/pile).",
        ]),
        ReleaseNote(version: "1.8.0", date: "2026-12-08", changes: [
            "Screenshots and Bills & Invoices: added configurable Screenshots album and Invoices album in Settings → Albums for one-click (and shortcut) moving out of either tool, plus Move to Album… from the Screenshots grid.",
            "Browse grids (including Screenshots): added Mark as Culled for selected items in the selection bar and context menu.",
        ]),
        ReleaseNote(version: "1.7.0", date: "2026-12-08", changes: [
            "New Screenshots tool (sidebar Tools): browse and cull screenshots in the usual way — grid multi-select, inline full-window culling deck, zoom, compare, filmstrip, and local Photos deletion.",
            "New Bills & Invoices tool (sidebar Tools): finds receipts, bills, and invoices via smart search, with sorting (Best Match, Newest First, Oldest First, Largest First), full-window culling deck, and one-step Move to Album (with undo and dedicated bills-reviewed tag).",
            "Bad Photos now automatically excludes screenshots and smart-searched bills/invoices so they aren't falsely flagged for low aesthetics or text-heavy sharpness.",
        ]),
        ReleaseNote(version: "1.6.1", date: "2026-12-08", changes: [
            "Similar Photos and Duplicates: the suggested keeper is now always placed first (#1) so you can compare candidates starting from the system's recommendation.",
        ]),
        ReleaseNote(version: "1.6.0", date: "2026-12-08", changes: [
            "Similar Photos and Duplicates: marked photos are no longer dimmed or covered by a centered icon—instead, they stay at full clarity with a red border and a bottom-center trash badge so you can compare candidates side by side.",
        ]),
        ReleaseNote(version: "1.5.0", date: "2026-12-07", changes: [
            "Bad Photos now uses the same inline full-window culling deck as normal photos: Start Culling / Cull from Selection / Return or Space launches the deck, with 2.5× zoom and pan (Z), 2-up compare (C), toggleable filmstrip (F), quality & EXIF info popover (I), shortcut cheat sheet (?), action HUD, summary screen, and scroll-back on Done.",
        ]),
        ReleaseNote(version: "1.4.0", date: "2026-12-07", changes: [
            "New Pro Slide app icon across iOS and macOS (with an Apple HIG squircle icon on macOS and updated in-app logo on iOS).",
        ]),
        ReleaseNote(version: "1.3.0", date: "2026-12-07", changes: [
            "New Bad Photos tool (sidebar Tools): scans for blurry shots (3×3 tile sharpness so shallow-DOF portraits aren't falsely flagged), low-resolution files, poor Vision quality/utility shots, severe dark/blown/flat exposure defects, and unreadable media errors — with reason badges, filter chips, sensitivity presets, Space-bar full-size metrics inspector, and batch Mark / Keep / Undo / Delete All.",
            "Dedicated per-tool review tracking: Similar Photos & Duplicates (similar-reviewed) and Bad Photos (bad-reviewed) now have their own configurable tags in Settings → Tags and independent “Offer Already-Reviewed” toolbar toggles, so reviewed groups and kept photos stay hidden without coupling to the culling deck.",
            "Upgraded Similar Photos algorithm: complete-linkage pairwise clustering prevents chaining drift and catches interleaved retakes, adds 5 min and 30 min time windows, caches Vision analysis for instant strictness switching, skips reviewed bursts before Vision runs, and ranks suggested keepers using sharpness, face capture quality, Vision aesthetics, and resolution.",
            "Culling deck upgrades: instant progressive startup (shows photo #1 immediately while streaming the rest), deeper prefetching, full-resolution 2.5× zoom, toggleable filmstrip scrubber (F), 2-up compare mode (C) with synchronized zoom and 1/2 pick shortcuts, searchable Quick Album Picker (⇧A) to file into any album, Live Photo playback (Space), live progress strip & mini counters, and a ? shortcut cheat sheet.",
        ]),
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
