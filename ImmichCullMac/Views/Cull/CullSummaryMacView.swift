import SwiftUI

/// Shown when the queue empties. The local Photos cleanup runs when the
/// session is closed (`CullSession.close`), not here — so "Done" triggers it.
struct CullSummaryMacView: View {
    let session: CullSession
    let onDone: () -> Void

    @Environment(SettingsStore.self) private var settings

    var body: some View {
        let counters = session.counters
        VStack(spacing: 20) {
            Image(systemName: session.pagingFailed ? "wifi.exclamationmark" : "checkmark.seal.fill")
                .font(.system(size: 52))
                .foregroundStyle(session.pagingFailed ? .orange : .green)
                .accessibilityHidden(true)
            Text(session.pagingFailed ? "Not everything loaded" : "All done")
                .font(.title.bold())
            if session.pagingFailed {
                Text("Some photos couldn't be loaded, so there may be more to review.")
                    .foregroundStyle(.secondary)
            }
            if session.reviewedCount == 0, session.pagingFailed {
                EmptyView()
            } else if session.reviewedCount == 0 {
                Text("Nothing left to review here. Everything has already been checked.")
                    .foregroundStyle(.secondary)
            } else {
                Text("You reviewed ^[\(session.reviewedCount) item](inflect: true).")
                    .foregroundStyle(.secondary)

                HStack(spacing: 28) {
                    stat("Trashed", counters.trashed, "trash.fill", .red)
                    stat("Skipped", counters.skipped, "chevron.forward.circle.fill", .gray)
                    stat("To Album", counters.savedToAlbum, "rectangle.stack.badge.plus", .blue)
                    stat("Favorited", counters.favorited, "heart.fill", .pink)
                }
                .padding(.vertical, 8)
            }

            HStack(spacing: 12) {
                if session.pagingFailed {
                    Button("Load the Rest", systemImage: "arrow.clockwise", action: session.resumeLoading)
                        .controlSize(.large)
                }
                if session.canUndo {
                    Button("Undo Last", systemImage: "arrow.uturn.backward", action: session.undo)
                        .keyboardShortcut(settings.shortcut(for: .undo))
                        .controlSize(.large)
                }
                Button("Done", action: onDone)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func stat(_ title: String, _ value: Int, _ symbol: String, _ tint: Color) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text("\(value)").font(.title2.monospacedDigit().bold())
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }
}
