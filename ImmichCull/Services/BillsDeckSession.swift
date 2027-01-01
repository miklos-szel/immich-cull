import Foundation

/// The culling deck over `BillsSession.candidates`, which can also file the
/// current photo into an album.
@MainActor
final class BillsDeckSession: ToolDeck<ImmichAsset> {
    private let session: BillsSession

    init(session: BillsSession, startAssetID: String? = nil) {
        self.session = session
        super.init(items: session.candidates, startID: startAssetID, actions: Actions(
            trash: { !session.markForDeletion([$0]).isEmpty },
            keep: { session.markAsReviewed([$0]) },
            undoLast: { session.undo() },
            forgetLast: { session.forgetLastAction() },
            canUndo: { session.canUndo }
        ))
    }

    func moveCurrent(to album: ImmichAlbum) -> Task<Bool, Error>? {
        decideCurrent(as: .moved) { [session] asset in
            try await !session.moveToAlbum([asset], album: album).applied.isEmpty
        }
    }
}
