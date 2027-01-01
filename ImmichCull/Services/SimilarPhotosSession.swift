import Foundation
import Observation

/// Finds groups of photos to choose between and holds the user's keep/trash
/// marks for each. Scanning for similar shots fetches only metadata for the
/// whole scope; Vision then runs on thumbnails of photos that fall in a burst,
/// skipping bursts that have already been reviewed unless `offerReviewed` is on.
///
/// Deciding a group only *marks* its rejects (`mark`); nothing reaches the
/// server or the Photos library until `commitMarked` sends them all at once.
///
/// Kept photos are tagged with the tool's dedicated review tag (default
/// `similar-reviewed`) via a serial `tagging` chain so `undoMark`'s untag can't
/// overtake it. A group whose remaining photos are all reviewed isn't offered
/// again unless the user enables *Offer Already-Reviewed* in the toolbar.
@MainActor
@Observable
final class SimilarPhotosSession {
    enum Phase: Equatable {
        case idle
        case loading
        case analyzing(done: Int, total: Int)
        case ready
        case failed(String)
    }

    private static let maxAssets = 5000
    /// Thumbnails fetched and analysed at once.
    private static let concurrency = 4

    private let client: ImmichClient

    private(set) var phase: Phase = .idle
    private(set) var groups: [SimilarGroup] = []
    /// How many photos the last scan looked at (0 for duplicates).
    private(set) var scannedCount = 0
    /// How many groups were hidden because every remaining photo was already reviewed.
    private(set) var hiddenReviewedGroupCount = 0
    /// Per group ID, the photos currently marked to keep.
    private(set) var keepIDs: [String: Set<String>] = [:]
    /// Per asset ID, the names of the albums it's in, once looked up. Absent
    /// means not known (yet, or the lookup failed) — not "in no album".
    private(set) var albumNames: [String: [String]] = [:]
    /// Same lookup by album ID, for comparing copies (two albums can share a name).
    private(set) var albumIDs: [String: Set<String>] = [:]
    /// True while duplicates' album memberships are being looked up, which
    /// deciding what counts as an exact duplicate needs.
    private(set) var isCheckingAlbums = false

    // Scan settings. Kept on the session (owned by the main window) rather
    // than the view, so leaving the tool and coming back neither resets them
    // nor rescans.
    var scope: AlbumSelection = .entireLibrary
    var maxGap: TimeInterval = 5
    var strictness: SimilarityStrictness = .normal
    var sortOrder: CullOrder
    /// Bumped to force a full rescan with unchanged settings.
    var scanGeneration = 0
    /// The settings the current results were found with.
    var lastScanKey: String?

    /// Photos marked for deletion and not yet sent anywhere.
    private(set) var marked: [ImmichAsset] = []
    /// True while `commitMarked` is sending the batch to Immich.
    private(set) var isCommitting = false
    /// Asset IDs currently being looked up in `loadAlbums`, for deduplication.
    private var inFlightAlbumIDs: Set<String> = []
    /// What each `mark` took out of the list, newest last, for undo.
    private var markHistory: [MarkBatch] = []
    /// Bumped by every new result list; a batch from an older list can still
    /// be unmarked, but its groups aren't put back into a list they're not from.
    private var listGeneration = 0

    // In-memory burst & Vision analysis cache so changing `strictness` or
    // toggling `offerReviewed` re-clusters instantaneously without redownloading.
    private var burstCacheKey: String?
    private var cachedFetchOrder: CullOrder?
    private var lastScanHitCap = false
    private var cachedBursts: [[ImmichAsset]] = []
    private var analysisCache: [String: ImageAnalysis] = [:]
    /// Raw duplicate groups from the last server fetch, for instant offerReviewed toggle.
    private var rawDuplicates: [SimilarGroup]?

    /// True when changing `sortOrder` needs a fresh server fetch because the
    /// last Similar Shots scan hit `maxAssets` and fetched from the opposite end.
    var needsRescanForSortOrder: Bool {
        lastScanHitCap && cachedFetchOrder != nil && cachedFetchOrder != sortOrder
    }

