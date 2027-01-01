import Foundation
import Observation

/// Drives one culling run: loads the asset queue, applies swipe actions, and supports undo.
///
/// Every swipe is applied locally at once (optimistically) and sent to the
/// server behind it. The local bookkeeping lives in two halves —
/// `applyLocal` and `unapplyLocal` — that commit, undo, and failure rollback
/// all share, so no path can update one piece of state and forget another.
@MainActor
@Observable
final class CullSession {
    enum Phase: Equatable {
        case loading
        case active
        case finished
        case failed(String)
    }

    private static let maxAssets = 5000
    private static let prefetchDepth = 6

    private let client: ImmichClient
    private let selection: AlbumSelection
    private let order: CullOrder
    /// Changeable mid-run from the cull screen, unlike `order`: deciding you
    /// only want to deal with videos is a thing you realise partway through.
    private(set) var mediaFilter: MediaTypeFilter
    /// Cleared for this run by `start()` if the album no longer exists, so a
    /// deleted album reads as "none chosen" instead of failing every swipe.
    private(set) var destinationAlbumID: String
    /// Whether assets that were already culled before this run are offered.
    /// Starts from Settings, switchable mid-run via `setOffersCulled`.
    private(set) var offersCulled: Bool
    /// True while turning `offersCulled` on fetches the culled assets the run
    /// skipped at load.
    private(set) var isLoadingCulled = false
    /// True while pages beyond page 1 are still streaming into the tail of the
    /// queue after progressive startup.
    private(set) var isLoadingMoreAssets = false
    /// Pages beyond the ones loaded couldn't be fetched, so the run is missing
    /// photos. `resumeLoading` picks up where paging stopped.
    private(set) var pagingFailed = false
    private static let maxPagingAttempts = 3
    /// Grows with each attempt; shortened by unit tests.
    @ObservationIgnored var pagingRetryDelay: Duration = .seconds(1)
    /// Tag values (full paths) that mean "already culled" for skipping assets.
    private let checkedTagNames: [String]
    /// The single tag value written when marking an asset culled.
    private let markTagName: String

    private(set) var phase: Phase = .loading
    private(set) var queue: [ImmichAsset] = []
    /// Assets that have left the queue by being acted on. Also what keeps a
    /// filter change from offering them again.
    private(set) var reviewedIDs: Set<String> = []
    /// Bumped whenever a server mutation *finishes*. Views mirroring server
    /// state (the trash badge) key off this instead of the local counters,
    /// which change the instant you swipe — long before the request lands.
    private(set) var serverRevision = 0
    var errorMessage: String?

    private let alsoDeleteFromPhotos: Bool
    /// Assets trashed this session, kept so we can also remove them from the
    /// local photo library when the run ends. A trash the server rejected is
    /// rolled back out of here, so it can never be deleted locally.
    private(set) var trashedAssets: [ImmichAsset] = []
    /// True while the end-of-run cleanup scans the local photo library.
    private(set) var isSearchingPhotoLibrary = false

    /// Per-asset state driving the card/grid badges and the add-or-remove
    /// decision for the toggling actions. See `AssetCullState`.
    private(set) var assetStates: [String: AssetCullState] = [:]
    /// `assetStates` as loaded, before any swipe; the counters are the
    /// difference between the two.
    private var initialStates: [String: AssetCullState] = [:]
    /// The latest action applied to each asset this session.
    private var lastAction: [String: CullActionKind] = [:]
    /// Each loaded asset's position in the fetch, for grids that need a stable
    /// order while the queue itself is rotated by `jump(to:)`.
    private(set) var loadOrder: [String: Int] = [:]

    /// Everything the run loaded, before the media filter. Retained so
    /// switching the filter mid-run can bring assets back without refetching.
    private var allAssets: [ImmichAsset] = []
    /// Assets the server turned out not to have; never offered again.
    private var droppedIDs: Set<String> = []
    /// Assets that carried a culled tag when the run loaded. Tags written by
    /// this run don't count: those assets are reviewed, and handled as such.
    private var culledAtLoad: Set<String> = []
    /// Whether `allAssets` includes the culled ones — true when the run
    /// started with them offered, or once a toggle fetched them.
    private var didFetchCulled = false
    /// The asset the run was opened on. Offered even if culled: the user
    /// picked it.
    private var focusAssetID: String?
    private var albumMemberIDs: Set<String> = []

    private var checkedTag: ImmichTag?
    private var undoStack: [CullActionRecord] = []
    private var backgroundLoadTask: Task<Void, Never>?
    private var cursor = PageCursor()
    /// Keeps page reads and requests that shrink the list from overlapping,
    /// which is what makes `cursor` exact.
    @ObservationIgnored private let listGate = SerialGate()
    private var pagedIDs: Set<String> = []
    private var pagingExcludedIDs: Set<String> = []
    private var loadedAssetIDs: Set<String> = []
    /// Set by `goToPreviousImage`, cleared by the next action.
    private var undoSuppressed = false
    /// Trashed assets already handed to the local-library cleanup.
    private var cleanedIDs: Set<String> = []
    /// Records whose forward server call failed, so a queued undo behind them
    /// skips calling the server (and never re-applies a never-executed trash).
    private var failedRecordIDs: Set<UUID> = []
    /// Album records the server answered with "already so": the photo was in
    /// the album (or out of it) before the swipe, so undoing the swipe must not
    /// change its membership.
    private var noOpAlbumRecordIDs: Set<UUID> = []
    /// The record that last set each photo's destination-album state, by being
    /// applied or undone.
    private var latestAlbumRecordID: [String: UUID] = [:]
    /// Cached session counters, recomputed at the end of every `mutate {}`.
    private(set) var counters = CullCounters()
    /// In-flight server work per asset, so an undo can never overtake the
    /// action it reverses (e.g. restore landing before the delete).
    private var pendingOperations: [String: PendingOperation] = [:]

