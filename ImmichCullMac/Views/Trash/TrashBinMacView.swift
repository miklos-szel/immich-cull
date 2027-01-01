import SwiftUI
import AppKit

/// Browses the Immich trash: restore assets, or permanently delete them (which
/// also removes the matching local Photos item, per the app-wide rule).
/// Supports Photos-style click, ⌘-click, ⇧-click range selection, ⌘A, and ⌫.
struct TrashBinMacView: View {
    let client: ImmichClient
    /// Reports which assets left the bin and whether they were restored (vs.
    /// permanently deleted), so the caller can adjust its badge locally.
    let onAssetsLeftTrash: (_ ids: Set<String>, _ restored: Bool) -> Void

    @Environment(SettingsStore.self) private var settings
    @Environment(\.dismiss) private var dismiss

    @State private var assets: [ImmichAsset] = []
    @State private var selectedIDs: Set<String> = []
    @State private var anchorID: String?
    @State private var phase: Phase = .loading
    @State private var confirmDelete = false
    @State private var confirmEmpty = false
    @State private var actionError: String?
    @State private var isWorking = false
    @State private var isSearchingPhotoLibrary = false
    @FocusState private var gridFocused: Bool

    private enum Phase: Equatable { case loading, loaded, empty, failed(String) }
    private static let loadLimit = 1000

    var body: some View {
        VStack(spacing: 0) {
            header
            if isSearchingPhotoLibrary {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Finding these photos in your Photos library…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.bar)
            }
            Divider()
            content
        }
        .task { await load() }
        .onChange(of: confirmDelete) { _, shown in
            if !shown { gridFocused = true }
        }
        .onChange(of: confirmEmpty) { _, shown in
            if !shown { gridFocused = true }
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { actionError != nil }, set: { if !$0 { actionError = nil; gridFocused = true } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
        .confirmationDialog(deletePrompt, isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Permanently", role: .destructive) {
                let targets = assets.filter { selectedIDs.contains($0.id) }
                QuitGuard.shared.run { await permanentlyDelete(targets) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can't be undone. Matching photos are also removed from this Mac's Photos library.")
        }
        .confirmationDialog(emptyPrompt, isPresented: $confirmEmpty, titleVisibility: .visible) {
            Button("Delete All Permanently", role: .destructive) {
                let targets = assets
                QuitGuard.shared.run { await permanentlyDelete(targets) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can't be undone. Matching photos are also removed from this Mac's Photos library.")
        }
        .interactiveDismissDisabled(isWorking)
    }

    private var header: some View {
        HStack {
            Text("Immich Trash").font(.headline)
            if !selectedIDs.isEmpty {
                Text("(\(selectedIDs.count) selected)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer()
            if !assets.isEmpty {
                Button(selectedIDs.count == assets.count ? "Deselect All" : "Select All") {
                    selectedIDs = selectedIDs.count == assets.count ? [] : Set(assets.map(\.id))
                }
                Button {
                    QuitGuard.shared.run { await restore() }
                } label: {
                    Label("Restore", systemImage: "arrow.uturn.backward")
                }
                .disabled(selectedIDs.isEmpty)
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .disabled(selectedIDs.isEmpty)
                Button(role: .destructive) {
                    confirmEmpty = true
                } label: {
                    Label(assets.count >= Self.loadLimit
                          ? String(localized: "Delete \(assets.count) Shown")
                          : String(localized: "Delete All"),
                          systemImage: "trash.slash")
                }
            }
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .disabled(isWorking)
        .padding(12)
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            ProgressView("Loading trash…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't load trash", systemImage: "wifi.exclamationmark")
            } description: { Text(message) } actions: {
                Button("Retry") { Task { await load() } }
            }
        case .empty:
            ContentUnavailableView("Trash is empty", systemImage: "trash.slash",
                                   description: Text("Items you trash while culling show up here."))
        case .loaded:
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: settings.thumbnailSize), spacing: 6)], spacing: 6) {
                    ForEach(assets) { asset in
                        GridCellView(
                            asset: asset,
                            client: client,
                            apiKey: settings.apiKey,
                            state: AssetCullState(),
                            isSelected: selectedIDs.contains(asset.id),
                            isCursor: false)
                        .onTapGesture { handleClick(asset.id) }
                    }
                }
                .padding(8)
                if assets.count >= Self.loadLimit {
                    Text("Showing the most recent \(Self.loadLimit.formatted()) trashed items.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 10)
                }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($gridFocused)
            .onAppear { gridFocused = true }
            .onKeyPress(phases: .down) { handleKey($0) }
        }
    }

    private var deletePrompt: String {
        String(inflected: "Permanently delete ^[\(selectedIDs.count) item](inflect: true)?")
    }

    private var emptyPrompt: String {
        String(inflected: "Permanently delete ^[\(assets.count) item](inflect: true)?")
    }

    private func handleClick(_ id: String) {
        guard !isWorking else { return }
        gridFocused = true
        let mods = NSEvent.modifierFlags
        if mods.contains(.shift), let anchor = anchorID {
            let ids = assets.map(\.id)
            if let a = ids.firstIndex(of: anchor), let b = ids.firstIndex(of: id) {
                let range = a <= b ? a...b : b...a
                selectedIDs.formUnion(ids[range])
                return
            }
        }
        if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
        anchorID = id
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        guard !isWorking else { return .handled }
        if settings.matches(press, .selectAll) {
            selectedIDs = Set(assets.map(\.id))
            return .handled
        }
        if (press.key == .delete || press.key == .deleteForward), !selectedIDs.isEmpty {
            confirmDelete = true
            return .handled
        }
        if press.key == .escape, !selectedIDs.isEmpty {
            selectedIDs = []
            return .handled
        }
        return .ignored
    }

    // MARK: Actions

    private func load() async {
        phase = .loading
        do {
            assets = try await client.trashedAssets(limit: Self.loadLimit)
            phase = assets.isEmpty ? .empty : .loaded
        } catch is CancellationError {
            return
        } catch let urlError as URLError where urlError.code == .cancelled {
            return
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func restore() async {
        guard !isWorking else { return }
        let targets = assets.filter { selectedIDs.contains($0.id) }
        guard !targets.isEmpty else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await client.restoreAssets(ids: targets.idsIncludingLivePhotoPairs)
            finish(removing: Set(targets.map(\.id)), restored: true)
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func permanentlyDelete(_ targets: [ImmichAsset]) async {
        guard !isWorking, !targets.isEmpty else { return }
        isWorking = true
        defer {
            isWorking = false
            isSearchingPhotoLibrary = false
        }
        do {
            // Local copies go first, the same as on iOS — see TrashPurger.
            let localCopiesRemain = try await TrashPurger.permanentlyDelete(targets, client: client) { searching in
                isSearchingPhotoLibrary = searching
            }
            finish(removing: Set(targets.map(\.id)), restored: false)
            if localCopiesRemain {
                actionError = String(localized: "Deleted from Immich, but the copies are still in this Mac's Photos library. If they are backed up to Immich again, they will come back.")
            }
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func finish(removing ids: Set<String>, restored: Bool) {
        assets.removeAll { ids.contains($0.id) }
        selectedIDs.subtract(ids)
        onAssetsLeftTrash(ids, restored)
        if assets.isEmpty { phase = .empty }
    }
}
