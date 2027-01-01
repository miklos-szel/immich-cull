import Foundation
import Observation

/// Finds receipt, bill, and invoice photos via Immich smart search and drives
/// a Sort / Cull (Mark → Batch Delete All) / Keep-Reviewed / Move-to-Album workflow.
@MainActor
@Observable
final class BillsSession {
    enum Phase: Equatable {
        case idle
        case loading
        case ready
        case failed(String)
    }

    static let smartSearchQuery = "a photo of a paper receipt, bill or invoice"
    private static let maxAssets = 200

    private let client: ImmichClient

    private(set) var phase: Phase = .idle
    private(set) var scannedCount = 0
    private(set) var skippedReviewedCount = 0
    private(set) var candidates: [ImmichAsset] = []

    // Tool settings — retained across sidebar switches.
    var sortOrder: BillsSortOrder
    var scanGeneration = 0
    var lastScanKey: String?

    /// Pending deletions not yet sent to Immich / Photos.
    private(set) var marked: [ImmichAsset] = []
    private(set) var isCommitting = false
    private(set) var reviewedIDs: Set<String> = []
    private(set) var filedIDs: Set<String> = []
    var errorMessage: String?

    private var reviewTag: ImmichTag?
    private var offerReviewed = false
    private var tagging: Task<Void, Never>?
    private var albumOps: Task<Void, Never>?

    /// Raw smart-search results in relevance order for instant re-sorting.
    private var scannedItems: [ImmichAsset] = []
    private var scanCacheKey: String?

    private enum BatchKind {
        case deleted([ImmichAsset])
        case reviewed(assetIDs: [String], newlyTagged: [String])
        /// `added` excludes photos the album already held: undo must leave those in it.
        case movedToAlbum(assetIDs: [String], added: [String], albumID: String, newlyTagged: [String])
    }

    private struct ActionBatch {
        let kind: BatchKind
    }

    private var history: [ActionBatch] = []

    var canUndo: Bool { !history.isEmpty }

    init(client: ImmichClient, initialSortOrder: BillsSortOrder = .newestFirst) {
        self.client = client
        self.sortOrder = initialSortOrder
    }

    func invalidateCache() {
        scanCacheKey = nil
        scannedItems = []
    }

    func scan(tags: ToolReviewTagSettings, forceRefresh: Bool = false) async {
        if forceRefresh { invalidateCache() }

        let trimmed = tags.reviewTagName.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTag = trimmed.isEmpty ? "bills-reviewed" : trimmed
        let cacheKey = "\(effectiveTag)|\(tags.offerReviewed)"
        if scanCacheKey == cacheKey, !scannedItems.isEmpty, phase == .ready {
            offerReviewed = tags.offerReviewed
            rebuildCandidates()
            return
        }

        phase = .loading
        lastScanKey = nil
        candidates = []

        do {
            try await loadReviewed(tagName: effectiveTag, offerReviewed: tags.offerReviewed)
            let results = try await client.smartSearchAssets(query: Self.smartSearchQuery, limit: Self.maxAssets)
            try Task.checkCancellation()

            let images = results.filter { $0.type == .image && !($0.isTrashed ?? false) }
            scannedCount = images.count
            skippedReviewedCount = tags.offerReviewed
                ? 0
                : images.count(where: { reviewedIDs.contains($0.id) })
            scannedItems = images
            scanCacheKey = cacheKey
            rebuildCandidates()
            phase = .ready
        } catch is CancellationError {
            // Superseded by a newer scan.
        } catch {
            if Task.isCancelled { return }
            phase = .failed(error.localizedDescription)
        }
    }

    /// Instant re-filtering and re-sorting when sort order or state changes.
    func rebuildCandidates() {
        let markedIDs = Set(marked.map(\.id))
        let filtered = scannedItems.filter { asset in
            if markedIDs.contains(asset.id) { return false }
            if filedIDs.contains(asset.id) { return false }
            if !offerReviewed && reviewedIDs.contains(asset.id) { return false }
            return true
        }

        switch sortOrder {
        case .bestMatch:
            candidates = filtered
        case .newestFirst:
            candidates = filtered.sorted {
                Self.compareDates($0.takenAt, $1.takenAt, newestFirst: true)
            }
        case .oldestFirst:
            candidates = filtered.sorted {
                Self.compareDates($0.takenAt, $1.takenAt, newestFirst: false)
            }
        case .largestFirst:
            candidates = filtered.sorted {
                let lhs = $0.exifInfo?.fileSizeInByte ?? 0
                let rhs = $1.exifInfo?.fileSizeInByte ?? 0
                if lhs != rhs { return lhs > rhs }
                return Self.compareDates($0.takenAt, $1.takenAt, newestFirst: true)
            }
        }
    }