    private struct MarkBatch {
        let groups: [(group: SimilarGroup, index: Int, keep: Set<String>)]
        let assets: [ImmichAsset]
        let generation: Int
        /// Keepers this batch tagged as reviewed (not ones that already were).
        let tagged: [String]
    }

    /// The tag written to kept photos; set by each scan.
    private var reviewTag: ImmichTag?
    /// Photos carrying the tool's review tag, including ones tagged here.
    private(set) var reviewedIDs: Set<String> = []
    private var offerReviewed = false
    /// Tag writes and removals, run one after another so an undo's untag can't
    /// overtake the tag it reverses.
    private var tagging: Task<Void, Never>?
    /// A tag write that failed, for the view to show.
    var errorMessage: String?

    var canUndoMark: Bool { !markHistory.isEmpty }

    init(client: ImmichClient, initialSortOrder: CullOrder = .newestFirst) {
        self.client = client
        self.sortOrder = initialSortOrder
    }

    // MARK: Scanning

    /// Invalidates cached bursts & Vision analyses so the next scan fetches fresh data.
    func invalidateCache() {
        burstCacheKey = nil
        cachedFetchOrder = nil
        lastScanHitCap = false
        cachedBursts = []
        analysisCache = [:]
        rawDuplicates = nil
    }

    /// Whether cached bursts + Vision analyses already cover `(scope, maxGap)`
    /// and the current review tag for a strictness-only re-cluster without
    /// hitting the server.
    func canReclusterLocally(scope: AlbumSelection, maxGap: TimeInterval, tags: ToolReviewTagSettings) -> Bool {
        let key = "\(scope.id)|\(maxGap)"
        guard burstCacheKey == key, !cachedBursts.isEmpty, !needsRescanForSortOrder else { return false }
        let wantedTag = tags.reviewTagName.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTag = wantedTag.isEmpty ? "similar-reviewed" : wantedTag
        guard reviewTag?.value == effectiveTag else { return false }
        if tags.offerReviewed {
            // Only instant if every burst photo was already analysed.
            let needed = cachedBursts.flatMap { $0 }.map(\.id)
            return needed.allSatisfy { analysisCache[$0] != nil }
        }
        return true
    }

    func scanSimilarShots(in selection: AlbumSelection, maxGap: TimeInterval,
                          strictness: SimilarityStrictness, tags: ToolReviewTagSettings,
                          forceRefresh: Bool = false) async {
        if forceRefresh { invalidateCache() }
        let cacheKey = "\(selection.id)|\(maxGap)"
        let reuseBursts = (burstCacheKey == cacheKey && !cachedBursts.isEmpty && !needsRescanForSortOrder)

        if !reuseBursts {
            phase = .loading
            lastScanKey = nil
            albumNames = [:]
            albumIDs = [:]
            inFlightAlbumIDs = []
            publish([])
        }

        do {
            try await loadReviewed(tags)

            let bursts: [[ImmichAsset]]
            if reuseBursts {
                bursts = cachedBursts
            } else {
                let fetchOrder = sortOrder
                let photos = try await client.fetchAssets(
                    albumIDs: selection.albumIDs, tagIDs: nil, order: fetchOrder.apiValue, limit: Self.maxAssets,
                    type: "IMAGE", isNotInAlbum: selection.isNotInAlbum ? true : nil,
                    visibility: "timeline", withExif: true
                ) { $0.type == .image && !($0.isTrashed ?? false) }
                try Task.checkCancellation()
                scannedCount = photos.count
                lastScanHitCap = photos.count >= Self.maxAssets
                cachedFetchOrder = fetchOrder
                bursts = SimilarPhotoGrouper.bursts(photos, maxGap: maxGap)
                cachedBursts = bursts
                burstCacheKey = cacheKey
                analysisCache = [:]
            }

            // Pre-skip bursts that are already completely reviewed/marked when
            // `offerReviewed` is off, avoiding wasted thumbnail downloads & Vision work.
            let markedIDs = Set(marked.map(\.id))
            let burstsToAnalyze = bursts.filter { burst in
                let remaining = burst.filter { !markedIDs.contains($0.id) }
                guard remaining.count > 1 else { return false }
                if !offerReviewed && remaining.allSatisfy({ reviewedIDs.contains($0.id) }) {
                    return false
                }
                return true
            }

            let missing = burstsToAnalyze.flatMap { $0 }.filter { analysisCache[$0.id] == nil }
            if !missing.isEmpty {
                let fresh = try await analyze(missing)
                try Task.checkCancellation()
                for (id, analysis) in fresh { analysisCache[id] = analysis }
            }

            buildAndPublishGroups(from: bursts, strictness: strictness)
            phase = .ready
        } catch is CancellationError {
            // A newer scan replaced this one; it owns the phase now.
        } catch {
            if Task.isCancelled { return }
            phase = .failed(error.localizedDescription)
        }
    }

