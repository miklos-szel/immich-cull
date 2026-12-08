import Foundation
import Observation

/// Drives a keyboard-first, single-card culling run over `BillsSession.candidates`,
/// supporting Trash, Keep, Move to Album, Back, Undo, filmstrip jump, and 2-up compare.
@MainActor
@Observable
final class BillsDeckSession {
    private let session: BillsSession

    private(set) var queue: [ImmichAsset]
    private(set) var recentReviewed: [ImmichAsset] = []
    private var backStack: [ImmichAsset] = []

    private enum DeckAction {
        case trashed(ImmichAsset)
        case kept(ImmichAsset)
        case moved(ImmichAsset)
    }

    private var undoStack: [DeckAction] = []
    private var undoSuppressed = false

    private(set) var trashedCount = 0
    private(set) var keptCount = 0
    private(set) var movedCount = 0

    var reviewedCount: Int { trashedCount + keptCount + movedCount }
    var totalCount: Int { reviewedCount + queue.count }

    var current: ImmichAsset? { queue.first }
    var upNext: ImmichAsset? { queue.count > 1 ? queue[1] : nil }
    var priorReviewed: ImmichAsset? { backStack.last }

    var canGoToPrevious: Bool { !backStack.isEmpty }
    var canUndo: Bool { !undoStack.isEmpty && !undoSuppressed }

    init(session: BillsSession, startAssetID: String? = nil) {
        self.session = session
        let items = session.candidates
        if let startAssetID, let idx = items.firstIndex(where: { $0.id == startAssetID }), idx > 0 {
            self.queue = Array(items[idx...]) + Array(items[..<idx])
        } else {
            self.queue = items
        }
    }

    func trashCurrent() {
        guard let asset = current else { return }
        let added = session.markForDeletion([asset])
        guard !added.isEmpty else { return }
        queue.removeFirst()
        trashedCount += 1
        undoStack.append(.trashed(asset))
        undoSuppressed = false
    }

    func keepCurrent() {
        guard let asset = current else { return }
        session.markAsReviewed([asset])
        queue.removeFirst()
        backStack.append(asset)
        recentReviewed.append(asset)
        if recentReviewed.count > 8 { recentReviewed.removeFirst() }
        keptCount += 1
        undoStack.append(.kept(asset))
        undoSuppressed = false
    }

    func moveCurrent(to album: ImmichAlbum) async throws {
        guard let asset = current else { return }
        try await session.moveToAlbum([asset], album: album)
        queue.removeFirst()
        movedCount += 1
        undoStack.append(.moved(asset))
        undoSuppressed = false
    }

    func goToPrevious() {
        guard let previous = backStack.popLast() else { return }
        if recentReviewed.last?.id == previous.id { recentReviewed.removeLast() }
        queue.insert(previous, at: 0)
        undoSuppressed = true
    }

    func undo() {
        guard canUndo, let action = undoStack.popLast() else { return }
        session.undo()
        switch action {
        case .trashed(let asset):
            queue.insert(asset, at: 0)
            trashedCount = max(0, trashedCount - 1)
        case .kept(let asset):
            if backStack.last?.id == asset.id { backStack.removeLast() }
            if recentReviewed.last?.id == asset.id { recentReviewed.removeLast() }
            queue.insert(asset, at: 0)
            keptCount = max(0, keptCount - 1)
        case .moved(let asset):
            queue.insert(asset, at: 0)
            movedCount = max(0, movedCount - 1)
        }
    }

    func jump(to asset: ImmichAsset) {
        guard let idx = queue.firstIndex(where: { $0.id == asset.id }), idx > 0 else { return }
        queue = Array(queue[idx...]) + Array(queue[..<idx])
    }

    func pickCompareLeft() {
        guard upNext != nil else { return }
        keepCurrent()
        trashCurrent()
    }

    func pickCompareRight() {
        guard upNext != nil else { return }
        trashCurrent()
        keepCurrent()
    }
}
