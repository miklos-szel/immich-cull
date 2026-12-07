import Foundation
import Observation

/// Finds groups of photos to choose between and holds the user's keep/trash
/// marks for each. Scanning for similar shots fetches only metadata for the
/// whole scope; Vision then runs on the thumbnails of photos that fall in a
/// burst, which is usually a small fraction of the library.
///
/// Deciding a group only *marks* its rejects (`mark`); nothing reaches the
/// server or the Photos library until `commitMarked` sends them all at once.
/// Deleting from Photos asks the user to confirm every time it runs, so one
/// deletion per group meant one confirmation per group.
///
/// The photos a decision keeps are tagged culled right away (and untagged by
/// `undoMark`), and a group whose photos are all culled isn't offered again —
/// so a decided group doesn't come back on the next scan, the deck skips its
/// keepers too, and "Offer already-culled photos" brings both back.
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
    /// Bumped to rescan with unchanged settings.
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

    private struct MarkBatch {
        let groups: [(group: SimilarGroup, index: Int, keep: Set<String>)]
        let assets: [ImmichAsset]
        let generation: Int
        /// Keepers this batch tagged culled (not ones that already were).
        let tagged: [String]
    }

    /// The tag written to kept photos; set by each scan.
    private var markTag: ImmichTag?
    /// Photos carrying a culled tag, including ones tagged here.
    private(set) var culledIDs: Set<String> = []
    private var offerCulled = false
    /// Tag writes and removals, run one after another so an undo's untag can't
    /// overtake the tag it reverses.
    private var tagging: Task<Void, Never>?
    /// A tag write that failed, for the view to show.
    var errorMessage: String?

    var canUndoMark: Bool { !markHistory.isEmpty }

    init(client: ImmichClient) {
        self.client = client
    }

    // MARK: Scanning

    func scanSimilarShots(in selection: AlbumSelection, maxGap: TimeInterval,
                          strictness: SimilarityStrictness, tags: CullTagSettings) async {
        phase = .loading
        lastScanKey = nil
        albumNames = [:]
        albumIDs = [:]
        inFlightAlbumIDs = []
        publish([])
        do {
            try await loadCulled(tags)
            let photos = try await client.fetchAssets(
                albumIDs: selection.albumIDs, tagIDs: nil, order: "desc", limit: Self.maxAssets,
                type: "IMAGE", isNotInAlbum: selection.isNotInAlbum ? true : nil,
                visibility: "timeline", withExif: true
            ) { $0.type == .image && !($0.isTrashed ?? false) }
            try Task.checkCancellation()
            scannedCount = photos.count

            let bursts = SimilarPhotoGrouper.bursts(photos, maxGap: maxGap)
            let analyses = try await analyze(bursts.flatMap { $0 })
            try Task.checkCancellation()
            let scores = analyses.compactMapValues(\.score)

            var result: [SimilarGroup] = []
            for burst in bursts {
                let parts = SimilarPhotoGrouper.split(burst, threshold: strictness.threshold) { a, b in
                    guard let first = analyses[a.id], let second = analyses[b.id] else { return nil }
                    return first.distance(to: second)
                }
                for members in parts {
                    result.append(SimilarGroup(
                        id: members.map(\.id).joined(separator: ","), assets: members,
                        suggestedKeepIDs: SimilarPhotoGrouper.suggestedKeepers(in: members, scores: scores)))
                }
            }
            let keyed = result.map { (group: $0, takenAt: $0.takenAt ?? .distantPast) }
            let sorted = keyed.sorted { $0.takenAt > $1.takenAt }.map(\.group)
            guard !Task.isCancelled else { return }
            publish(sorted)
            phase = .ready
        } catch is CancellationError {
            // A newer scan replaced this one; it owns the phase now.
        } catch {
            if Task.isCancelled { return }
            phase = .failed(error.localizedDescription)
        }
    }

    func loadDuplicates(tags: CullTagSettings) async {
        phase = .loading
        lastScanKey = nil
        albumNames = [:]
        albumIDs = [:]
        inFlightAlbumIDs = []
        publish([])
        do {
            try await loadCulled(tags)
            let duplicates = try await client.duplicates()
            try Task.checkCancellation()
            scannedCount = 0
            publish(duplicates.map(SimilarGroup.init(duplicate:)).filter { $0.assets.count > 1 })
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

    /// Which photos already count as culled, and the tag to write to keepers.
    private func loadCulled(_ tags: CullTagSettings) async throws {
        await tagging?.value   // a rescan must see the tags just written
        offerCulled = tags.offerCulled
        let tag = try await client.upsertTag(value: tags.markTagName)
        markTag = tag
        culledIDs = try await AssetStateSeeder.checkedIDs(client: client, tagValues: tags.checkedTagNames,
                                                          alsoTagID: tag.id)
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
    /// that are entirely culled, i.e. already decided, unless the user asked
    /// for culled photos to be offered.
    private func publish(_ result: [SimilarGroup]) {
        let markedIDs = Set(marked.map(\.id))
        let cleaned = result.compactMap { group -> SimilarGroup? in
            let remaining = group.assets.filter { !markedIDs.contains($0.id) }
            guard remaining.count > 1 else { return nil }
            if !offerCulled, remaining.allSatisfy({ culledIDs.contains($0.id) }) { return nil }
            if remaining.count == group.assets.count { return group }
            let remainingIDs = Set(remaining.map(\.id))
            let validSuggested = group.suggestedKeepIDs.intersection(remainingIDs)
            let suggested = validSuggested.isEmpty ? [remaining[0].id] : validSuggested
            return SimilarGroup(id: group.id, assets: remaining, suggestedKeepIDs: suggested)
        }
        listGeneration += 1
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
    /// deletion, and all of them become culled.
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

        // Everything the decision kept is culled from now on.
        let rejectIDs = Set(newlyMarked.map(\.id))
        var seenKeepers: Set<String> = []
        let keepers = entries.flatMap { $0.group.assets.map(\.id) }.filter {
            !rejectIDs.contains($0) && seenKeepers.insert($0).inserted
        }
        let newlyTagged = keepers.filter { !culledIDs.contains($0) }
        culledIDs.formUnion(newlyTagged)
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
        // Only the tags this batch wrote: a keeper culled before stays culled.
        culledIDs.subtract(batch.tagged)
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
        guard !ids.isEmpty, let tag = markTag else { return }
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
                    culledIDs.subtract(ids)
                    errorMessage = String(localized: "Couldn't mark the kept photos as culled: \(error.localizedDescription)")
                } else {
                    culledIDs.formUnion(ids)
                    errorMessage = String(localized: "Couldn't remove the culled tag from the kept photos: \(error.localizedDescription)")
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
        markHistory.removeAll()
        return toSend
    }
}