    private static func compareDates(_ lhs: Date?, _ rhs: Date?, newestFirst: Bool) -> Bool {
        switch (lhs, rhs) {
        case let (l?, r?): return newestFirst ? l > r : l < r
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): return false
        }
    }

    // MARK: Review & Move actions

    /// Marks `assets` for pending deletion (nothing sent until `commitMarked`).
    @discardableResult
    func markForDeletion(_ assets: [ImmichAsset]) -> [ImmichAsset] {
        guard !isCommitting else { return [] }
        var seen = Set(marked.map(\.id))
        let added = assets.filter { seen.insert($0.id).inserted }
        guard !added.isEmpty else { return [] }
        marked += added
        history.append(ActionBatch(kind: .deleted(added)))
        rebuildCandidates()
        return added
    }

    /// Marks `assets` as reviewed/kept: tags them with `bills-reviewed` so
    /// future scans skip them unless *Offer Already-Reviewed* is turned on.
    /// False when nothing was recorded.
    @discardableResult
    func markAsReviewed(_ assets: [ImmichAsset]) -> Bool {
        guard !isCommitting, !assets.isEmpty else { return false }
        let ids = assets.map(\.id)
        let newlyTagged = ids.filter { !reviewedIDs.contains($0) }
        reviewedIDs.formUnion(newlyTagged)
        enqueueTagging(newlyTagged, add: true)
        history.append(ActionBatch(kind: .reviewed(assetIDs: ids, newlyTagged: newlyTagged)))
        rebuildCandidates()
        return true
    }

    /// Files `assets` into `album` and removes them from the Bills & Invoices view,
    /// tagging them as reviewed so they stay filed on future scans.
    ///
    /// Photos the album refused stay in the list; the result names them. Throws
    /// when none could be filed.
    @discardableResult
    func moveToAlbum(_ assets: [ImmichAsset], album: ImmichAlbum) async throws -> AlbumChange {
        guard !isCommitting, !assets.isEmpty else { return AlbumChange() }
        let change = try await client.addAssets(toAlbum: album.id, ids: assets.map(\.id))
        try change.throwIfNoneApplied()
        let ids = assets.map(\.id).filter(change.applied.contains)
        filedIDs.formUnion(ids)
        let newlyTagged = ids.filter { !reviewedIDs.contains($0) }
        reviewedIDs.formUnion(newlyTagged)
        enqueueTagging(newlyTagged, add: true)
        history.append(ActionBatch(kind: .movedToAlbum(
            assetIDs: ids, added: ids.filter(change.changed.contains), albumID: album.id, newlyTagged: newlyTagged)))
        rebuildCandidates()
        return change
    }

    /// Reverses the most recent `markForDeletion`, `markAsReviewed`, or `moveToAlbum` batch.
    @discardableResult
    func undo() -> String? {
        guard !isCommitting, let batch = history.popLast() else { return nil }
        let focusID: String?
        switch batch.kind {
        case .deleted(let assets):
            let ids = Set(assets.map(\.id))
            marked.removeAll { ids.contains($0.id) }
            focusID = assets.first?.id
        case .reviewed(let assetIDs, let newlyTagged):
            reviewedIDs.subtract(newlyTagged)
            enqueueTagging(newlyTagged, add: false)
            focusID = assetIDs.first
        case .movedToAlbum(let assetIDs, let added, let albumID, let newlyTagged):
            filedIDs.subtract(assetIDs)
            reviewedIDs.subtract(newlyTagged)
            enqueueTagging(newlyTagged, add: false)
            enqueueRemoveFromAlbum(added, albumID: albumID)
            focusID = assetIDs.first
        }
        rebuildCandidates()
        return focusID
    }

    /// Drops the latest batch from the undo history, leaving it in effect.
    func forgetLastAction() {
        _ = history.popLast()
    }

    /// Removes one photo from the pending deletion popover and puts it back in the grid.
    func unmark(_ asset: ImmichAsset) {
        guard !isCommitting else { return }
        marked.removeAll { $0.id == asset.id }
        rebuildCandidates()
    }

    /// Sends every marked photo to the Immich trash in one request (including Live Photo pairs).
    func commitMarked() async throws -> [ImmichAsset] {
        guard !isCommitting else { return [] }
        let toSend = marked
        guard !toSend.isEmpty else { return [] }
        isCommitting = true
        defer { isCommitting = false }
        try await client.trashAssets(ids: toSend.idsIncludingLivePhotoPairs)
        let sent = Set(toSend.map(\.id))
        marked.removeAll { sent.contains($0.id) }
        scannedItems.removeAll { sent.contains($0.id) }
        history.removeAll()
        rebuildCandidates()
        return toSend
    }

    func waitForTagging() async {
        await tagging?.value
        await albumOps?.value
    }

    // MARK: Helpers

    private func loadReviewed(tagName: String, offerReviewed: Bool) async throws {
        await tagging?.value
        self.offerReviewed = offerReviewed
        let tag = try await client.upsertTag(value: tagName)
        reviewTag = tag
        reviewedIDs = try await client.assetIDs(withAnyTagID: [tag.id])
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
                    rebuildCandidates()
                    errorMessage = String(localized: "Couldn't mark bills as reviewed: \(error.localizedDescription)")
                } else {
                    reviewedIDs.formUnion(ids)
                    rebuildCandidates()
                    errorMessage = String(localized: "Couldn't remove review tag from bills: \(error.localizedDescription)")
                }
            }
        }
    }

    private func enqueueRemoveFromAlbum(_ ids: [String], albumID: String) {
        guard !ids.isEmpty else { return }
        let previous = albumOps
        let client = self.client
        albumOps = Task {
            await previous?.value
            do {
                let change = try await client.removeAssets(fromAlbum: albumID, ids: ids)
                if let message = change.failureMessage {
                    filedIDs.formUnion(change.failed.keys)
                    rebuildCandidates()
                    errorMessage = message
                }
            } catch {
                filedIDs.formUnion(ids)
                rebuildCandidates()
                errorMessage = String(localized: "Couldn't remove bills from album: \(error.localizedDescription)")
            }
        }
    }
}