    /// Re-clusters already-analysed bursts for a new strictness or `offerReviewed`
    /// setting without re-fetching metadata or re-running Vision.
    func reclusterLocally(strictness: SimilarityStrictness, offerReviewed: Bool) {
        self.offerReviewed = offerReviewed
        guard !cachedBursts.isEmpty else { return }
        buildAndPublishGroups(from: cachedBursts, strictness: strictness)
        phase = .ready
    }

    private func buildAndPublishGroups(from bursts: [[ImmichAsset]], strictness: SimilarityStrictness) {
        let qualities = analysisCache.mapValues(\.quality)
        var result: [SimilarGroup] = []
        var preSkippedReviewed = 0
        let markedIDs = Set(marked.map(\.id))

        for burst in bursts {
            let remaining = burst.filter { !markedIDs.contains($0.id) }
            guard remaining.count > 1 else { continue }
            if !offerReviewed && remaining.allSatisfy({ reviewedIDs.contains($0.id) }) {
                preSkippedReviewed += 1
                continue
            }
            let parts = SimilarPhotoGrouper.cluster(burst, threshold: strictness.threshold) { a, b in
                guard let first = analysisCache[a.id], let second = analysisCache[b.id] else { return nil }
                return first.distance(to: second)
            }
            for members in parts {
                result.append(SimilarGroup(
                    id: members.map(\.id).joined(separator: ","), assets: members,
                    suggestedKeepIDs: SimilarPhotoGrouper.suggestedKeepers(in: members, qualities: qualities)))
            }
        }
        publish(sortGroups(result), extraHiddenCount: preSkippedReviewed)
    }

    /// Re-sorts the currently displayed groups in place by `sortOrder` without
    /// hitting the server or losing any keep/trash selections.
    func resortGroups() {
        groups = sortGroups(groups)
    }

    private func sortGroups(_ list: [SimilarGroup]) -> [SimilarGroup] {
        let newestFirst = (sortOrder == .newestFirst)
        return list
            .map { (group: $0, takenAt: $0.takenAt) }
            .sorted { left, right in
                switch (left.takenAt, right.takenAt) {
                case let (l?, r?):
                    if l == r { return left.group.id < right.group.id }
                    return newestFirst ? l > r : l < r
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return left.group.id < right.group.id
                }
            }
            .map(\.group)
    }

    func loadDuplicates(tags: ToolReviewTagSettings) async {
        phase = .loading
        lastScanKey = nil
        albumNames = [:]
        albumIDs = [:]
        inFlightAlbumIDs = []
        publish([])
        do {
            try await loadReviewed(tags)
            let duplicates = try await client.duplicates()
            try Task.checkCancellation()
            scannedCount = 0
            lastScanHitCap = false
            cachedFetchOrder = nil
            let parsed = sortGroups(duplicates.map(SimilarGroup.init(duplicate:)).filter { $0.assets.count > 1 })
            rawDuplicates = parsed
            publish(parsed)
            let generation = listGeneration
            phase = .ready
            // Exact-duplicate cleanup compares album membership, so every copy
            // needs its albums; the list is usable while this runs.
            isCheckingAlbums = true
            await loadAlbums(for: groups.flatMap(\.assets))
            if listGeneration == generation {
                isCheckingAlbums = false
            }
        } catch is CancellationError {
            // A newer scan replaced this one.
        } catch {
            if Task.isCancelled { return }
            phase = .failed(error.localizedDescription)
        }
    }

