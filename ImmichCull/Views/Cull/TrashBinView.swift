import SwiftUI

/// Browses the Immich trash and restores selected assets.
struct TrashBinView: View {
    let client: ImmichClient
    /// Reports assets that left the trash, and whether they were restored (vs.
    /// permanently deleted), so the caller can drop them from state that
    /// assumed they were binned — and only a restore takes back the stats.
    var onAssetsLeftTrash: (_ ids: Set<String>, _ restored: Bool) -> Void = { _, _ in }

    @Environment(SettingsStore.self) private var settings
    @Environment(\.dismiss) private var dismiss

    @State private var assets: [ImmichAsset] = []
    @State private var assetIDs: [String] = []
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var loadToken = 0
    @State private var selectedIDs: Set<String> = []
    @State private var isShowingActionError = false
    @State private var actionError: String?
    @State private var isConfirmingDelete = false
    @State private var isConfirmingEmpty = false
    @State private var isWorking = false
    /// Matching Immich assets to local photos walks the photo library, which
    /// takes noticeable time on a big one. Without this the app looks frozen
    /// and the iOS delete confirmation seems to arrive out of nowhere.
    @State private var isSearchingPhotoLibrary = false

    private static let loadLimit = 1000

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Loading trash…")
                } else if let loadError {
                    ContentUnavailableView {
                        Label("Couldn't load trash", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(loadError)
                    } actions: {
                        Button("Retry", action: retry)
                    }
                } else if assets.isEmpty {
                    ContentUnavailableView {
                        Label("Trash is empty", systemImage: "trash.slash")
                    } description: {
                        Text("Nothing has been moved to the Immich trash.")
                    }
                } else {
                    grid
                }
            }
            .navigationTitle("Immich Trash")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done", action: dismiss.callAsFunction)
                        .disabled(isWorking)
                }
                if !assets.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(allSelected ? "Deselect All" : "Select All", action: toggleSelectAll)
                            .disabled(isWorking)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !assets.isEmpty {
                    actionBar
                }
            }
            .alert("Something went wrong", isPresented: $isShowingActionError) {
            } message: {
                Text(actionError ?? "")
            }
            .interactiveDismissDisabled(isWorking)
            .task(id: loadToken) { await load() }
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                ForEach(assets) { asset in
                    CleanupGridCellView(
                        asset: asset,
                        isSelected: selectedIDs.contains(asset.id),
                        caption: nil,
                        selectionTint: .accentColor,
                        client: client,
                        toggle: { toggle(asset) }
                    )
                    .dragSelectCell(id: asset.id)
                }
            }
            .padding(.horizontal, 4)
            if assets.count >= Self.loadLimit {
                Text("Showing the most recent \(Self.loadLimit.formatted()) trashed items.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding()
            }
        }
        .dragSelection(
            ids: assetIDs,
            isEnabled: !isWorking,
            autoScroll: true,
            isSelected: { selectedIDs.contains($0) },
            onPaint: setSelected
        )
    }

    /// Sits under the selection actions rather than in the toolbar, so it can't
    /// be mistaken for "Select All"; the confirmation dialog guards the mis-tap.
    private var emptyTrashButton: some View {
        Button(role: .destructive, action: confirmEmpty) {
            Label(assets.count >= Self.loadLimit ? String(localized: "Delete \(assets.count) Shown") : String(localized: "Empty Trash"),
                  systemImage: "trash.slash")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .tint(.red)
        .accessibilityIdentifier("emptyTrashButton")
        .confirmationDialog(
            emptyDialogTitle,
            isPresented: $isConfirmingEmpty,
            titleVisibility: .visible
        ) {
            Button("Delete All Permanently", role: .destructive, action: emptyTrash)
        } message: {
            Text("This cannot be undone.")
        }
    }

    private var actionBar: some View {
        VStack(spacing: 8) {
            if isSearchingPhotoLibrary {
                PhotoLibrarySearchNoticeView()
            }
            selectionActions
            // Outside the group above: emptying the bin doesn't need a selection.
            emptyTrashButton
        }
        .padding()
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        // Disable the whole bar while any restore/delete is in flight.
        .disabled(isWorking)
    }

    private var selectionActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                restoreButton
                deleteButton
            }
            VStack(spacing: 8) {
                restoreButton
                deleteButton
            }
        }
        .controlSize(.large)
        .disabled(selectedIDs.isEmpty)
    }

    private var restoreButton: some View {
        Button(action: restoreSelected) {
            Label(selectedIDs.isEmpty ? String(localized: "Restore") : String(localized: "Restore \(selectedIDs.count)"),
                  systemImage: "arrow.uturn.backward")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
    }

    private var deleteButton: some View {
        Button(role: .destructive, action: confirmDelete) {
            Label(selectedIDs.isEmpty ? String(localized: "Delete") : String(localized: "Delete \(selectedIDs.count)"),
                  systemImage: "trash.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(.red)
        .confirmationDialog(
            deleteDialogTitle,
            isPresented: $isConfirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete Permanently", role: .destructive, action: deleteSelectedPermanently)
        } message: {
            Text("This cannot be undone.")
        }
    }

    private var emptyDialogTitle: String {
        String(localized: "Permanently delete ^[\(assets.count) item](inflect: true) from Immich and this device?")
    }

    private var deleteDialogTitle: String {
        String(localized: "Permanently delete ^[\(selectedIDs.count) item](inflect: true) from Immich and this device?")
    }

    private var allSelected: Bool {
        !assets.isEmpty && selectedIDs.count == assets.count
    }

    private func toggle(_ asset: ImmichAsset) {
        if selectedIDs.contains(asset.id) {
            selectedIDs.remove(asset.id)
        } else {
            selectedIDs.insert(asset.id)
        }
    }

    private func setSelected(_ id: String, _ isSelected: Bool) {
        if isSelected {
            selectedIDs.insert(id)
        } else {
            selectedIDs.remove(id)
        }
    }

    private func toggleSelectAll() {
        selectedIDs = allSelected ? [] : Set(assetIDs)
    }

    private func retry() {
        isLoading = true
        loadError = nil
        loadToken += 1
    }

    private func load() async {
        do {
            assets = try await client.trashedAssets(limit: Self.loadLimit)
            assetIDs = assets.map(\.id)
            loadError = nil
        } catch is CancellationError {
            return
        } catch let urlError as URLError where urlError.code == .cancelled {
            return
        } catch {
            loadError = error.localizedDescription
        }
        isLoading = false
    }

    private func restoreSelected() {
        guard !isWorking else { return }
        let ids = selectedIDs
        // With their Live Photo movies: restoring only the still would leave
        // the motion part in the bin, to be purged when the trash empties.
        let serverIDs = assets.filter { ids.contains($0.id) }.idsIncludingLivePhotoPairs
        guard !serverIDs.isEmpty else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await client.restoreAssets(ids: serverIDs)
                assets.removeAll { ids.contains($0.id) }
                assetIDs = assets.map(\.id)
                selectedIDs.subtract(ids)
                onAssetsLeftTrash(ids, true)
            } catch {
                actionError = error.localizedDescription
                isShowingActionError = true
            }
        }
    }

    private func confirmDelete() {
        isConfirmingDelete = true
    }

    private func confirmEmpty() {
        isConfirmingEmpty = true
    }

    private func deleteSelectedPermanently() {
        permanentlyDelete(assets.filter { selectedIDs.contains($0.id) })
    }

    private func emptyTrash() {
        permanentlyDelete(assets)
    }

    /// Local copies go first, then the server — see `TrashPurger` for why the
    /// order matters. A failed local step doesn't abort the server delete, but
    /// does warn, because that is the case where backup can put it back.
    private func permanentlyDelete(_ toDelete: [ImmichAsset]) {
        guard !isWorking, !toDelete.isEmpty else { return }
        let ids = Set(toDelete.map(\.id))
        isWorking = true
        Task {
            defer {
                isWorking = false
                isSearchingPhotoLibrary = false
            }
            do {
                let localCopiesRemain = try await TrashPurger.permanentlyDelete(toDelete, client: client) { searching in
                    isSearchingPhotoLibrary = searching
                }
                assets.removeAll { ids.contains($0.id) }
                assetIDs = assets.map(\.id)
                selectedIDs.subtract(ids)
                onAssetsLeftTrash(ids, false)

                if localCopiesRemain {
                    actionError = String(localized: "Deleted from Immich, but the copies are still on this iPhone. If Immich's auto-backup is on, it may upload them again.")
                    isShowingActionError = true
                }
            } catch {
                actionError = error.localizedDescription
                isShowingActionError = true
            }
        }
    }
}