    private struct PendingOperation {
        let token: UUID
        let task: Task<Void, Never>
    }

    // MARK: Derived state

    var current: ImmichAsset? { queue.first }
    var upNext: ImmichAsset? { queue.dropFirst().first }
    /// Up to 8 most recently reviewed non-deleted assets (oldest first), for
    /// rendering context to the left of `current` in the deck filmstrip.
    var recentReviewedAssets: [ImmichAsset] {
        var seen: Set<String> = []
        var items: [ImmichAsset] = []
        for record in undoStack.reversed() where record.kind != .trash {
            if seen.insert(record.asset.id).inserted {
                items.append(record.asset)
                if items.count >= 8 { break }
            }
        }
        return items.reversed()
    }
    /// What `undo` would bring back — including a deletion.
    var previousAsset: ImmichAsset? { undoStack.last?.asset }
    /// False right after a back-step: see `goToPreviousImage` for why.
    var canUndo: Bool { !undoStack.isEmpty && !undoSuppressed }
    /// What "previous image" would show: the last reviewed photo that wasn't
    /// deleted, since going back steps over deletions instead of reviving them.
    var priorReviewedAsset: ImmichAsset? {
        undoStack.last(where: { $0.kind != .trash })?.asset
    }
    var canGoToPreviousImage: Bool { priorReviewedAsset != nil }
    var hasDestinationAlbum: Bool { !destinationAlbumID.isEmpty }

    var reviewedCount: Int { reviewedIDs.count }
    var totalCount: Int { reviewedCount + queue.count }

    /// Recomputes session counters from state rather than counting per swipe —
    /// see `CullCounters` for the drift that counting caused.
    /// Favourites and album additions are *net*: an asset counts when it ends
    /// the session favourited (or in the album) and didn't start that way.
    private func computeCounters() -> CullCounters {
        var result = CullCounters(trashed: trashedAssets.count)
        result.skipped = lastAction.values.count { $0 == .skip }
        for (id, state) in assetStates {
            let initial = initialStates[id] ?? AssetCullState()
            if state.isFavorite && !initial.isFavorite { result.favorited += 1 }
            if (state.isInDestinationAlbum && !initial.isInDestinationAlbum)
                || (lastAction[id] == .saveToAlbum && !initial.isInDestinationAlbum) {
                result.savedToAlbum += 1
            }
        }
        return result
    }

    var trashedCount: Int { trashedAssets.count }
    var skippedCount: Int { counters.skipped }
    var savedToAlbumCount: Int { counters.savedToAlbum }
    var favoritedCount: Int { counters.favorited }

    func state(for asset: ImmichAsset) -> AssetCullState {
        assetStates[asset.id] ?? AssetCullState()
    }

    private let stats: StatsStore?

    /// `mediaFilter` overrides the Settings default — a grid launching the deck
    /// passes its own, so the photo you started from is actually in the run.
    init(settings: SettingsStore, client: ImmichClient, selection: AlbumSelection,
         stats: StatsStore? = nil, mediaFilter: MediaTypeFilter? = nil) {
        self.client = client
        self.selection = selection
        self.stats = stats
        order = settings.order
        self.mediaFilter = mediaFilter ?? settings.mediaFilter
        destinationAlbumID = (selection == .screenshots && !settings.screenshotsAlbumID.isEmpty)
            ? settings.screenshotsAlbumID
            : settings.destinationAlbumID
        offersCulled = settings.reOfferChecked
        checkedTagNames = settings.checkedTagNames
        markTagName = settings.markTagName
        alsoDeleteFromPhotos = settings.alsoDeleteFromPhotos
    }

