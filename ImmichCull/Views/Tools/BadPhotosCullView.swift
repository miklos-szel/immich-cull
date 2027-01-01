import SwiftUI

/// Full-screen touch culling deck for Bad Photos backed by `BadPhotosDeckSession`.
struct BadPhotosCullView: View {
    @Bindable var session: BadPhotosSession
    let albums: [ImmichAlbum]
    let startAssetID: String?
    let onTrashed: (Int) -> Void

    @Environment(SettingsStore.self) private var settings
    @Environment(StatsStore.self) private var stats
    @Environment(\.dismiss) private var dismiss

    @State private var deck: BadPhotosDeckSession?
    @State private var isShowingInfo = false
    @State private var isShowingAlbumPicker = false
    @State private var isConfirmingDelete = false
    @State private var isDeleting = false
    @State private var actionError: String?
    @State private var toast: String?

    var body: some View {
        NavigationStack {
            Group {
                if let deck, let client = settings.client {
                    if let current = deck.current {
                        deckBody(current: current, deck: deck, client: client)
                    } else {
                        summaryBody(deck: deck)
                    }
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("Bad Photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close", systemImage: "xmark", action: dismiss.callAsFunction)
                        .disabled(isDeleting)
                }
                if deck?.current != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Quality Info", systemImage: "info.circle") {
                            isShowingInfo = true
                        }
                        .disabled(isDeleting)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Move to Album", systemImage: "rectangle.stack.badge.plus") {
                            isShowingAlbumPicker = true
                        }
                        .disabled(albums.isEmpty || isDeleting)
                        .accessibilityIdentifier("badPhotosDeckAlbum")
                    }
                }
            }
            .overlay(alignment: .top) {
                if let toast {
                    Text(toast)
                        .font(.subheadline)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.thinMaterial, in: .capsule)
                        .shadow(radius: 4)
                        .padding(.top, 8)
                        .task(id: toast) {
                            try? await Task.sleep(for: .seconds(2))
                            guard !Task.isCancelled else { return }
                            withAnimation { self.toast = nil }
                        }
                }
            }
            .sheet(isPresented: $isShowingInfo) {
                if let current = deck?.current {
                    BadPhotoInfoSheetView(candidate: current)
                        .presentationDetents([.medium, .large])
                }
            }
            .sheet(isPresented: $isShowingAlbumPicker) {
                AlbumPickerSheetView(
                    title: String(localized: "Move to Album"),
                    albums: albums,
                    recentAlbumIDs: settings.recentAlbumIDs,
                    onSelect: { album in moveCurrent(to: album) }
                )
            }
            .confirmationDialog(deletePrompt, isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                Button("Move to Trash", role: .destructive, action: deleteMarked)
                Button("Cancel", role: .cancel) {}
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
    }

    private func deckBody(current: BadPhotoCandidate, deck: BadPhotosDeckSession, client: ImmichClient) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(current.issues) { issue in
                    Label(issue.label, systemImage: issue.systemImage)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.orange.opacity(0.18), in: .capsule)
                        .foregroundStyle(.orange)
                }
            }
            .padding(.horizontal)

            AssetCardView(asset: current.asset, client: client, isTopCard: true)
                .id(current.id)
                .padding(.horizontal)

            HStack {
                Button("Previous", systemImage: "arrow.left") { deck.goToPrevious() }
                    .disabled(!deck.canGoToPrevious || isDeleting)
                Spacer()
                Text("\(min(deck.reviewedCount + 1, deck.totalCount)) of \(deck.totalCount)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button("Undo", systemImage: "arrow.uturn.backward") { deck.undo() }
                    .disabled(!deck.canUndo || isDeleting)
            }
            .padding(.horizontal)

            HStack(spacing: 12) {
                Button(role: .destructive) {
                    deck.trashCurrent()
                } label: {
                    Label("Trash", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.large)

                Button {
                    deck.keepCurrent()
                } label: {
                    Label("Keep", systemImage: "checkmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
    }

    private func summaryBody(deck: BadPhotosDeckSession) -> some View {
        ContentUnavailableView {
            Label("All done", systemImage: "checkmark.seal")
        } description: {
            Text(String(inflected: "Reviewed ^[\(deck.reviewedCount) flagged photo](inflect: true): \(deck.trashedCount) marked for trash, \(deck.keptCount) kept."))
        } actions: {
            if !session.marked.isEmpty {
                Button(role: .destructive) {
                    if settings.skipTrashConfirmation {
                        deleteMarked()
                    } else {
                        isConfirmingDelete = true
                    }
                } label: {
                    Label(String(inflected: "Move ^[\(session.marked.count) Item](inflect: true) to Trash"),
                          systemImage: "trash")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isDeleting)
            }
            Button("Done", action: dismiss.callAsFunction)
                .buttonStyle(.bordered)
                .disabled(isDeleting)
        }
    }

    private var deletePrompt: String {
        String(inflected: "Move ^[\(session.marked.count) item](inflect: true) to the Immich trash?")
    }

    private func moveCurrent(to album: ImmichAlbum) {
        guard let deck, let current = deck.current, let client = settings.client else { return }
        let scope = session.scope
        Task {
            do {
                let change = try await client.moveAssets(ids: [current.id], toAlbum: album.id,
                                                         fromAlbums: scope.albumIDs ?? [])
                try change.throwIfNoneApplied()
                settings.recordRecentAlbum(album.id)
                deck.keepCurrent()
                toast = String(localized: "Moved to \(album.displayName)")
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func deleteMarked() {
        guard !isDeleting else { return }
        let alsoDeleteLocally = settings.alsoDeleteFromPhotos
        isDeleting = true
        Task {
            defer { isDeleting = false }
            do {
                let trashed = try await session.commitMarked()
                guard !trashed.isEmpty else { return }
                stats.recordTrashed(count: trashed.count)
                onTrashed(trashed.count)
                if alsoDeleteLocally {
                    _ = await TrashPurger.deleteLocalCopies(of: trashed)
                }
                toast = String(inflected: "Moved ^[\(trashed.count) item](inflect: true) to Trash")
            } catch {
                actionError = error.localizedDescription
            }
        }
    }
}