    /// Which photos already count as reviewed for this tool, and the tag to write to keepers.
    private func loadReviewed(_ tags: ToolReviewTagSettings) async throws {
        await tagging?.value   // a rescan must see the tags just written
        offerReviewed = tags.offerReviewed
        let name = tags.reviewTagName.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = name.isEmpty ? "similar-reviewed" : name
        let tag = try await client.upsertTag(value: effective)
        reviewTag = tag
        reviewedIDs = try await client.assetIDs(withAnyTagID: [tag.id])
    }

    /// Vision on each photo's thumbnail, a few at a time.
    private func analyze(_ assets: [ImmichAsset]) async throws -> [String: ImageAnalysis] {
        phase = .analyzing(done: 0, total: assets.count)
        let client = self.client
        var results: [String: ImageAnalysis] = [:]
        try await withThrowingTaskGroup(of: (String, ImageAnalysis).self) { group in
            var next = 0
            func enqueue(_ asset: ImmichAsset) {
                group.addTask {
                    try Task.checkCancellation()
                    return (asset.id, await SimilarityAnalyzer.analyze(asset, client: client))
                }
            }
            while next < min(Self.concurrency, assets.count) {
                enqueue(assets[next])
                next += 1
            }
            while let (id, analysis) = try await group.next() {
                results[id] = analysis
                phase = .analyzing(done: results.count, total: assets.count)
                if next < assets.count {
                    enqueue(assets[next])
                    next += 1
                }
            }
        }
        return results
    }

    /// Installs a new result list, minus photos already marked — they're
    /// still on the server, so a rescan finds them again — and minus groups
    /// that are entirely reviewed, i.e. already decided, unless the user enabled
    /// *Offer Already-Reviewed*.
    private func publish(_ result: [SimilarGroup], extraHiddenCount: Int = 0) {
        let markedIDs = Set(marked.map(\.id))
        var hidden = extraHiddenCount
        let cleaned = result.compactMap { group -> SimilarGroup? in
            let remaining = group.assets.filter { !markedIDs.contains($0.id) }
            guard remaining.count > 1 else { return nil }
            if !offerReviewed, remaining.allSatisfy({ reviewedIDs.contains($0.id) }) {
                hidden += 1
                return nil
            }
            if remaining.count == group.assets.count { return group }
            let remainingIDs = Set(remaining.map(\.id))
            let validSuggested = group.suggestedKeepIDs.intersection(remainingIDs)
            let suggested = validSuggested.isEmpty ? [remaining[0].id] : validSuggested
            return SimilarGroup(id: group.id, assets: remaining, suggestedKeepIDs: suggested)
        }
        listGeneration += 1
        hiddenReviewedGroupCount = hidden
        groups = cleaned
        keepIDs = Dictionary(uniqueKeysWithValues: cleaned.map { ($0.id, $0.suggestedKeepIDs) })
    }

    /// Looks up which albums each photo in `group` is in, all at once. Only
    /// for groups being looked at: it's one request per photo.
    func loadAlbums(for group: SimilarGroup) async {
        await loadAlbums(for: group.assets)
    }

    /// One request per photo, a few at a time; already-known and in-flight
    /// photos are skipped, and observable state is updated in batches to avoid
    /// invalidating the whole UI on every single response.
    func loadAlbums(for assets: [ImmichAsset]) async {
        let client = self.client
        let generation = listGeneration
        let missing = Array(Set(assets.map(\.id).filter { albumNames[$0] == nil && !inFlightAlbumIDs.contains($0) }))
        guard !missing.isEmpty else { return }
        inFlightAlbumIDs.formUnion(missing)
        defer { inFlightAlbumIDs.subtract(missing) }

        var pendingNames: [String: [String]] = [:]
        var pendingIDs: [String: Set<String>] = [:]
        func flush() {
            guard !pendingNames.isEmpty, listGeneration == generation else {
                pendingNames.removeAll(keepingCapacity: true)
                pendingIDs.removeAll(keepingCapacity: true)
                return
            }
            for (id, names) in pendingNames { albumNames[id] = names }
            for (id, ids) in pendingIDs { albumIDs[id] = ids }
            pendingNames.removeAll(keepingCapacity: true)
            pendingIDs.removeAll(keepingCapacity: true)
        }

        await withTaskGroup(of: (String, [ImmichAlbum]?).self) { tasks in
            var next = 0
            func enqueue(_ id: String) {
                tasks.addTask { (id, try? await client.albums(containing: id)) }
            }
            while next < min(8, missing.count) {
                enqueue(missing[next])
                next += 1
            }
            for await (id, albums) in tasks {
                if let albums {
                    pendingNames[id] = albums.map(\.displayName)
                        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                    pendingIDs[id] = Set(albums.map(\.id))
                    if pendingNames.count >= 16 { flush() }
                }
                if next < missing.count, !Task.isCancelled {
                    enqueue(missing[next])
                    next += 1
                }
            }
        }
        flush()
    }

