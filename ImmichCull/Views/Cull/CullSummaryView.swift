import SwiftUI

/// Shown when every asset in the session has been reviewed.
struct CullSummaryView: View {
    let session: CullSession
    let done: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            ContentUnavailableView {
                if session.pagingFailed {
                    Label("Not everything loaded", systemImage: "wifi.exclamationmark")
                } else {
                    Label("All done", systemImage: "checkmark.seal.fill")
                }
            } description: {
                summaryText
            } actions: {
                if session.pagingFailed {
                    Button("Load the Rest", systemImage: "arrow.clockwise", action: session.resumeLoading)
                }
                if session.canUndo {
                    Button("Undo Last", systemImage: "arrow.uturn.backward", action: session.undo)
                }
                Button("Done", action: done)
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var summaryText: Text {
        if session.pagingFailed {
            return Text("Some photos couldn't be loaded, so there may be more to review.")
        } else if session.reviewedCount == 0 {
            return Text("Nothing left to review here. Everything has already been checked.")
        } else {
            let counters = session.counters
            return Text("Reviewed ^[\(session.reviewedCount) item](inflect: true): \(counters.trashed) trashed, \(counters.savedToAlbum) added to the album, \(counters.favorited) favorited.")
        }
    }
}
