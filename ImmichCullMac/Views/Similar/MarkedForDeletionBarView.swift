import SwiftUI

/// The pending deletions in the Similar Photos / Duplicates tools: how many
/// photos are marked (clickable to review/unmark individually), undo for the
/// latest mark/keep decision, and the single button that deletes them all.
struct MarkedForDeletionBarView: View {
    let marked: [ImmichAsset]
    let client: ImmichClient?
    let apiKey: String
    let canUndo: Bool
    let isDeleting: Bool
    let onUnmark: (ImmichAsset) -> Void
    let onUndo: () -> Void
    let onDeleteAll: () -> Void

    @State private var showMarkedPopover = false

    var body: some View {
        HStack(spacing: 12) {
            if !marked.isEmpty {
                Button {
                    showMarkedPopover.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "trash")
                            .foregroundStyle(.red)
                        Text("^[\(marked.count) photo](inflect: true) marked for deletion")
                            .font(.callout.weight(.medium))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .disabled(isDeleting)
                .help("Review or unmark individual photos before deleting")
                .popover(isPresented: $showMarkedPopover, arrowEdge: .top) {
                    markedPopover
                }
            } else if isDeleting {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Removing local copies from Photos…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else if canUndo {
                Label("Group kept — undo anytime before rescanning", systemImage: "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if isDeleting && !marked.isEmpty {
                ProgressView().controlSize(.small)
            }
            Spacer()
            Button("Undo Mark", systemImage: "arrow.uturn.backward", action: onUndo)
                .disabled(!canUndo || isDeleting)
                .keyboardShortcut("z", modifiers: .command)
            if !marked.isEmpty {
                Button(action: onDeleteAll) {
                    Label("Delete All…", systemImage: "trash")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(isDeleting)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var markedPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Marked for Deletion (\(marked.count))")
                .font(.headline)
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(marked) { asset in
                        HStack(spacing: 8) {
                            if let client {
                                RemoteImageMacView(
                                    url: client.thumbnailURL(assetID: asset.id, size: "thumbnail"),
                                    apiKey: apiKey,
                                    contentMode: .fill
                                )
                                .frame(width: 40, height: 40)
                                .clipShape(.rect(cornerRadius: 6))
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(asset.originalFileName)
                                    .font(.callout)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if let size = asset.exifInfo?.fileSizeInByte {
                                    Text(size.formatted(.byteCount(style: .file)))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button("Keep", systemImage: "xmark.circle") {
                                onUnmark(asset)
                                if marked.count <= 1 { showMarkedPopover = false }
                            }
                            .buttonStyle(.borderless)
                            .help("Remove from deletion list")
                        }
                    }
                }
            }
            .frame(maxHeight: 280)
        }
        .padding(12)
        .frame(width: 340)
    }
}