    // MARK: Exact duplicates

    /// Copies that are interchangeable: every one has the same file size and
    /// sits in exactly the same albums, so trashing all but one loses nothing
    /// the user organised. Unknown sizes or albums never qualify.
    func isExactDuplicate(_ group: SimilarGroup) -> Bool {
        guard group.assets.count > 1 else { return false }
        let sizes = group.assets.map { $0.exifInfo?.fileSizeInByte }
        guard let size = sizes.first ?? nil, sizes.allSatisfy({ $0 == size }) else { return false }
        let albumSets = group.assets.map { albumIDs[$0.id] }
        guard let albums = albumSets.first ?? nil else { return false }
        return albumSets.allSatisfy { $0 == albums }
    }

    var exactDuplicateGroups: [SimilarGroup] { groups.filter(isExactDuplicate) }

    /// The one copy an exact-duplicate cleanup keeps: Immich's suggestion
    /// (first in the group's order), else the first copy.
    func exactKeeper(in group: SimilarGroup) -> ImmichAsset {
        group.assets.first { group.suggestedKeepIDs.contains($0.id) } ?? group.assets[0]
    }

    /// Marks every copy but one in all exact-duplicate groups, as one undoable
    /// step. Like `mark`, nothing is sent until `commitMarked`.
    @discardableResult
    func markExactDuplicates() -> [ImmichAsset] {
        mark(exactDuplicateGroups) { group in
            let keeper = exactKeeper(in: group).id
            return group.assets.filter { $0.id != keeper }
        }
    }

    // MARK: Choosing

    func isKept(_ asset: ImmichAsset, in group: SimilarGroup) -> Bool {
        keepIDs[group.id]?.contains(asset.id) ?? true
    }

    func toggleKeep(_ asset: ImmichAsset, in group: SimilarGroup) {
        var kept = keepIDs[group.id] ?? []
        if kept.contains(asset.id) { kept.remove(asset.id) } else { kept.insert(asset.id) }
        keepIDs[group.id] = kept
    }

    func setKept(_ kept: Bool, _ asset: ImmichAsset, in group: SimilarGroup) {
        var keep = keepIDs[group.id] ?? []
        if kept { keep.insert(asset.id) } else { keep.remove(asset.id) }
        keepIDs[group.id] = keep
    }

    func keepOnly(_ asset: ImmichAsset, in group: SimilarGroup) {
        keepIDs[group.id] = [asset.id]
    }

    func toTrash(in group: SimilarGroup) -> [ImmichAsset] {
        group.assets.filter { !isKept($0, in: group) }
    }

    /// Decides a group: its unkept photos join `marked` and the group leaves
    /// the list. Nothing is sent. Returns what was marked.
    @discardableResult
    func mark(_ group: SimilarGroup) -> [ImmichAsset] {
        mark([group]) { toTrash(in: $0) }
    }

    /// Decides a group by keeping every photo in it: nothing is marked for
    /// deletion, and all of them are tagged as reviewed.
    func keepAll(of group: SimilarGroup) {
        keepIDs[group.id] = Set(group.assets.map(\.id))
        mark(group)
    }

