import Foundation
import Observation

/// Scans a scope for low-quality photos (blurry, low resolution, low Vision
/// aesthetics / utility, severe exposure defects, or corrupt/unreadable media)
/// and drives a safe Mark / Keep-Reviewed / Undo / Delete-All workflow.
///
/// Kept photos are tagged with the tool's dedicated review tag (default
/// `bad-reviewed`) through a serial `tagging` chain so `undo()` can never
/// overtake the write it reverses.
@MainActor
@Observable
final class BadPhotosSession {
    enum Phase: Equatable {
        case idle
        case loading
        case analyzing(done: Int, total: Int)
        case ready
        case failed(String)
    }

    typealias Analyzer = @Sendable (ImmichAsset, ImmichClient) async -> PhotoQualityMetrics

    private static let maxAssets = 3000
    private static let concurrency = 6

    private let client: ImmichClient
    private let analyzer: Analyzer

    private(set) var phase: Phase = .idle
    private(set) var scannedCount = 0
    private(set) var skippedReviewedCount = 0
    private(set) var candidates: [BadPhotoCandidate] = []
    /// Per-issue counts across all flagged candidates at the current sensitivity
    /// (before `issueFilter` narrows the grid), used for filter chips.
    private(set) var issueCounts: [BadPhotoIssue: Int] = [:]
    private(set) var totalFlaggedCount = 0

    // Tool settings — retained across sidebar switches.
    var scope: AlbumSelection = .entireLibrary
    var sensitivity: PhotoQualitySensitivity = .balanced
    var issueFilter: BadPhotoIssue?
    var sortOrder: BadPhotoSortOrder
    var scanGeneration = 0
    var lastScanKey: String?

    /// Pending deletions not yet sent to Immich / Photos.
    private(set) var marked: [ImmichAsset] = []
    private(set) var isCommitting = false
    private(set) var reviewedIDs: Set<String> = []
    var errorMessage: String?

    private var reviewTag: ImmichTag?
    private var offerReviewed = false
    private var tagging: Task<Void, Never>?

    /// Raw scanned `(asset, metrics)` for instant sensitivity / filter / sort changes.
    private var scannedItems: [(asset: ImmichAsset, metrics: PhotoQualityMetrics)] = []
    private var scanCacheKey: String?

    private enum BatchKind {
        case deleted([ImmichAsset])
        case reviewed(assetIDs: [String], newlyTagged: [String])
    }

    private struct ActionBatch {
        let kind: BatchKind
    }

