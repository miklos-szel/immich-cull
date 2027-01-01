import SwiftUI

/// Inline full-window Bad Photos culling host, mirroring `CullMacView`:
/// presents `BadPhotosDeckMacView` while candidates remain and `BadPhotosSummaryMacView`
/// once finished, with a `Done` back button and a marked-for-deletion toolbar popover.
struct BadPhotosCullMacView: View {
    @Bindable var session: BadPhotosSession
    let startAssetID: String?
    let onTrashed: (_ count: Int) -> Void
    let onClose: (_ revealAssetID: String?) -> Void

    @Environment(SettingsStore.self) private var settings
    @Environment(StatsStore.self) private var stats

    @State private var deck: BadPhotosDeckSession?
    @State private var showMarkedPopover = false
    @State private var confirmDeleteMarked = false
    @State private var isDeleting = false
    @State private var actionError: String?

    var body: some View {
        Group {
            if let deck {
                if deck.current != nil {
                    BadPhotosDeckMacView(deck: deck, session: session) {
                        onClose(deck.current?.id)
                    }
                    .disabled(isDeleting)
                } else {
                    BadPhotosSummaryMacView(
                        deck: deck,
                        session: session,
                        isDeleting: isDeleting,
                        onDeleteMarked: requestDeleteMarked,
                        onDone: { onClose(nil) }
                    )
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("Bad Photos · \(session.scope.title)")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    onClose(deck?.current?.id)
                } label: {
                    Label("Done", systemImage: "chevron.left")
                }
                .help("Back to Bad Photos grid")
                .keyboardShortcut(.cancelAction)
                .disabled(isDeleting)
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    showMarkedPopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "trash")
                        if !session.marked.isEmpty {
                            Text("\(session.marked.count)")
                                .font(.caption.monospacedDigit())
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(.red, in: .capsule)
                                .foregroundStyle(.white)
                        }
                    }
                }
                .help("Marked for Deletion (\(session.marked.count))")
                .disabled(session.marked.isEmpty || isDeleting)
                .popover(isPresented: $showMarkedPopover, arrowEdge: .bottom) {
                    markedPopover
                }
            }
        }
        .confirmationDialog(deletePrompt, isPresented: $confirmDeleteMarked, titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive, action: deleteMarked)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteMessage)
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
        .onAppear {
            if deck == nil {
                deck = BadPhotosDeckSession(session: session, startAssetID: startAssetID)
            }
        }
    }

    private func requestDeleteMarked() {
        if settings.skipTrashConfirmation {
            deleteMarked()
        } else {
            confirmDeleteMarked = true
        }
    }

    private var subtitle: String {
        if let issue = session.issueFilter {
            return "\(session.sensitivity.label) · \(issue.label)"
        }
        return session.sensitivity.label
    }

    private var markedPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("^[\(session.marked.count) marked for deletion](inflect: true)")
                    .font(.headline)
                Spacer()
                Button("Move All to Trash", role: .destructive) {
                    showMarkedPopover = false
                    requestDeleteMarked()
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.small)
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(session.marked) { asset in
                        HStack(spacing: 8) {
                            if let client = settings.client {
                                RemoteImageMacView(
                                    url: client.thumbnailURL(assetID: asset.id, size: "thumbnail"),
                                    apiKey: settings.apiKey,
                                    contentMode: .fill,
                                    showSpinner: false
                                )
                                .frame(width: 36, height: 36)
                                .clipShape(.rect(cornerRadius: 4))
                            }
                            Text(asset.originalFileName)
                                .font(.callout)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button("Unmark") {
                                session.unmark(asset)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
            .frame(maxHeight: 260)
        }
        .padding(14)
        .frame(width: 320)
    }

    private var deletePrompt: String {
        let count = session.marked.count
        return count == 1 ? String(localized: "Move 1 marked photo to the Immich trash?")
                          : String(localized: "Move \(count) marked photos to the Immich trash?")
    }

    private var deleteMessage: String {
        settings.alsoDeleteFromPhotos
            ? String(localized: "Their copies in this Mac's Photos library are removed too — macOS asks you to confirm that once, for all of them. You can restore them from the Immich trash.")
            : String(localized: "You can restore them from the Immich trash.")
    }

    private func deleteMarked() {
        guard !isDeleting else { return }
        let alsoDeleteLocally = settings.alsoDeleteFromPhotos
        isDeleting = true
        QuitGuard.shared.run {
            defer { isDeleting = false }
            do {
                let trashed = try await session.commitMarked()
                guard !trashed.isEmpty else { return }
                stats.recordTrashed(count: trashed.count)
                onTrashed(trashed.count)
                if alsoDeleteLocally {
                    _ = await TrashPurger.deleteLocalCopies(of: trashed)
                }
            } catch {
                actionError = error.localizedDescription
            }
        }
    }
}