    private func mark(_ decided: [SimilarGroup], rejects: (SimilarGroup) -> [ImmichAsset]) -> [ImmichAsset] {
        guard !isCommitting else { return [] }
        var entries: [(group: SimilarGroup, index: Int, keep: Set<String>)] = []
        var newlyMarked: [ImmichAsset] = []
        var seenMarked = Set(marked.map(\.id))
        for group in decided {
            guard let index = groups.firstIndex(where: { $0.id == group.id }) else { continue }
            entries.append((group, index, keepIDs[group.id] ?? group.suggestedKeepIDs))
            for asset in rejects(group) where seenMarked.insert(asset.id).inserted {
                newlyMarked.append(asset)
            }
        }
        guard !entries.isEmpty else { return [] }
        let ids = Set(entries.map(\.group.id))
        groups.removeAll { ids.contains($0.id) }
        for id in ids { keepIDs[id] = nil }
        marked += newlyMarked

        // Everything the decision kept is marked reviewed so it won't reappear
        // in future scans (even when keeping multiple photos) unless enabled.
        let rejectIDs = Set(newlyMarked.map(\.id))
        var seenKeepers: Set<String> = []
        let keepers = entries.flatMap { $0.group.assets.map(\.id) }.filter {
            !rejectIDs.contains($0) && seenKeepers.insert($0).inserted
        }
        let newlyTagged = keepers.filter { !reviewedIDs.contains($0) }
        reviewedIDs.formUnion(newlyTagged)
        enqueueTagging(newlyTagged, add: true)

        markHistory.append(MarkBatch(groups: entries, assets: newlyMarked, generation: listGeneration,
                                     tagged: newlyTagged))
        return newlyMarked
    }

    /// Takes back the latest `mark`: its photos are unmarked and, if the list
    /// hasn't been rescanned since, its groups return where they were. Returns
    /// the first restored group's ID so the UI can jump back to it.
    @discardableResult
    func undoMark() -> String? {
        guard !isCommitting, let batch = markHistory.popLast() else { return nil }
        let ids = Set(batch.assets.map(\.id))
        marked.removeAll { ids.contains($0.id) }
        // Only the tags this batch wrote: a keeper reviewed before stays reviewed.
        reviewedIDs.subtract(batch.tagged)
        enqueueTagging(batch.tagged, add: false)
        guard batch.generation == listGeneration else { return nil }
        let sortedEntries = batch.groups.sorted(by: { $0.index < $1.index })
        for entry in sortedEntries {
            groups.insert(entry.group, at: min(entry.index, groups.count))
            keepIDs[entry.group.id] = entry.keep
        }
        return sortedEntries.first?.group.id
    }

    /// Removes one individual photo from the pending deletion queue (from the
    /// review popover), leaving the rest marked.
    func unmark(_ asset: ImmichAsset) {
        guard !isCommitting else { return }
        marked.removeAll { $0.id == asset.id }
    }

    private func enqueueTagging(_ ids: [String], add: Bool) {
        guard !ids.isEmpty, let tag = reviewTag else { return }
        let previous = tagging
        let client = self.client
        tagging = Task {
            await previous?.value
            do {
                if add {
                    try await client.tagAssets(tagID: tag.id, assetIDs: ids)
                } else {
                    try await client.untagAssets(tagID: tag.id, assetIDs: ids)
                }
            } catch {
                if add {
                    reviewedIDs.subtract(ids)
                    errorMessage = String(localized: "Couldn't mark the kept photos as reviewed: \(error.localizedDescription)")
                } else {
                    reviewedIDs.formUnion(ids)
                    errorMessage = String(localized: "Couldn't remove the review tag from the kept photos: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Waits for queued tag writes; tests use it to read the server after.
    func waitForTagging() async {
        await tagging?.value
    }

    /// Sends every marked photo to the Immich trash in one request (Live Photo
    /// movies with them) and returns them, so the caller can remove the local
    /// copies in one batch too. On failure nothing changes and the marks stay.
    func commitMarked() async throws -> [ImmichAsset] {
        guard !isCommitting else { return [] }
        let toSend = marked
        guard !toSend.isEmpty else { return [] }
        isCommitting = true
        defer { isCommitting = false }
        try await client.trashAssets(ids: toSend.idsIncludingLivePhotoPairs)
        let sent = Set(toSend.map(\.id))
        marked.removeAll { sent.contains($0.id) }
        // A strictness change regroups these without asking the server, and
        // would offer the trashed photos again.
        cachedBursts = cachedBursts
            .map { $0.filter { !sent.contains($0.id) } }
            .filter { $0.count > 1 }
        rawDuplicates = nil
        markHistory.removeAll()
        return toSend
    }
}
