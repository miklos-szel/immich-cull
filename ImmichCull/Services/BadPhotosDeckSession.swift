import Foundation
import Observation

/// Drives a keyboard-first, single-card culling run over `BadPhotosSession.candidates`,
/// mirroring `CullSession`'s deck flow (rotate to start photo, Trash/Keep/Back/Undo,
/// filmstrip jump, and 2-up compare picks) while delegating all tagging and pending
/// deletion state to `BadPhotosSession`.
@MainActor
@Observable
final class BadPhotosDeckSession {
    private let session: BadPhotosSession

    private(set) var queue: [BadPhotoCandidate]
    private(set) var recentReviewed: [BadPhotoCandidate] = []
    private var backStack: [BadPhotoCandidate] = []

    private enum DeckAction {
        case trashed(BadPhotoCandidate)
        case kept(BadPhotoCandidate)
    }

    private var undoStack: [DeckAction] = []
    private var undoSuppressed = false

    private(set) var trashedCount = 0
    private(set) var keptCount = 0

    var reviewedCount: Int { trashedCount + keptCount }
    var totalCount: Int { reviewedCount + queue.count }

    var current: BadPhotoCandidate? { queue.first }
    var upNext: BadPhotoCandidate? { queue.count > 1 ? queue[1] : nil }
    var priorReviewed: BadPhotoCandidate? { backStack.last }

    var canGoToPrevious: Bool { !backStack.isEmpty }
    var canUndo: Bool { !undoStack.isEmpty && !undoSuppressed }

    init(session: BadPhotosSession, startAssetID: String? = nil) {
        self.session = session
        let items = session.candidates
        if let startAssetID, let idx = items.firstIndex(where: { $0.id == startAssetID }), idx > 0 {
            self.queue = Array(items[idx...]) + Array(items[..<idx])
        } else {
            self.queue = items
        }
    }

    func trashCurrent() {
        guard let candidate = current else { return }
        let added = session.markForDeletion([candidate.asset])
        guard !added.isEmpty else { return }
        queue.removeFirst()
        trashedCount += 1
        undoStack.append(.trashed(candidate))
        undoSuppressed = false
    }

    func keepCurrent() {
        guard let candidate = current else { return }
        session.markAsReviewed([candidate.asset])
        queue.removeFirst()
        backStack.append(candidate)
        recentReviewed.append(candidate)
        if recentReviewed.count > 8 { recentReviewed.removeFirst() }
        keptCount += 1
        undoStack.append(.kept(candidate))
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
        case .trashed(let candidate):
            queue.insert(candidate, at: 0)
            trashedCount = max(0, trashedCount - 1)
        case .kept(let candidate):
            if backStack.last?.id == candidate.id { backStack.removeLast() }
            if recentReviewed.last?.id == candidate.id { recentReviewed.removeLast() }
            queue.insert(candidate, at: 0)
            keptCount = max(0, keptCount - 1)
        }
    }

    func jump(to candidate: BadPhotoCandidate) {
        guard let idx = queue.firstIndex(where: { $0.id == candidate.id }), idx > 0 else { return }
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
