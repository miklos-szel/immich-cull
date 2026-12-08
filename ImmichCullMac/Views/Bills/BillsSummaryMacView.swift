import SwiftUI

/// Shown when the Bills & Invoices deck queue empties, with an optional
/// one-click batch trash for any bills marked during the run.
struct BillsSummaryMacView: View {
    let deck: BillsDeckSession
    let session: BillsSession
    let isDeleting: Bool
    let onDeleteMarked: () -> Void
    let onDone: () -> Void

    @Environment(SettingsStore.self) private var settings

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 52))
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            Text("All done")
                .font(.title.bold())
            if deck.reviewedCount == 0 {
                Text("Nothing left to review here.")
                    .foregroundStyle(.secondary)
            } else {
                Text("You reviewed ^[\(deck.reviewedCount) bill](inflect: true).")
                    .foregroundStyle(.secondary)

                HStack(spacing: 28) {
                    stat(String(localized: "Moved to Album"), deck.movedCount, "folder.fill", .accentColor)
                    stat(String(localized: "Kept (Reviewed)"), deck.keptCount, "checkmark.circle.fill", .green)
                    stat(String(localized: "Marked for Trash"), deck.trashedCount, "trash.fill", .red)
                }
                .padding(.vertical, 8)
            }

            HStack(spacing: 12) {
                if deck.canUndo {
                    Button("Undo Last", systemImage: "arrow.uturn.backward", action: deck.undo)
                        .keyboardShortcut(settings.shortcut(for: .undo))
                        .controlSize(.large)
                        .disabled(isDeleting)
                }
                if !session.marked.isEmpty {
                    Button(role: .destructive, action: onDeleteMarked) {
                        if isDeleting {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Move \(session.marked.count) to Trash", systemImage: "trash")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.large)
                    .disabled(isDeleting)

                    Button("Done", action: onDone)
                        .keyboardShortcut(.defaultAction)
                        .controlSize(.large)
                        .disabled(isDeleting)
                } else {
                    Button("Done", action: onDone)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .controlSize(.large)
                }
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
