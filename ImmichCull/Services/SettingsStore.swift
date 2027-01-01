import Foundation
import Observation

@MainActor
@Observable
final class SettingsStore {
    private enum Keys {
        static let serverURL = "serverURL"
        static let order = "cullOrder"
        static let albumSortOrder = "albumSortOrder"
        static let skipTrashConfirmation = "skipTrashConfirmation"
        static let destinationAlbumID = "destinationAlbumID"
        static let destinationAlbumName = "destinationAlbumName"
        static let reOfferChecked = "reOfferChecked"
        /// Superseded by `checkedTagNames` + `markTagName`; still read once by
        /// the migration in `init`.
        static let legacyCheckedTagName = "checkedTagName"
        static let checkedTagNames = "checkedTagNames"
        static let markTagName = "markTagName"
        static let didMigrateTags = "didMigrateTags"
        static let appearance = "appearance"
        static let showCardInfo = "showCardInfo"
        static let alsoDeleteFromPhotos = "alsoDeleteFromPhotos"
        static let includePhotos = "includePhotos"
        static let includeVideos = "includeVideos"
        static let apiKey = "apiKey"
        static let swipeUp = "swipeUpAction"
        static let swipeDown = "swipeDownAction"
        static let swipeLeft = "swipeLeftAction"
        static let swipeRight = "swipeRightAction"
        // macOS-only additions; ignored by the iOS app.
        static let thumbnailSize = "thumbnailSize"
        static let similarPreviewSize = "similarPreviewSize"
        static let keyBindings = "keyBindings"
        static let showFilmstrip = "showFilmstrip"
        // Shared tool preferences (used on both iOS and macOS).
        static let similarReviewTagName = "similarReviewTagName"
        static let badReviewTagName = "badReviewTagName"
        static let billsReviewTagName = "billsReviewTagName"
        static let offerReviewedSimilar = "offerReviewedSimilar"
        static let offerReviewedBad = "offerReviewedBad"
        static let offerReviewedBills = "offerReviewedBills"
        static let recentAlbumIDs = "recentAlbumIDs"
        static let screenshotsAlbumID = "screenshotsAlbumID"
        static let screenshotsAlbumName = "screenshotsAlbumName"
        static let invoicesAlbumID = "invoicesAlbumID"
        static let invoicesAlbumName = "invoicesAlbumName"
    }

    @ObservationIgnored private var cachedClient: (url: URL, apiKey: String, client: ImmichClient)?

