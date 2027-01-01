import Foundation
import Observation

/// The single-card culling run shared by the Bad Photos and Bills decks:
/// queue order, Back, Undo, filmstrip jump, and 2-up compare picks. Tagging and
/// pending deletions belong to the tool's session, reached through `Actions`.
///
/// Back and Undo follow `CullSession`'s rules: Back re-shows the last kept
/// photo with its decision still applied and drops the records it passes, and
/// Undo is inert until the next action.
@MainActor
@Observable
class ToolDeck<Item: Identifiable> where Item.ID == String {
    enum Outcome { case trashed, kept, moved }

    /// How the deck drives its session. Every decision adds exactly one batch
    /// to the session's history, which is what keeps `undoLast` aligned with
    /// the deck's own undo stack.
    struct Actions {
        /// False when the session refused (a commit is running).
        let trash: (Item) -> Bool
        let keep: (Item) -> Bool
        let undoLast: () -> Void
        /// Drops the latest batch without reversing it.
        let forgetLast: () -> Void
        let canUndo: () -> Bool
    }

    private struct Record {
        let item: Item
        let outcome: Outcome
        /// The decision this one replaced, when Back had re-shown the item.
        let prior: Outcome?
    }

    private let actions: Actions

    private(set) var queue: [Item]
    private var undoStack: [Record] = []
    private var undoSuppressed = false
    /// The decision in effect for each photo. Counts derive from it, so
    /// deciding the same photo twice can't count it twice.
    private var outcomes: [String: Outcome] = [:]
    /// True while a decision waits for the server; everything else is refused,
    /// so the card it was made on is still the current one when it lands.
    private(set) var isMoving = false

    var trashedCount: Int { outcomes.values.count { $0 == .trashed } }
    var keptCount: Int { outcomes.values.count { $0 == .kept } }
    var movedCount: Int { outcomes.values.count { $0 == .moved } }
    /// Decided photos that aren't back in the queue.
    var reviewedCount: Int {
        let queued = Set(queue.map(\.id))
        return outcomes.keys.count { !queued.contains($0) }
    }
    var totalCount: Int { reviewedCount + queue.count }

    var current: Item? { queue.first }
    var upNext: Item? { queue.count > 1 ? queue[1] : nil }
    /// Up to 8 most recently kept photos, oldest first, for the filmstrip.
    var recentReviewed: [Item] {
        undoStack.filter { $0.outcome == .kept }.suffix(8).map(\.item)
    }
    var priorReviewed: Item? { undoStack.last { $0.outcome == .kept }?.item }

    var canGoToPrevious: Bool { !isMoving && priorReviewed != nil }
    /// Also needs the session's history: *Delete All* clears it, and what was
    /// sent to the trash can no longer be undone here.
    var canUndo: Bool { !isMoving && !undoStack.isEmpty && !undoSuppressed && actions.canUndo() }

    init(items: [Item], startID: String?, actions: Actions) {
        self.actions = actions
        if let startID, let index = items.firstIndex(where: { $0.id == startID }) {
            queue = Array(items[index...]) + Array(items[..<index])
        } else {
            queue = items
        }
    }

    func trashCurrent() {
        guard !isMoving, let item = current, actions.trash(item) else { return }
        record(item, as: .trashed)
    }

    func keepCurrent() {
        guard !isMoving, let item = current, actions.keep(item) else { return }
        record(item, as: .kept)
    }

    /// Starts a decision that needs the server's answer first, on the photo
    /// that is current *now*: the deck is held before this returns, so a key
    /// pressed before the task gets to run can't move another photo under it.
    /// Nil when there is nothing to decide; the task's value is false when the
    /// session refused.
    func decideCurrent(as outcome: Outcome, _ work: @escaping @MainActor (Item) async throws -> Bool)
        -> Task<Bool, Error>? {
        guard !isMoving, let item = current else { return nil }
        isMoving = true
        return Task {
            defer { isMoving = false }
            guard try await work(item) else { return false }
            record(item, as: outcome)
            return true
        }
    }

    func goToPrevious() {
        guard canGoToPrevious else { return }
        while let record = undoStack.popLast() {
            actions.forgetLast()
            guard record.outcome == .kept else { continue }
            queue.insert(record.item, at: 0)
            undoSuppressed = true
            return
        }
    }

    func undo() {
        guard canUndo, let record = undoStack.popLast() else { return }
        actions.undoLast()
        outcomes[record.item.id] = record.prior
        queue.insert(record.item, at: 0)
    }

    func jump(to item: Item) {
        guard !isMoving, let index = queue.firstIndex(where: { $0.id == item.id }), index > 0 else { return }
        queue = Array(queue[index...]) + Array(queue[..<index])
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

    private func record(_ item: Item, as outcome: Outcome) {
        queue.removeAll { $0.id == item.id }
        undoStack.append(Record(item: item, outcome: outcome, prior: outcomes[item.id]))
        outcomes[item.id] = outcome
        undoSuppressed = false
    }
}
