import SwiftUI

/// Sheet listing photos currently marked for deletion in a tool, letting the
/// user inspect thumbnails and unmark any photo before committing the batch.
struct MarkedForDeletionSheetIOSView: View {
    let marked: [ImmichAsset]
    let client: ImmichClient
    let isDeleting: Bool
    let onUnmark: (ImmichAsset) -> Void
    let onDeleteAll: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(marked) { asset in
                    HStack(spacing: 12) {
                        RemoteImageView(
                            url: client.thumbnailURL(assetID: asset.id, size: "thumbnail"),
                            apiKey: client.apiKey,
                            contentMode: .fill
                        )
                        .frame(width: 52, height: 52)
                        .clipShape(.rect(cornerRadius: 6))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(asset.originalFileName)
                                .font(.subheadline)
                                .lineLimit(1)
                            if let date = asset.takenAt {
                                Text(date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Keep") {
                            onUnmark(asset)
                            if marked.count <= 1 { dismiss() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isDeleting)
                    }
                }
            }
            .overlay {
                if marked.isEmpty {
                    ContentUnavailableView("Nothing Marked", systemImage: "trash.slash")
                }
            }
            .navigationTitle(String(inflected: "^[\(marked.count) Marked](inflect: true)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: dismiss.callAsFunction)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !marked.isEmpty {
                    Button(role: .destructive) {
                        dismiss()
                        onDeleteAll()
                    } label: {
                        Label(String(inflected: "Delete ^[\(marked.count) Item](inflect: true)"),
                              systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(isDeleting)
                    .padding()
                    .background(.bar)
                    .overlay(alignment: .top) { Divider() }
                }
            }
        }
    }
}