    var serverURLString: String {
        didSet {
            cachedClient = nil
            UserDefaults.standard.set(serverURLString, forKey: Keys.serverURL)
        }
    }
    var apiKey: String {
        didSet {
            cachedClient = nil
            KeychainStore.set(apiKey, for: Keys.apiKey)
        }
    }
    var order: CullOrder {
        didSet { UserDefaults.standard.set(order.rawValue, forKey: Keys.order) }
    }
    /// Sort order for album lists on iOS and macOS. Defaults to date descending.
    var albumSortOrder: AlbumSortOrder {
        didSet { UserDefaults.standard.set(albumSortOrder.rawValue, forKey: Keys.albumSortOrder) }
    }
    /// When true, moving items to the Immich trash from grids and tools runs
    /// immediately without a confirmation dialog. Permanent deletes in the
    /// Trash Bin always confirm.
    var skipTrashConfirmation: Bool {
        didSet { UserDefaults.standard.set(skipTrashConfirmation, forKey: Keys.skipTrashConfirmation) }
    }
    var destinationAlbumID: String {
        didSet { UserDefaults.standard.set(destinationAlbumID, forKey: Keys.destinationAlbumID) }
    }
    var destinationAlbumName: String {
        didSet { UserDefaults.standard.set(destinationAlbumName, forKey: Keys.destinationAlbumName) }
    }
    /// When true, assets already marked checked are offered again.
    var reOfferChecked: Bool {
        didSet { UserDefaults.standard.set(reOfferChecked, forKey: Keys.reOfferChecked) }
    }
    /// Tags that mean "already culled". An asset carrying any of them is
    /// treated as reviewed and left out of the run unless `reOfferChecked`.
    var checkedTagNames: [String] {
        didSet { UserDefaults.standard.set(checkedTagNames, forKey: Keys.checkedTagNames) }
    }
    /// The one tag actually written when an asset is marked reviewed. Separate
    /// from `checkedTagNames` because reading many tags and writing one are
    /// different jobs — you may want to honour a tag you never apply yourself.
    var markTagName: String {
        didSet { UserDefaults.standard.set(markTagName, forKey: Keys.markTagName) }
    }
    var appearance: AppTheme {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: Keys.appearance) }
    }
    /// Whether the filename and capture date are shown under the current card.
    var showCardInfo: Bool {
        didSet { UserDefaults.standard.set(showCardInfo, forKey: Keys.showCardInfo) }
    }
    /// Also remove the matching photo/video from the local iPhone library when trashing.
    var alsoDeleteFromPhotos: Bool {
        didSet { UserDefaults.standard.set(alsoDeleteFromPhotos, forKey: Keys.alsoDeleteFromPhotos) }
    }
    /// Which asset kinds a culling run offers. Both default to on; turning both
    /// off would leave nothing to cull, so `mediaFilter` falls back to all.
    var includePhotos: Bool {
        didSet { UserDefaults.standard.set(includePhotos, forKey: Keys.includePhotos) }
    }
    var includeVideos: Bool {
        didSet { UserDefaults.standard.set(includeVideos, forKey: Keys.includeVideos) }
    }

    var mediaFilter: MediaTypeFilter {
        .from(includePhotos: includePhotos, includeVideos: includeVideos)
    }

    var swipeUpAction: SwipeAction {
        didSet { UserDefaults.standard.set(swipeUpAction.rawValue, forKey: Keys.swipeUp) }
    }
    var swipeDownAction: SwipeAction {
        didSet { UserDefaults.standard.set(swipeDownAction.rawValue, forKey: Keys.swipeDown) }
    }
    var swipeLeftAction: SwipeAction {
        didSet { UserDefaults.standard.set(swipeLeftAction.rawValue, forKey: Keys.swipeLeft) }
    }
    var swipeRightAction: SwipeAction {
        didSet { UserDefaults.standard.set(swipeRightAction.rawValue, forKey: Keys.swipeRight) }
    }

    func action(for direction: SwipeDirection) -> SwipeAction {
        switch direction {
        case .up: swipeUpAction
        case .down: swipeDownAction
        case .left: swipeLeftAction
        case .right: swipeRightAction
        }
    }

    // MARK: macOS-only preferences

    /// Minimum grid cell size (points) for the macOS browse grid; the column
    /// count re-flows from it. Ignored on iOS. Default registered at 140.
    var thumbnailSize: Double {
        didSet { UserDefaults.standard.set(thumbnailSize, forKey: Keys.thumbnailSize) }
    }

    /// macOS-only: the card width in the Similar Photos / Duplicates picker.
    var similarPreviewSize: Double {
        didSet { UserDefaults.standard.set(similarPreviewSize, forKey: Keys.similarPreviewSize) }
    }

    /// Tag written to kept photos in Similar Photos / Duplicates so reviewed
    /// groups aren't offered again unless `offerReviewedSimilar` is enabled.
    var similarReviewTagName: String {
        didSet { UserDefaults.standard.set(similarReviewTagName, forKey: Keys.similarReviewTagName) }
    }

    /// Tag written to kept photos in Bad Photos so reviewed items aren't
    /// offered again unless `offerReviewedBad` is enabled.
    var badReviewTagName: String {
        didSet { UserDefaults.standard.set(badReviewTagName, forKey: Keys.badReviewTagName) }
    }

    /// Tag written to kept or filed photos in Bills & Invoices so reviewed
    /// items aren't offered again unless `offerReviewedBills` is enabled.
    var billsReviewTagName: String {
        didSet { UserDefaults.standard.set(billsReviewTagName, forKey: Keys.billsReviewTagName) }
    }

    /// Per-tool filter: show already-reviewed groups in Similar Photos / Duplicates.
    var offerReviewedSimilar: Bool {
        didSet { UserDefaults.standard.set(offerReviewedSimilar, forKey: Keys.offerReviewedSimilar) }
    }

    /// Per-tool filter: show already-reviewed photos in Bad Photos.
    var offerReviewedBad: Bool {
        didSet { UserDefaults.standard.set(offerReviewedBad, forKey: Keys.offerReviewedBad) }
    }

    /// Per-tool filter: show already-reviewed photos in Bills & Invoices.
    var offerReviewedBills: Bool {
        didSet { UserDefaults.standard.set(offerReviewedBills, forKey: Keys.offerReviewedBills) }
    }

    /// macOS deck: show the horizontal filmstrip scrubber above the footer (`F`).
    var showFilmstrip: Bool {
        didSet { UserDefaults.standard.set(showFilmstrip, forKey: Keys.showFilmstrip) }
    }

    /// Destination album for the Screenshots tool.
    var screenshotsAlbumID: String {
        didSet { UserDefaults.standard.set(screenshotsAlbumID, forKey: Keys.screenshotsAlbumID) }
    }
    var screenshotsAlbumName: String {
        didSet { UserDefaults.standard.set(screenshotsAlbumName, forKey: Keys.screenshotsAlbumName) }
    }

    /// Destination album for the Bills & Invoices tool.
    var invoicesAlbumID: String {
        didSet { UserDefaults.standard.set(invoicesAlbumID, forKey: Keys.invoicesAlbumID) }
    }
    var invoicesAlbumName: String {
        didSet { UserDefaults.standard.set(invoicesAlbumName, forKey: Keys.invoicesAlbumName) }
    }

    /// Recently used album IDs for the deck's Quick Album Picker (most recent first).
    var recentAlbumIDs: [String] {
        didSet { UserDefaults.standard.set(recentAlbumIDs, forKey: Keys.recentAlbumIDs) }
    }

    func recordRecentAlbum(_ albumID: String) {
        guard !albumID.isEmpty else { return }
        var updated = recentAlbumIDs.filter { $0 != albumID }
        updated.insert(albumID, at: 0)
        if updated.count > 5 { updated = Array(updated.prefix(5)) }
        recentAlbumIDs = updated
    }

    /// macOS keyboard bindings, keyed by action id (see the mac target's
    /// `MacAction`). Persisted as JSON. Empty means "use the built-in defaults",
    /// which the macOS target fills in on launch.
    var keyBindings: [String: CullShortcut] {
        didSet {
            if let data = try? JSONEncoder().encode(keyBindings) {
                UserDefaults.standard.set(data, forKey: Keys.keyBindings)
            }
        }
    }

    init() {
        // Defaults for toggles that should start enabled.
        UserDefaults.standard.register(defaults: [
            Keys.alsoDeleteFromPhotos: true,
            Keys.includePhotos: true,
            Keys.includeVideos: true,
            Keys.thumbnailSize: 140.0,
            Keys.similarPreviewSize: 260.0,
            Keys.similarReviewTagName: "similar-reviewed",
            Keys.badReviewTagName: "bad-reviewed",
            Keys.billsReviewTagName: "bills-reviewed",
            Keys.showFilmstrip: true,
        ])

        // UI tests pass this flag to start from a clean slate.
        if CommandLine.arguments.contains("--uitest-reset") {
            if let bundleID = Bundle.main.bundleIdentifier {
                UserDefaults.standard.removePersistentDomain(forName: bundleID)
            }
            KeychainStore.delete(Keys.apiKey)
        }
        let defaults = UserDefaults.standard
        serverURLString = defaults.string(forKey: Keys.serverURL) ?? ""
        apiKey = KeychainStore.string(for: Keys.apiKey) ?? ""
        order = CullOrder(rawValue: defaults.string(forKey: Keys.order) ?? "") ?? .newestFirst
        albumSortOrder = AlbumSortOrder(rawValue: defaults.string(forKey: Keys.albumSortOrder) ?? "") ?? .dateDesc
        skipTrashConfirmation = defaults.bool(forKey: Keys.skipTrashConfirmation)
        destinationAlbumID = defaults.string(forKey: Keys.destinationAlbumID) ?? ""
        destinationAlbumName = defaults.string(forKey: Keys.destinationAlbumName) ?? ""
        screenshotsAlbumID = defaults.string(forKey: Keys.screenshotsAlbumID) ?? ""
        screenshotsAlbumName = defaults.string(forKey: Keys.screenshotsAlbumName) ?? ""
        invoicesAlbumID = defaults.string(forKey: Keys.invoicesAlbumID) ?? ""
        invoicesAlbumName = defaults.string(forKey: Keys.invoicesAlbumName) ?? ""
        reOfferChecked = defaults.bool(forKey: Keys.reOfferChecked)
        (checkedTagNames, markTagName) = Self.loadTagSettings(from: defaults)
        // Defaults to .system, i.e. follow the device appearance.
        appearance = AppTheme(rawValue: defaults.string(forKey: Keys.appearance) ?? "") ?? .system
        showCardInfo = defaults.bool(forKey: Keys.showCardInfo) // Defaults to false (hidden).
        alsoDeleteFromPhotos = defaults.bool(forKey: Keys.alsoDeleteFromPhotos)
        includePhotos = defaults.bool(forKey: Keys.includePhotos)
        includeVideos = defaults.bool(forKey: Keys.includeVideos)
        swipeUpAction = SwipeAction(rawValue: defaults.string(forKey: Keys.swipeUp) ?? "") ?? .trash
        swipeDownAction = SwipeAction(rawValue: defaults.string(forKey: Keys.swipeDown) ?? "") ?? .saveToAlbum
        swipeLeftAction = SwipeAction(rawValue: defaults.string(forKey: Keys.swipeLeft) ?? "") ?? .nextImage
        swipeRightAction = SwipeAction(rawValue: defaults.string(forKey: Keys.swipeRight) ?? "") ?? .previousImage
        thumbnailSize = defaults.double(forKey: Keys.thumbnailSize)
        similarPreviewSize = defaults.double(forKey: Keys.similarPreviewSize)
        let storedSimilarTag = defaults.string(forKey: Keys.similarReviewTagName)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        similarReviewTagName = storedSimilarTag.isEmpty ? "similar-reviewed" : storedSimilarTag
        let storedBadTag = defaults.string(forKey: Keys.badReviewTagName)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        badReviewTagName = storedBadTag.isEmpty ? "bad-reviewed" : storedBadTag
        let storedBillsTag = defaults.string(forKey: Keys.billsReviewTagName)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        billsReviewTagName = storedBillsTag.isEmpty ? "bills-reviewed" : storedBillsTag
        offerReviewedSimilar = defaults.bool(forKey: Keys.offerReviewedSimilar)
        offerReviewedBad = defaults.bool(forKey: Keys.offerReviewedBad)
        offerReviewedBills = defaults.bool(forKey: Keys.offerReviewedBills)
        showFilmstrip = defaults.bool(forKey: Keys.showFilmstrip)
        recentAlbumIDs = defaults.stringArray(forKey: Keys.recentAlbumIDs) ?? []
        if let data = defaults.data(forKey: Keys.keyBindings),
           let decoded = try? JSONDecoder().decode([String: CullShortcut].self, from: data) {
            keyBindings = decoded
        } else {
            keyBindings = [:]
        }

        // UI tests can preconfigure the pull-down destination album, since
        // XCUITest cannot reliably tap iOS 26 toolbar buttons to reach Settings.
        let environment = ProcessInfo.processInfo.environment
        if let albumID = environment["UITEST_ALBUM_ID"] {
            destinationAlbumID = albumID
            destinationAlbumName = environment["UITEST_ALBUM_NAME"] ?? "Album"
        }
        // Same reasoning for the tag settings, which are two screens deep.
        if let tags = environment["UITEST_CHECKED_TAGS"] {
            checkedTagNames = tags.split(separator: ",").map(String.init)
            markTagName = checkedTagNames.first ?? markTagName
        }
        // Direct connection injection for automated/visual test runs.
        if let url = environment["UITEST_SERVER_URL"] {
            serverURLString = url
        }
        if let key = environment["UITEST_API_KEY"] {
            apiKey = key
        }
        // Keep the photo-library permission prompt out of automated runs.
        if environment["UITEST_DISABLE_PHOTO_DELETE"] != nil {
            alsoDeleteFromPhotos = false
        }
    }

    /// Reads the tag settings, migrating the single `checkedTagName` this app
    /// used to store into the exclusion list plus the write tag.
    ///
    /// The write is explicit rather than relying on the `didSet` accessors:
    /// `didSet` does not fire for the first assignment to a property inside
    /// `init`, which is what lets the other settings load without rewriting
    /// themselves. A migration written that way would silently re-derive from
    /// the legacy key on every launch instead of completing once, so a later
    /// edit to the list could be undone by the next launch.
    private static func loadTagSettings(from defaults: UserDefaults) -> (names: [String], mark: String) {
        let fallback = "culled"

        if !defaults.bool(forKey: Keys.didMigrateTags) {
            let legacy = defaults.string(forKey: Keys.legacyCheckedTagName) ?? ""
            let name = legacy.isEmpty ? fallback : legacy
            defaults.set([name], forKey: Keys.checkedTagNames)
            defaults.set(name, forKey: Keys.markTagName)
            defaults.set(true, forKey: Keys.didMigrateTags)
            return ([name], name)
        }

        let stored = defaults.stringArray(forKey: Keys.checkedTagNames) ?? []
        let mark = defaults.string(forKey: Keys.markTagName) ?? ""
        return (stored, mark.isEmpty ? fallback : mark)
    }

    var serverURL: URL? {
        let trimmed = serverURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var normalized = trimmed
        while normalized.hasSuffix("/") { normalized.removeLast() }
        guard let url = URL(string: normalized), url.scheme != nil, url.host() != nil else { return nil }
        return url
    }

    var isConfigured: Bool {
        serverURL != nil && !apiKey.isEmpty
    }

    var client: ImmichClient? {
        guard let serverURL, !apiKey.isEmpty else { return nil }
        if let cached = cachedClient, cached.url == serverURL, cached.apiKey == apiKey {
            return cached.client
        }
        let created = ImmichClient(serverURL: serverURL, apiKey: apiKey)
        cachedClient = (serverURL, apiKey, created)
        return created
    }

    func signOut() {
        serverURLString = ""
        apiKey = ""
        destinationAlbumID = ""
        destinationAlbumName = ""
        screenshotsAlbumID = ""
        screenshotsAlbumName = ""
        invoicesAlbumID = ""
        invoicesAlbumName = ""
        recentAlbumIDs = []
        // Don't leave the previous account's photos in the image cache.
        ImageLoader.shared.clearCache()
    }
}
