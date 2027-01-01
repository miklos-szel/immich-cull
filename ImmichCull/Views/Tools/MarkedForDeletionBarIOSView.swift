import SwiftUI

/// Bottom bar shared by iOS review tools (Similar Photos, Duplicates, Bad
/// Photos, Bills & Invoices). Deciding items only marks them; Delete All sends
/// every mark in one Immich trash request and one local Photos batch.
struct MarkedForDeletionBarIOSView: View {
    let marked: [ImmichAsset]
    let client: ImmichClient
    let canUndo: Bool
    let isDeleting: Bool
    let onUnmark: (ImmichAsset) -> Void
    let onUndo: () -> Void
    let onDeleteAll: () -> Void

    @Environment(SettingsStore.self) private var settings
    @State private var isShowingReviewSheet = false
    @State private var isConfirmingDelete = false

    var body: some View {
        HStack(spacing: 10) {
            if canUndo {
                Button("Undo", systemImage: "arrow.uturn.backward", action: onUndo)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(isDeleting)
                    .accessibilityLabel("Undo")
            }

            if !marked.isEmpty {
                Button {
                    isShowingReviewSheet = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "trash.circle.fill")
                            .foregroundStyle(.red)
                        Text("^[\(marked.count) marked](inflect: true)")
                            .font(.subheadline.weight(.medium))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(isDeleting)

                Spacer(minLength: 4)

                Button(role: .destructive) {
                    requestDeleteAll()
                } label: {
                    if isDeleting {
                        ProgressView()
                            .tint(.white)
                            .frame(minWidth: 76)
                    } else {
                        Text("Delete All")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isDeleting)
            } else {
                Text("Nothing marked for deletion")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .sheet(isPresented: $isShowingReviewSheet) {
            MarkedForDeletionSheetIOSView(
                marked: marked,
                client: client,
                isDeleting: isDeleting,
                onUnmark: onUnmark,
                onDeleteAll: requestDeleteAll
            )
        }
        .confirmationDialog(deletePrompt, isPresented: $isConfirmingDelete, titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive, action: onDeleteAll)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(settings.alsoDeleteFromPhotos
                 ? "Matching copies on this iPhone will also be removed once for all marked items."
                 : "You can restore them from the Immich trash.")
        }
    }

    private var deletePrompt: String {
        String(inflected: "Move ^[\(marked.count) item](inflect: true) to the Immich trash?")
    }

    private func requestDeleteAll() {
        if settings.skipTrashConfirmation {
            onDeleteAll()
        } else {
            isConfirmingDelete = true
        }
    }
}
