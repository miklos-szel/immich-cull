import SwiftUI

/// Shown when every asset in the session has been reviewed.
struct CullSummaryView: View {
    let session: CullSession
    let done: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            ContentUnavailableView {
                Label("All done", systemImage: "checkmark.seal.fill")
            } description: {
                summaryText
            } actions: {
                if session.canUndo {
                    Button("Undo Last", systemImage: "arrow.uturn.backward", action: session.undo)
                }
                Button("Done", action: done)
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var summaryText: Text {
        if session.reviewedCount == 0 {
            return Text("Nothing left to review here. Everything has already been checked.")
        } else {
            let counters = session.counters
            return Text("Reviewed ^[\(session.reviewedCount) item](inflect: true): \(counters.trashed) trashed, \(counters.savedToAlbum) added to the album, \(counters.favorited) favorited.")
        }
    }
}