    private final class SkippedCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }

    private var history: [ActionBatch] = []

    var canUndo: Bool { !history.isEmpty }

    init(client: ImmichClient,
         initialSortOrder: BadPhotoSortOrder = .newestFirst,
         analyzer: @escaping Analyzer = { asset, client in
             await PhotoQualityAnalyzer.analyze(asset, client: client)
         }) {
        self.client = client
        self.sortOrder = initialSortOrder
        self.analyzer = analyzer
    }

    func invalidateCache() {
        scanCacheKey = nil
        scannedItems = []
    }

    func scan(in selection: AlbumSelection, sensitivity: PhotoQualitySensitivity,
              tags: ToolReviewTagSettings, order: CullOrder = .newestFirst,
              forceRefresh: Bool = false) async {
        self.sensitivity = sensitivity
        if forceRefresh { invalidateCache() }

        let trimmed = tags.reviewTagName.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveTag = trimmed.isEmpty ? "bad-reviewed" : trimmed
        let cacheKey = "\(selection.id)|\(effectiveTag)|\(tags.offerReviewed)|\(order.rawValue)"
        if scanCacheKey == cacheKey, !scannedItems.isEmpty, phase == .ready {
            offerReviewed = tags.offerReviewed
            rebuildCandidates()
            return
        }

        phase = .loading
        lastScanKey = nil
        candidates = []
        issueCounts = [:]
        totalFlaggedCount = 0

        do {
            async let reviewedTask: Void = loadReviewed(tagName: effectiveTag, offerReviewed: tags.offerReviewed)
            async let billsTask = try? client.smartSearchAssets(query: BillsSession.smartSearchQuery, limit: 500)
            try await reviewedTask
            let billIDs = Set((await billsTask ?? []).map(\.id))
            let markedIDs = Set(marked.map(\.id))
            let reviewedSnapshot = reviewedIDs
            let skippedCounter = SkippedCounter()
            let photos = try await client.fetchAssets(
                albumIDs: selection.albumIDs, tagIDs: nil, order: order.apiValue, limit: Self.maxAssets,
                type: "IMAGE", isNotInAlbum: selection.isNotInAlbum ? true : nil,
                visibility: "timeline", withExif: true
            ) { asset in
                guard asset.type == .image, !(asset.isTrashed ?? false) else { return false }
                if ScreenshotDetector.isScreenshot(asset) { return false }
                if markedIDs.contains(asset.id) { return false }
                if !tags.offerReviewed, reviewedSnapshot.contains(asset.id) {
                    skippedCounter.increment()
                    return false
                }
                return true
            }
            try Task.checkCancellation()
            skippedReviewedCount = skippedCounter.value
            scannedCount = photos.count

            let scored = try await analyzeAll(photos)
            try Task.checkCancellation()
            // Bills look bad to every check here but aren't. Smart search alone
            // can't pick them out: it ranks the whole library and returns the
            // top 500 whatever they show, which hid every photo of a small
            // library. Vision has to agree that it's a document-like image.
            scannedItems = scored.filter { !(billIDs.contains($0.asset.id) && $0.metrics.isUtility == true) }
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

    /// Instant re-evaluation when sensitivity, issue filter, or sort changes.
    func rebuildCandidates() {
        let markedIDs = Set(marked.map(\.id))
        var counts: [BadPhotoIssue: Int] = [:]
        var allFlagged: [BadPhotoCandidate] = []
        allFlagged.reserveCapacity(scannedItems.count / 4)

        for (asset, metrics) in scannedItems {
            if markedIDs.contains(asset.id) { continue }
            if !offerReviewed && reviewedIDs.contains(asset.id) { continue }
            let issues = metrics.issues(at: sensitivity)
            guard !issues.isEmpty else { continue }
            for issue in issues { counts[issue, default: 0] += 1 }
            allFlagged.append(BadPhotoCandidate(
                asset: asset,
                metrics: metrics,
                issues: issues,
                severity: metrics.severityScore(at: sensitivity)
            ))
        }

        issueCounts = counts
        totalFlaggedCount = allFlagged.count

        // If the active issue filter now has 0 items, reset back to All.
        if let active = issueFilter, (counts[active] ?? 0) == 0 {
            issueFilter = nil
        }

        let filtered: [BadPhotoCandidate]
        if let issueFilter {
            filtered = allFlagged.filter { $0.issues.contains(issueFilter) }
        } else {
            filtered = allFlagged
        }

        switch sortOrder {
        case .worstFirst:
            candidates = filtered.sorted {
                if $0.severity != $1.severity { return $0.severity > $1.severity }
                return Self.compareDates($0.asset.takenAt, $1.asset.takenAt, newestFirst: true)
            }
        case .newestFirst:
            candidates = filtered.sorted {
                Self.compareDates($0.asset.takenAt, $1.asset.takenAt, newestFirst: true)
            }
        case .oldestFirst:
            candidates = filtered.sorted {
                Self.compareDates($0.asset.takenAt, $1.asset.takenAt, newestFirst: false)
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

    // MARK: Review actions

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

    /// Marks `assets` as intentionally kept: tags them with `bad-reviewed` so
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

    /// Reverses the most recent `markForDeletion` or `markAsReviewed` batch.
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
        scannedItems.removeAll { sent.contains($0.asset.id) }
        history.removeAll()
        rebuildCandidates()
        return toSend
    }

    func waitForTagging() async {
        await tagging?.value
    }

    // MARK: Helpers

    private func loadReviewed(tagName: String, offerReviewed: Bool) async throws {
        await tagging?.value
        self.offerReviewed = offerReviewed
        let tag = try await client.upsertTag(value: tagName)
        reviewTag = tag
        reviewedIDs = try await client.assetIDs(withAnyTagID: [tag.id])
    }

    private func analyzeAll(_ assets: [ImmichAsset]) async throws -> [(asset: ImmichAsset, metrics: PhotoQualityMetrics)] {
        phase = .analyzing(done: 0, total: assets.count)
        let client = self.client
        let analyzer = self.analyzer
        var results: [(asset: ImmichAsset, metrics: PhotoQualityMetrics)] = []
        results.reserveCapacity(assets.count)

        try await withThrowingTaskGroup(of: (ImmichAsset, PhotoQualityMetrics).self) { group in
            var next = 0
            func enqueue(_ asset: ImmichAsset) {
                group.addTask {
                    try Task.checkCancellation()
                    return (asset, await analyzer(asset, client))
                }
            }
            while next < min(Self.concurrency, assets.count) {
                enqueue(assets[next])
                next += 1
            }
            while let pair = try await group.next() {
                results.append(pair)
                phase = .analyzing(done: results.count, total: assets.count)
                if next < assets.count {
                    enqueue(assets[next])
                    next += 1
                }
            }
        }
        return results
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
                    errorMessage = String(localized: "Couldn't mark kept photos as reviewed: \(error.localizedDescription)")
                } else {
                    reviewedIDs.formUnion(ids)
                    rebuildCandidates()
                    errorMessage = String(localized: "Couldn't remove review tag from photos: \(error.localizedDescription)")
                }
            }
        }
    }
}
