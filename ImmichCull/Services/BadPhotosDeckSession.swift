import Foundation

/// The culling deck over `BadPhotosSession.candidates`.
@MainActor
final class BadPhotosDeckSession: ToolDeck<BadPhotoCandidate> {
    init(session: BadPhotosSession, startAssetID: String? = nil) {
        super.init(items: session.candidates, startID: startAssetID, actions: Actions(
            trash: { !session.markForDeletion([$0.asset]).isEmpty },
            keep: { session.markAsReviewed([$0.asset]) },
            undoLast: { session.undo() },
            forgetLast: { session.forgetLastAction() },
            canUndo: { session.canUndo }
        ))
    }
}