    /// Loads the run progressively: page 1 (up to 250 offerable items) moves the
    /// deck to `.active` immediately so photo #1 appears without waiting for
    /// 5,000 items to page, while remaining pages stream into the queue tail.
    func start(focusAssetID: String? = nil) async {
        backgroundLoadTask?.cancel()
        backgroundLoadTask = nil
        isLoadingMoreAssets = false
        pagingFailed = false
        cursor = PageCursor()
        phase = .loading
        do {
            // The tag is needed for marking even when checked assets are re-offered.
            let markTag = try await client.upsertTag(value: markTagName)
            checkedTag = markTag

            // Run independent startup lookups in parallel: checked tag IDs,
            // destination-album validation, and destination-album membership.
            async let checkedTask = AssetStateSeeder.checkedIDs(
                client: client, tagValues: checkedTagNames, alsoTagID: markTag.id,
                albumIDs: selection.albumIDs, isNotInAlbum: selection.isNotInAlbum ? true : nil
            )
            async let albumsList: [ImmichAlbum]? = hasDestinationAlbum ? (try? await client.albums()) : nil
            async let membersTask: Set<String> = hasDestinationAlbum
                ? ((try? await AssetStateSeeder.albumMemberIDs(client: client, albumID: destinationAlbumID)) ?? [])
                : []

            let checkedIDs = try await checkedTask
            if let serverAlbums = await albumsList, !serverAlbums.contains(where: { $0.id == destinationAlbumID }) {
                destinationAlbumID = ""
                errorMessage = String(localized: "The destination album no longer exists on the server. Choose another in Settings.")
            }

            culledAtLoad = checkedIDs
            self.focusAssetID = focusAssetID
            didFetchCulled = offersCulled
            let excluded = offersCulled ? Set<String>() : checkedIDs

            // Fetch pages until we have at least one offerable batch (or exhaust the server).
            var assets: [ImmichAsset] = []
            var seen: Set<String> = []
            while let page = cursor.nextPage, assets.count < Self.maxAssets {
                let result = try await client.searchAssets(
                    page: page, size: ImmichClient.pageSize, order: order.apiValue,
                    albumIDs: selection.albumIDs, tagIDs: nil,
                    isNotInAlbum: selection.isNotInAlbum ? true : nil,
                    visibility: "timeline"
                )
                for item in result.assets.items where seen.insert(item.id).inserted {
                    if selection.includesAsset(item) && !excluded.contains(item.id) {
                        assets.append(item)
                        if assets.count >= Self.maxAssets { break }
                    }
                }
                cursor.finish(page: page, serverHasMore: result.hasMore(after: page))
                // Ready as soon as we have at least one item matching the active filter.
                if assets.contains(where: { mediaFilter.includes($0.type) }) {
                    break
                }
            }

            if let focusAssetID, !assets.contains(where: { $0.id == focusAssetID }),
               let focus = try? await client.asset(id: focusAssetID),
               !(focus.isTrashed ?? false), mediaFilter.includes(focus.type) {
                assets.append(focus)
                seen.insert(focus.id)
            }

            allAssets = assets
            loadedAssetIDs = Set(assets.map(\.id))
            loadOrder = Dictionary(uniqueKeysWithValues: assets.enumerated().map { ($1.id, $0) })
            queue = allAssets.filter(isOfferable)
            albumMemberIDs = hasDestinationAlbum ? await membersTask : []
            assetStates = AssetStateSeeder.states(for: allAssets, checkedIDs: checkedIDs, albumMemberIDs: albumMemberIDs)
            initialStates = assetStates
            counters = computeCounters()
            phase = queue.isEmpty ? .finished : .active
            if let focusAssetID {
                jump(toID: focusAssetID)
            }
            prefetchUpcoming()
            assertConsistent()

            pagedIDs = seen
            pagingExcludedIDs = excluded
            startBackgroundPaging()
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// Fetches what `pagingFailed` left out.
    func resumeLoading() {
        guard pagingFailed, !isLoadingMoreAssets else { return }
        startBackgroundPaging()
    }

    private func startBackgroundPaging() {
        guard cursor.nextPage != nil, allAssets.count < Self.maxAssets else { return }
        isLoadingMoreAssets = true
        pagingFailed = false
        backgroundLoadTask = Task { @MainActor [weak self] in
            var failures = 0
            while let self, !Task.isCancelled, self.cursor.nextPage != nil,
                  self.allAssets.count < Self.maxAssets {
                do {
                    try await self.listGate.run { try await self.loadNextPage() }
                    failures = 0
                } catch {
                    guard !Task.isCancelled else { return }
                    failures += 1
                    if failures >= Self.maxPagingAttempts {
                        self.pagingFailed = true
                        self.errorMessage = String(localized: "Couldn't load the rest of the photos: \(error.localizedDescription)")
                        break
                    }
                    try? await Task.sleep(for: self.pagingRetryDelay * failures)
                }
            }
            // A cancelled load has been replaced or closed; the flag isn't its own.
            if !Task.isCancelled { self?.isLoadingMoreAssets = false }
        }
    }

    private func loadNextPage() async throws {
        guard let page = cursor.nextPage else { return }
        let result = try await client.searchAssets(
            page: page, size: ImmichClient.pageSize, order: order.apiValue,
            albumIDs: selection.albumIDs, tagIDs: nil,
            isNotInAlbum: selection.isNotInAlbum ? true : nil,
            visibility: "timeline"
        )
        try Task.checkCancellation()
        cursor.finish(page: page, serverHasMore: result.hasMore(after: page))

        let budget = max(0, Self.maxAssets - allAssets.count)
        var added: [ImmichAsset] = []
        for item in result.assets.items where pagedIDs.insert(item.id).inserted {
            guard selection.includesAsset(item),
                  !pagingExcludedIDs.contains(item.id),
                  !loadedAssetIDs.contains(item.id) else { continue }
            added.append(item)
            if added.count >= budget { break }
        }
        guard !added.isEmpty else { return }
        let base = allAssets.count
        let seeded = AssetStateSeeder.states(for: added, checkedIDs: culledAtLoad, albumMemberIDs: albumMemberIDs)
        mutate {
            for (offset, asset) in added.enumerated() {
                loadOrder[asset.id] = base + offset
                loadedAssetIDs.insert(asset.id)
                assetStates[asset.id] = seeded[asset.id]
                initialStates[asset.id] = seeded[asset.id]
            }
            allAssets += added
            let offerable = added.filter(isOfferable)
            if !offerable.isEmpty {
                queue += offerable
                if phase == .finished {
                    phase = .active
                }
            }
        }
        prefetchUpcoming()
    }

    /// Sends a request that takes `count` photos out of the list this run is
    /// still paging through, and moves the cursor back by as many. Also after a
    /// failure: a request that timed out may still have gone through.
    private func shrinkingList(by count: Int, _ work: @MainActor () async throws -> Void) async throws {
        guard cursor.nextPage != nil else { return try await work() }
        try await listGate.run {
            defer { cursor.itemsRemoved(count) }
            try await work()
        }
    }

    /// Whether changing `albumID`'s members takes a photo out of this run's list.
    private func isListed(byAlbum albumID: String) -> Bool {
        selection.isNotInAlbum || selection.albumIDs?.contains(albumID) == true
    }

    /// Waits for background progressive paging to finish; used by unit tests.
    func waitForBackgroundLoad() async {
        await backgroundLoadTask?.value
    }

    /// Ends the run. Waits for queued server work — so nothing the user did is
    /// lost when the screen closes — then removes this session's trashes from
    /// the local photo library if that's enabled. iOS/macOS confirm the batch.
    ///
    /// This runs on *exit*, not when the queue first empties. Hanging it off
    /// the summary screen skipped it entirely when a run was closed early, and
    /// ran it before an "Undo Last" could restore something it had deleted.
    func close() async {
        backgroundLoadTask?.cancel()
        backgroundLoadTask = nil
        isLoadingMoreAssets = false
        await waitForPendingWork()
        guard alsoDeleteFromPhotos else { return }
        let toClean = trashedAssets.filter { !cleanedIDs.contains($0.id) }
        guard !toClean.isEmpty else { return }
        cleanedIDs.formUnion(toClean.map(\.id))
        _ = await TrashPurger.deleteLocalCopies(of: toClean) { searching in
            isSearchingPhotoLibrary = searching
        }
    }

    // MARK: Actions

    func trashCurrent() {
        commit(.trash)
    }

    /// Advance to the next image, tagging this one as reviewed.
    func skipCurrent() {
        commit(.skip)
    }

    /// Adds the current asset to the destination album, or takes it back out if
    /// it's already there. One gesture both ways: once something is in the
    /// album there was previously no way to remove it without leaving the app.
    func saveCurrentToAlbum() {
        guard hasDestinationAlbum else {
            errorMessage = String(localized: "Choose a destination album in Settings first.")
            return
        }
        guard let current else { return }
        commit(state(for: current).isInDestinationAlbum ? .removeFromAlbum : .saveToAlbum)
    }

    /// Files the current asset into any chosen album (from the Quick Album
    /// Picker) with full undo, rollback, and culled-tag consistency.
    func saveCurrent(toAlbum albumID: String) {
        guard !albumID.isEmpty, current != nil else { return }
        if albumID == destinationAlbumID {
            saveCurrentToAlbum()
            return
        }
        commit(.saveToAlbum, targetAlbumID: albumID)
    }

    /// Favorites the current asset, or un-favorites it if it already is.
    func favoriteCurrent() {
        guard let current else { return }
        commit(state(for: current).isFavorite ? .unfavorite : .favorite)
    }

    /// Steps back to the photo before whatever was just done, leaving what was
    /// done alone. Glancing back at the last photo shouldn't quietly un-delete
    /// it, un-favorite it, or pull it out of the album — that's `undo`'s job.
    /// To change your mind about the photo you stepped back to, swipe again:
    /// favorite and add-to-album both toggle.
    ///
    /// Deletions are stepped *over* rather than re-shown, for the same reason
    /// `forgetTrashedAssets` drops them: re-showing an asset that is still
    /// trashed on the server desyncs the queue from it. Everything else still
    /// exists server-side, so re-showing it without a rollback is safe.
    ///
    /// This deliberately does not delegate to `undo`, and touches only the
    /// queue and the reviewed set: the action stays applied on the server, so
    /// `lastAction` and the asset's state stay too — which is what keeps the
    /// counters (and lifetime stats) unchanged, and stops a re-swipe of the
    /// same action from counting the photo twice.
    func goToPreviousImage() {
        mutate {
            while let record = undoStack.last, record.kind == .trash {
                undoStack.removeLast()
            }
            guard let record = undoStack.popLast() else { return }
            reviewedIDs.remove(record.asset.id)
            queue.insert(record.asset, at: 0)
            phase = .active
            // The record this button would have undone is gone, so `undoStack.last`
            // now points at an earlier, off-screen asset. Leaving Undo live would
            // silently revert something you aren't looking at.
            undoSuppressed = true
        }
        prefetchUpcoming()
    }

    /// Narrows or widens what the rest of the run offers.
    ///
    /// The queue is mutated in place rather than rebuilt from `allAssets`,
    /// because its order carries information a rebuild would throw away: the
    /// rotation `jump(to:)` established, and the head position `undo` inserts
    /// at. Rebuilding would also resurrect assets `dropUnavailable` removed.
    func setMediaFilter(_ filter: MediaTypeFilter) {
        guard filter != mediaFilter else { return }
        mediaFilter = filter
        refilterQueue()
    }

    /// Offers — or stops offering — assets that were already culled before this
    /// run, for the rest of it. Same in-place rules as `setMediaFilter`.
    ///
    /// Turning it on for a run that loaded without them fetches them first
    /// (once); a failed fetch leaves the setting off and says so.
    func setOffersCulled(_ offered: Bool) async {
        guard offered != offersCulled, !isLoadingCulled else { return }
        if offered && !didFetchCulled {
            isLoadingCulled = true
            defer { isLoadingCulled = false }
            do {
                try await loadCulledAssets()
            } catch {
                errorMessage = String(localized: "Couldn't load the already-culled photos: \(error.localizedDescription)")
                return
            }
        }
        offersCulled = offered
        refilterQueue()
    }

    /// Whether `asset` belongs in the queue under the current filters.
    private func isOfferable(_ asset: ImmichAsset) -> Bool {
        mediaFilter.includes(asset.type)
            && !reviewedIDs.contains(asset.id)
            && !droppedIDs.contains(asset.id)
            && (offersCulled || !culledAtLoad.contains(asset.id) || asset.id == focusAssetID)
    }

    /// Re-applies the filters to the queue in place. Not rebuilt from
    /// `allAssets`, because the queue's order carries information a rebuild
    /// would throw away: the rotation `jump(to:)` established, and the head
    /// position `undo` inserts at. Newly admitted assets are appended, not
    /// merged back in load order — they have no position that means anything.
    private func refilterQueue() {
        mutate {
            queue.removeAll { !isOfferable($0) }
            let present = Set(queue.map(\.id))
            queue += allAssets.filter { isOfferable($0) && !present.contains($0.id) }
            phase = queue.isEmpty ? .finished : .active
        }
        prefetchUpcoming()
    }

    /// Fetches the culled assets a run that started without them skipped.
    private func loadCulledAssets() async throws {
        let known = Set(allAssets.map(\.id))
        let culled = culledAtLoad
        let remaining = culled.subtracting(known).count
        guard remaining > 0 else {
            didFetchCulled = true
            return
        }
        let fetched = try await client.fetchAssets(
            albumIDs: selection.albumIDs, tagIDs: nil, order: order.apiValue,
            limit: min(Self.maxAssets, remaining),
            isNotInAlbum: selection.isNotInAlbum ? true : nil, visibility: "timeline"
        ) { [selection] asset in
            selection.includesAsset(asset) && culled.contains(asset.id) && !known.contains(asset.id)
        }
        let states = AssetStateSeeder.states(for: fetched, checkedIDs: culled, albumMemberIDs: albumMemberIDs)
        for (index, asset) in fetched.enumerated() {
            loadOrder[asset.id] = allAssets.count + index
            loadedAssetIDs.insert(asset.id)
            assetStates[asset.id] = states[asset.id]
            initialStates[asset.id] = states[asset.id]
        }
        allAssets += fetched
        didFetchCulled = true
    }

    /// Continues the run from `asset`: it becomes the current card and the
    /// images that preceded it move to the end, so nothing is skipped for good.
    func jump(to asset: ImmichAsset) {
        guard let index = queue.firstIndex(where: { $0.id == asset.id }), index > 0 else { return }
        queue = Array(queue[index...]) + Array(queue[..<index])
        prefetchUpcoming()
    }

    /// Same as `jump(to:)` but by ID — used to open the deck already positioned
    /// on the photo tapped in a grid.
    func jump(toID id: String) {
        guard let asset = queue.first(where: { $0.id == id }) else { return }
        jump(to: asset)
    }

    /// Called when a card's image can't be loaded. Confirms with the server
    /// before discarding anything: assets whose preview simply hasn't been
    /// generated must stay reviewable, only genuinely deleted ones are dropped.
    func verifyAndDropIfMissing(_ asset: ImmichAsset) async {
        guard queue.contains(where: { $0.id == asset.id }) else { return }
        guard await client.assetExists(id: asset.id) == false else { return }
        dropUnavailable(asset)
    }

    /// Silently drops an asset the server no longer has. It was never
    /// reviewed, so nothing is sent.
    func dropUnavailable(_ asset: ImmichAsset) {
        guard queue.contains(where: { $0.id == asset.id }) else { return }
        mutate {
            queue.removeAll { $0.id == asset.id }
            assetStates.removeValue(forKey: asset.id)
            // Remembered so a later filter change can't bring the ghost back.
            droppedIDs.insert(asset.id)
            if queue.isEmpty {
                phase = .finished
            }
        }
        prefetchUpcoming()
    }

    /// Trashes several assets at once (from the grid), each individually undoable.
    func trashSelected(_ assets: [ImmichAsset]) {
        guard !assets.isEmpty else { return }
        let idSet = Set(assets.map(\.id))
        let records = assets.map { record(for: $0, kind: .trash) }

        mutate {
            queue.removeAll { idSet.contains($0.id) }
            records.forEach(applyLocal)
            undoSuppressed = false
            if queue.isEmpty {
                phase = .finished
            }
        }
        prefetchUpcoming()

        // Keyed on the visible still IDs, but the server call also carries any
        // paired Live Photo movies so they're trashed together.
        let serverIDs = assets.idsIncludingLivePhotoPairs
        enqueue(assets.map(\.id)) {
            do {
                try await self.shrinkingList(by: assets.count) {
                    try await self.client.trashAssets(ids: serverIDs)
                }
            } catch {
                for record in records {
                    self.rollBack(record, after: error)
                }
            }
            self.serverRevision += 1
        }
    }

    func undo() {
        guard canUndo, let record = undoStack.popLast() else { return }
        mutate {
            unapplyLocal(record)
            queue.insert(record.asset, at: 0)
            phase = .active
        }
        prefetchUpcoming()
        enqueue([record.asset.id]) {
            await self.revert(record)
        }
    }

    /// Forgets assets that left the Immich trash through the bin: they are no
    /// longer this session's to undo, nor to delete locally. Returns how many of
    /// `ids` this session had trashed, so callers can tell them apart from items
    /// that were already in the bin beforehand.
    ///
    /// `restored` decides the lifetime stats: a restore takes the trash back
    /// (like undo), a permanent delete does not — the photo *was* deleted.
    @discardableResult
    func forgetTrashedAssets(ids: Set<String>, restored: Bool) -> Int {
        let removedCount = trashedAssets.count { ids.contains($0.id) }
        guard removedCount > 0 else { return 0 }
        let forget = {
            self.trashedAssets.removeAll { ids.contains($0.id) }
            self.undoStack.removeAll { $0.kind == .trash && ids.contains($0.asset.id) }
            for id in ids where self.lastAction[id] == .trash {
                self.lastAction[id] = nil
            }
        }
        if restored {
            mutate(forget)
        } else {
            forget()
            counters = computeCounters()
            assertConsistent()
        }
        serverRevision += 1
        return removedCount
    }

    // MARK: Local bookkeeping

    private func record(for asset: ImmichAsset, kind: CullActionKind,
                        targetAlbumID: String? = nil) -> CullActionRecord {
        // Snapshotted before applyState, which is what sets isChecked.
        CullActionRecord(asset: asset, kind: kind, wasChecked: state(for: asset).isChecked,
                         priorAction: lastAction[asset.id], targetAlbumID: targetAlbumID)
    }

    /// The local half of an action. Does not touch the queue.
    private func applyLocal(_ record: CullActionRecord) {
        let id = record.asset.id
        reviewedIDs.insert(id)
        lastAction[id] = record.kind
        if record.kind == .trash {
            trashedAssets.append(record.asset)
        }
        applyState(record)
        undoStack.append(record)
    }

    /// Exact inverse of `applyLocal`, minus the undo stack (the caller has
    /// already taken the record off it). Does not touch the queue.
    private func unapplyLocal(_ record: CullActionRecord) {
        let id = record.asset.id
        reviewedIDs.remove(id)
        lastAction[id] = record.priorAction
        if record.kind == .trash, let index = trashedAssets.lastIndex(where: { $0.id == id }) {
            trashedAssets.remove(at: index)
        }
        revertState(record)
    }

    /// Runs a state change, then moves the lifetime stats by exactly what it
    /// changed in the session counters, and checks the invariants.
    private func mutate(_ change: () -> Void) {
        let before = counters
        change()
        let after = computeCounters()
        counters = after
        stats?.apply(after - before)
        assertConsistent()
    }

    /// Applied optimistically, at swipe time rather than when the request
    /// lands, so the badge flips with the gesture.
    private func applyState(_ record: CullActionRecord) {
        let assetID = record.asset.id
        var state = assetStates[assetID] ?? AssetCullState()
        let affectsDestination = record.targetAlbumID == nil || record.targetAlbumID == destinationAlbumID
        if affectsDestination, record.kind == .saveToAlbum || record.kind == .removeFromAlbum {
            latestAlbumRecordID[assetID] = record.id
        }
        switch record.kind {
        case .trash: break
        case .skip: state.isChecked = true
        case .saveToAlbum:
            if affectsDestination { state.isInDestinationAlbum = true }
            state.isChecked = true
        case .removeFromAlbum:
            if affectsDestination { state.isInDestinationAlbum = false }
            state.isChecked = true
        case .favorite:
            state.isFavorite = true
            state.isChecked = true
        case .unfavorite:
            state.isFavorite = false
            state.isChecked = true
        }
        assetStates[assetID] = state
    }

    /// Mirror of `applyState` for `undo`. The checked flag follows `revert`'s
    /// asymmetry: undoing a removal leaves the asset marked checked, because
    /// the removal did not make it unreviewed.
    private func revertState(_ record: CullActionRecord) {
        let assetID = record.asset.id
        var state = assetStates[assetID] ?? AssetCullState()
        let affectsDestination = record.targetAlbumID == nil || record.targetAlbumID == destinationAlbumID
        if affectsDestination, record.kind == .saveToAlbum || record.kind == .removeFromAlbum {
            latestAlbumRecordID[assetID] = record.id
        }
        // Restored rather than cleared: the asset may have carried the tag
        // before the swipe, in which case the swipe didn't make it checked and
        // the undo shouldn't make it unchecked.
        switch record.kind {
        case .trash: break
        case .skip: state.isChecked = record.wasChecked
        case .saveToAlbum:
            if affectsDestination { state.isInDestinationAlbum = noOpAlbumRecordIDs.contains(record.id) }
            state.isChecked = record.wasChecked
        case .favorite:
            state.isFavorite = false
            state.isChecked = record.wasChecked
        case .removeFromAlbum:
            if affectsDestination { state.isInDestinationAlbum = !noOpAlbumRecordIDs.contains(record.id) }
        case .unfavorite: state.isFavorite = true
        }
        assetStates[assetID] = state
    }

    /// Puts an asset back at the end of the queue, if the filter admits it.
    private func requeue(_ asset: ImmichAsset) {
        guard !queue.contains(where: { $0.id == asset.id }) else { return }
        if mediaFilter.includes(asset.type) {
            queue.append(asset)
            phase = .active
        }
    }

    // MARK: Server work

    private func commit(_ kind: CullActionKind, targetAlbumID: String? = nil) {
        guard let asset = queue.first else { return }
        let record = record(for: asset, kind: kind, targetAlbumID: targetAlbumID)
        mutate {
            queue.removeFirst()
            applyLocal(record)
            // Whatever was suppressing undo, acting again gives it a target.
            undoSuppressed = false
            if queue.isEmpty {
                phase = .finished
            }
        }
        prefetchUpcoming()
        enqueue([asset.id]) {
            await self.perform(record)
        }
    }

    /// Runs `work` after any operation already queued for the same assets, then
    /// becomes the pending operation for all of them.
    ///
    /// `work` captures the session strongly on purpose. A weak capture let a
    /// chained operation — an undo waiting behind its trash — find the session
    /// already released when the deck closed, and silently not run: the asset
    /// stayed trashed on the server though the user had undone it. The cycle
    /// ends when the task finishes and removes itself.
    private func enqueue(_ assetIDs: [String], _ work: @escaping @MainActor () async -> Void) {
        let previous = assetIDs.compactMap { pendingOperations[$0]?.task }
        let token = UUID()
        let task = Task { @MainActor in
            for operation in previous { await operation.value }
            await work()
            for id in assetIDs where self.pendingOperations[id]?.token == token {
                self.pendingOperations[id] = nil
            }
        }
        for id in assetIDs {
            pendingOperations[id] = PendingOperation(token: token, task: task)
        }
    }

    private func waitForPendingWork() async {
        // Each finished task removes itself, so anything still listed after a
        // pass was enqueued during it.
        while !pendingOperations.isEmpty {
            for task in pendingOperations.values.map(\.task) {
                await task.value
            }
        }
    }

    private func perform(_ record: CullActionRecord) async {
        let asset = record.asset
        do {
            switch record.kind {
            case .trash:
                // Live Photo: the paired .mov goes to the trash with the still.
                try await shrinkingList(by: 1) {
                    try await client.trashAssets(ids: asset.idsIncludingLivePhotoPair)
                }
            case .skip:
                try await markChecked(asset)
            case .saveToAlbum:
                let albumID = record.targetAlbumID ?? destinationAlbumID
                var change = AlbumChange()
                try await shrinkingList(by: isListed(byAlbum: albumID) ? 1 : 0) {
                    change = try await client.addAssets(toAlbum: albumID, ids: [asset.id])
                }
                try change.throwIfNoneApplied()
                if change.changed.isEmpty { noteAlbumNoOp(record) }
            case .removeFromAlbum:
                let albumID = record.targetAlbumID ?? destinationAlbumID
                var change = AlbumChange()
                try await shrinkingList(by: isListed(byAlbum: albumID) ? 1 : 0) {
                    change = try await client.removeAssets(fromAlbum: albumID, ids: [asset.id])
                }
                try change.throwIfNoneApplied()
                if change.changed.isEmpty { noteAlbumNoOp(record) }
            case .favorite:
                try await client.setFavorite(ids: [asset.id], isFavorite: true)
            case .unfavorite:
                try await client.setFavorite(ids: [asset.id], isFavorite: false)
            }
        } catch {
            rollBack(record, after: error)
            serverRevision += 1
            return
        }

        // The action itself landed; the review tag is secondary to it.
        if record.kind != .trash && record.kind != .skip {
            do {
                try await markChecked(asset)
            } catch {
                if !record.wasChecked {
                    assetStates[asset.id]?.isChecked = false
                }
                errorMessage = String(localized: "Couldn't mark “\(asset.originalFileName)” as culled: \(error.localizedDescription)")
            }
        }
        serverRevision += 1
    }

    /// The server says the album already was the way this swipe wanted it, so
    /// the membership lookup at load missed it (it failed, or the album changed
    /// since). Corrects what this session believes the photo started as.
    private func noteAlbumNoOp(_ record: CullActionRecord) {
        noOpAlbumRecordIDs.insert(record.id)
        guard record.targetAlbumID == nil || record.targetAlbumID == destinationAlbumID else { return }
        let isMember = record.kind == .saveToAlbum
        let id = record.asset.id
        mutate {
            initialStates[id, default: AssetCullState()].isInDestinationAlbum = isMember
            // An undo before this answer arrived assumed the swipe had changed
            // the membership, and flipped it. Asked of the album state alone:
            // the photo may have been reviewed again since, by a favorite.
            if latestAlbumRecordID[id] == record.id {
                assetStates[id, default: AssetCullState()].isInDestinationAlbum = isMember
            }
        }
    }

    /// Takes back the local half of an action the server rejected, so nothing
    /// claims an effect that didn't happen — in particular, a failed trash must
    /// not be deleted from the photo library at the end of the run. The asset
    /// goes back to the end of the queue to be dealt with again.
    private func rollBack(_ record: CullActionRecord, after error: Error) {
        let id = record.asset.id
        failedRecordIDs.insert(record.id)
        var returnedToQueue = false
        mutate {
            if let index = undoStack.lastIndex(where: { $0.id == record.id }) {
                unapplyLocal(undoStack.remove(at: index))
                requeue(record.asset)
                returnedToQueue = true
            } else if record.kind == .trash, trashedAssets.contains(where: { $0.id == id }) {
                // Its record was stepped over by a back-step, but it still
                // counts as trashed here.
                unapplyLocal(record)
                requeue(record.asset)
                returnedToQueue = true
            } else if queue.contains(where: { $0.id == id }), lastAction[id] == record.kind {
                // Re-shown by a back-step with the failed action still applied.
                revertState(record)
                lastAction[id] = record.priorAction
            } else if reviewedIDs.contains(id) {
                // Back-stepped and re-acted upon before this earlier request failed:
                // only undo the state flag this failed action had toggled.
                if record.kind == .favorite || record.kind == .unfavorite ||
                   record.kind == .saveToAlbum || record.kind == .removeFromAlbum {
                    revertState(record)
                }
            }
            // Otherwise it was already undone: `failedRecordIDs` tells the
            // queued `revert` not to hit the server or re-apply it.
        }
        if returnedToQueue {
            errorMessage = String(localized: "Couldn't update “\(record.asset.originalFileName)”: \(error.localizedDescription) It's back in the queue.")
        } else {
            errorMessage = String(localized: "Couldn't update “\(record.asset.originalFileName)”: \(error.localizedDescription)")
        }
    }

    private func revert(_ record: CullActionRecord) async {
        // If the original action never landed on the server, there is nothing
        // to revert — and letting a failed restore re-apply a failed trash
        // would put an untrashed asset into `trashedAssets` for local deletion.
        if failedRecordIDs.remove(record.id) != nil {
            serverRevision += 1
            return
        }
        do {
            switch record.kind {
            case .trash:
                // Restore the paired Live Photo movie alongside the still.
                try await client.restoreAssets(ids: record.asset.idsIncludingLivePhotoPair)
            case .skip:
                try await unmarkCheckedIfNewlyChecked(record)
            case .saveToAlbum:
                if !noOpAlbumRecordIDs.contains(record.id) {
                    let albumID = record.targetAlbumID ?? destinationAlbumID
                    try await client.removeAssets(fromAlbum: albumID, ids: [record.asset.id]).throwIfNoneApplied()
                }
                try await unmarkCheckedIfNewlyChecked(record)
            case .favorite:
                try await client.setFavorite(ids: [record.asset.id], isFavorite: false)
                try await unmarkCheckedIfNewlyChecked(record)
            // Deliberately asymmetric with the two above: undoing a *removal*
            // restores membership but leaves the checked tag alone. The asset
            // was already reviewed before the toggle, so unmarking it here
            // would put it back in the queue on the next run.
            case .removeFromAlbum:
                if !noOpAlbumRecordIDs.contains(record.id) {
                    let albumID = record.targetAlbumID ?? destinationAlbumID
                    try await client.addAssets(toAlbum: albumID, ids: [record.asset.id]).throwIfNoneApplied()
                }
            case .unfavorite:
                try await client.setFavorite(ids: [record.asset.id], isFavorite: true)
            }
        } catch {
            reapplyAfterFailedUndo(record, error: error)
        }
        serverRevision += 1
    }

    /// An undo the server rejected leaves the action in effect, so the local
    /// state goes back to saying so — provided the asset hasn't been acted on
    /// again (still sitting in the queue, or temporarily hidden by a filter).
    private func reapplyAfterFailedUndo(_ record: CullActionRecord, error: Error) {
        let id = record.asset.id
        if let index = queue.firstIndex(where: { $0.id == id }) {
            mutate {
                queue.remove(at: index)
                applyLocal(record)
                if queue.isEmpty {
                    phase = .finished
                }
            }
        } else if !reviewedIDs.contains(id) && !droppedIDs.contains(id) {
            mutate {
                applyLocal(record)
            }
        }
        errorMessage = String(localized: "Couldn't undo “\(record.asset.originalFileName)”: \(error.localizedDescription)")
    }

    private func markChecked(_ asset: ImmichAsset) async throws {
        guard let checkedTag else { return }
        try await client.tagAssets(tagID: checkedTag.id, assetIDs: [asset.id])
    }

    /// An undo only takes back the tag *this* action wrote. When the asset was
    /// already tagged before the swipe — which "Offer checked photos again"
    /// makes possible — the tag isn't ours to remove, and stripping it would
    /// re-offer an asset the user culled in an earlier run.
    private func unmarkCheckedIfNewlyChecked(_ record: CullActionRecord) async throws {
        guard !record.wasChecked, let checkedTag else { return }
        try await client.untagAssets(tagID: checkedTag.id, assetIDs: [record.asset.id])
    }

    // MARK: Prefetching

    private func prefetchUpcoming() {
        for asset in queue.prefix(Self.prefetchDepth) {
            ImageLoader.shared.prefetch(url: client.thumbnailURL(assetID: asset.id), apiKey: client.apiKey)
        }
        if let prev = priorReviewedAsset {
            ImageLoader.shared.prefetch(url: client.thumbnailURL(assetID: prev.id), apiKey: client.apiKey)
        }
    }

    /// Debug-only cross-checks of the bookkeeping, run after every mutation.
    /// Each one is a way the queue, counters and server have drifted apart
    /// before; a failure here points at the mutation that broke it.
    private func assertConsistent() {
        #if DEBUG
        let queuedIDs = queue.map(\.id)
        assert(Set(queuedIDs).count == queuedIDs.count, "an asset is queued twice")
        assert(reviewedIDs.isDisjoint(with: queuedIDs), "a reviewed asset is still queued")
        assert(Set(trashedAssets.map(\.id)).count == trashedAssets.count, "an asset is counted as trashed twice")
        assert(trashedAssets.allSatisfy { reviewedIDs.contains($0.id) }, "a trashed asset isn't reviewed")
        assert(undoStack.allSatisfy { reviewedIDs.contains($0.asset.id) }, "an undo record's asset isn't reviewed")
        assert(Set(undoStack.map(\.asset.id)).count == undoStack.count, "an asset has two undo records")
        #endif
    }
}
