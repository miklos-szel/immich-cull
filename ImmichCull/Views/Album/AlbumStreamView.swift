import SwiftUI

/// Full-screen stream of every asset in a selection — an album, the entire roll,
/// or the not-in-any-album pile — as one long lazy grid (no pagination). Press
/// and drag paints a multi-selection Photos-style, auto-scrolling at the edges;
/// the selection can be moved to the Immich trash. The media type shown is
/// switchable at the top. A body tap selects a photo; the corner cull icon (or
/// the toolbar "Cull") opens the per-image culler.
struct AlbumStreamView: View {
    let selection: AlbumSelection
    /// Albums available for quick "Add to Album" filing.
    var albums: [ImmichAlbum] = []
    /// Hands the cull request up to Home, which dismisses this grid and presents
    /// the deck — rather than stacking the deck on top of the grid, which leaves
    /// the grid's toolbar (Select All, etc.) colliding with the deck's.
    /// Also hands over this grid's media filter, so the deck's run contains
    /// the photo it was started from.
    var onStartCull: (_ startAssetID: String?, _ filter: MediaTypeFilter) -> Void = { _, _ in }
    /// How many assets this grid moved to the trash, for Home's badge.
    var onTrashed: (Int) -> Void = { _ in }

    @Environment(SettingsStore.self) private var settings
    @Environment(StatsStore.self) private var stats
    @Environment(\.dismiss) private var dismiss

    private static let maxAssets = 5000

    /// Both media types are held so switching the filter is a local operation.
    @State private var allAssets: [ImmichAsset] = []
    /// Cached filtered slice + ID list so drag-selection updates don't refilter
    /// 5,000 items or allocate 5,000-element arrays on every painted cell.
    @State private var visibleAssets: [ImmichAsset] = []
    @State private var visibleAssetIDs: [String] = []
    /// Favourite / culled state per asset, for the badges.
    @State private var states: [String: AssetCullState] = [:]
    @State private var filter: MediaTypeFilter = .all
    @State private var hideCulled = false
    @State private var didSetInitialFilter = false
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var loadToken = 0
    @State private var selectedIDs: Set<String> = []
    @State private var isConfirmingTrash = false
    @State private var trashTargetIDs: Set<String> = []
    @State private var isWorking = false
    @State private var isSearchingPhotoLibrary = false
    @State private var actionError: String?
    @State private var isShowingActionError = false
    @State private var toastMessage: String?

    private var allSelected: Bool {
        !visibleAssets.isEmpty && selectedIDs.count == visibleAssets.count
    }

    private var addableAlbums: [ImmichAlbum] {
        let current = Set(selection.albumIDs ?? [])
        return albums.filter { !current.contains($0.id) }
    }

    var body: some View {
        let client = settings.client
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Loading…")
                } else if let loadError {
                    ContentUnavailableView {
                        Label("Couldn't load photos", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(loadError)
                    } actions: {
                        Button("Retry", action: retry)
                    }
                } else if visibleAssets.isEmpty {
                    ContentUnavailableView {
                        Label("Nothing here", systemImage: filter.systemImage)
                    } description: {
                        Text(emptyDescription)
                    }
                } else if let client {
                    grid(client: client)
                }
            }
            .navigationTitle(selection.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    // An X with a distinct label, not "Done": CullView (and its
                    // trash bin) present *over* this view, so a shared "Done"/
                    // "Close" label would make every query for theirs ambiguous.
                    Button(action: dismiss.callAsFunction) {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close grid")
                    .accessibilityIdentifier("albumStreamDone")
                    .disabled(isWorking)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    // Select exactly one photo to start there; otherwise start
                    // from the first.
                    Button("Cull", systemImage: "rectangle.portrait.on.rectangle.portrait.angled") {
                        startCulling(from: selectedIDs.count == 1 ? selectedIDs.first : nil)
                    }
                    .accessibilityIdentifier("albumStreamCull")
                    .disabled(visibleAssets.isEmpty || isWorking)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    // The grid shows everything unless "Hide Already-Culled" is
                    // on; "Offer Already-Culled Photos" decides what a deck
                    // started here offers.
                    MediaFilterToolbarButton(
                        filter: filter,
                        select: { filter = $0 },
                        offersCulled: settings.reOfferChecked,
                        setOffersCulled: { settings.reOfferChecked = $0 },
                        hideCulledInGrid: $hideCulled
                    )
                    .disabled(isWorking)
                }
                if !visibleAssets.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(allSelected ? "Deselect All" : "Select All", action: toggleSelectAll)
                            .disabled(isWorking)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !selectedIDs.isEmpty || isSearchingPhotoLibrary {
                    bottomBar
                }
            }
            .overlay(alignment: .top) {
                if let toastMessage {
                    Text(toastMessage)
                        .font(.subheadline)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.thinMaterial, in: .capsule)
                        .shadow(radius: 4)
                        .padding(.top, 8)
                        .task(id: toastMessage) {
                            try? await Task.sleep(for: .seconds(2))
                            guard !Task.isCancelled else { return }
                            withAnimation { self.toastMessage = nil }
                        }
                }
            }
            .alert("Something went wrong", isPresented: $isShowingActionError) {
            } message: {
                Text(actionError ?? "")
            }
            .confirmationDialog(
                trashDialogTitle,
                isPresented: $isConfirmingTrash,
                titleVisibility: .visible
            ) {
                Button("Move to Trash", role: .destructive, action: trashTargets)
            }
            .interactiveDismissDisabled(isWorking)
            // Drop any now-hidden assets from the selection so they can't inflate
            // the count, force `allSelected`, or get trashed after a filter switch.
            .onChange(of: filter) { recomputeVisibleAssets() }
            .onChange(of: hideCulled) { recomputeVisibleAssets() }
            .task(id: loadToken) { await load() }
        }
    }

    private var emptyDescription: String {
        if hideCulled && !allAssets.isEmpty {
            return String(localized: "Everything matching this filter is already culled.")
        }
        return String(localized: "No \(filter.label.lowercased()) here.")
    }

    private func grid(client: ImmichClient) -> some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                ForEach(visibleAssets) { asset in
                    CleanupGridCellView(
                        asset: asset,
                        isSelected: selectedIDs.contains(asset.id),
                        caption: nil,
                        state: states[asset.id] ?? AssetCullState(),
                        selectionTint: .accentColor,
                        client: client,
                        toggle: { toggle(asset) }
                    )
                    .dragSelectCell(id: asset.id)
                    .contextMenu { cellContextMenu(for: asset) }
                }
            }
            .padding(.horizontal, 4)
            if allAssets.count >= Self.maxAssets {
                Text("Showing the first \(Self.maxAssets.formatted()) items.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding()
            }
        }
        .dragSelection(
            ids: visibleAssetIDs,
            isEnabled: !isWorking,
            autoScroll: true,
            isSelected: { selectedIDs.contains($0) },
            onPaint: setSelected
        )
    }

    @ViewBuilder
    private func cellContextMenu(for asset: ImmichAsset) -> some View {
        let targets = selectedIDs.contains(asset.id) ? selectedIDs : [asset.id]
        Button("Cull from Here", systemImage: "rectangle.portrait.on.rectangle.portrait.angled") {
            startCulling(from: asset.id)
        }
        let isFav = states[asset.id]?.isFavorite ?? false
        Button(isFav ? "Unfavorite" : "Favorite", systemImage: isFav ? "heart.slash" : "heart") {
            setFavorite(!isFav, for: targets)
        }
        if !addableAlbums.isEmpty {
            Menu("Add to Album", systemImage: "rectangle.stack.badge.plus") {
                ForEach(addableAlbums) { album in
                    Button(album.displayName) { add(targets, to: album) }
                }
            }
        }
        Divider()
        Button("Move to Trash", systemImage: "trash", role: .destructive) {
            requestTrash(targets)
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if isSearchingPhotoLibrary {
                PhotoLibrarySearchNoticeView()
            }
            if !selectedIDs.isEmpty {
                HStack(spacing: 10) {
                    if !addableAlbums.isEmpty {
                        Menu {
                            ForEach(addableAlbums) { album in
                                Button(album.displayName) { add(selectedIDs, to: album) }
                            }
                        } label: {
                            Label("Album", systemImage: "rectangle.stack.badge.plus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .disabled(isWorking)
                    }
                    Button(role: .destructive) {
                        requestTrash(selectedIDs)
                    } label: {
                        Label("Move \(selectedIDs.count) to Trash", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(isWorking)
                }
            }
        }
        .padding()
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var trashDialogTitle: String {
        String(inflected: "Move ^[\(trashTargetIDs.count) item](inflect: true) to the Immich trash?")
    }

    private func recomputeVisibleAssets() {
        visibleAssets = allAssets.filter { asset in
            guard filter.includes(asset.type) else { return false }
            if hideCulled, states[asset.id]?.isChecked == true { return false }
            return true
        }
        visibleAssetIDs = visibleAssets.map(\.id)
        selectedIDs.formIntersection(visibleAssetIDs)
    }

    private func toggle(_ asset: ImmichAsset) {
        guard !isWorking else { return }
        if selectedIDs.contains(asset.id) {
            selectedIDs.remove(asset.id)
        } else {
            selectedIDs.insert(asset.id)
        }
    }

    private func setSelected(_ id: String, _ isSelected: Bool) {
        guard !isWorking else { return }
        if isSelected {
            selectedIDs.insert(id)
        } else {
            selectedIDs.remove(id)
        }
    }

    private func toggleSelectAll() {
        selectedIDs = allSelected ? [] : Set(visibleAssetIDs)
    }

    private func startCulling(from assetID: String?) {
        onStartCull(assetID, filter)
        dismiss()
    }

    private func requestTrash(_ ids: Set<String>) {
        guard !ids.isEmpty, !isWorking else { return }
        trashTargetIDs = ids
        isConfirmingTrash = true
    }

    private func retry() {
        isLoading = true
        loadError = nil
        loadToken += 1
    }

    private func load() async {
        if !didSetInitialFilter {
            filter = settings.mediaFilter
            didSetInitialFilter = true
        }
        guard isLoading else { return }
        guard let client = settings.client else {
            loadError = String(localized: "Not connected to a server.")
            isLoading = false
            return
        }
        do {
            allAssets = try await client.fetchAssets(
                albumIDs: selection.albumIDs, tagIDs: nil, order: settings.order.apiValue,
                limit: Self.maxAssets, isNotInAlbum: selection.isNotInAlbum ? true : nil,
                visibility: "timeline", withExif: false
            )
            recomputeVisibleAssets()
        } catch is CancellationError {
            return
        } catch let urlError as URLError where urlError.code == .cancelled {
            return
        } catch {
            loadError = error.localizedDescription
            isLoading = false
            return
        }
        // Show the grid immediately; the culled/favourite badges fill in after,
        // so a slow tag lookup on a big library doesn't hold up the photos.
        isLoading = false
        await seedStates(client: client)
    }

    /// The same badges, by the same rules, as the deck — album membership included.
    private func seedStates(client: ImmichClient) async {
        let seeded = await AssetStateSeeder.seed(allAssets, client: client, settings: settings, selection: selection)
        states = seeded.states
        if !seeded.culledKnown, !Task.isCancelled {
            toastMessage = String(localized: "Couldn't check which photos are culled.")
        }
        if hideCulled { recomputeVisibleAssets() }
    }

    private func add(_ targetIDs: Set<String>, to album: ImmichAlbum) {
        guard !isWorking, let client = settings.client else { return }
        let ids = visibleAssets.filter { targetIDs.contains($0.id) }.map(\.id)
        guard !ids.isEmpty else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let change = try await client.addAssets(toAlbum: album.id, ids: ids)
                try change.throwIfNoneApplied()
                if album.id == settings.destinationAlbumID {
                    for id in change.applied { states[id, default: AssetCullState()].isInDestinationAlbum = true }
                }
                // Refused photos stay selected.
                selectedIDs.subtract(change.applied)
                toastMessage = String(localized: "Added \(change.applied.count) to \(album.displayName)")
                if let message = change.failureMessage {
                    actionError = message
                    isShowingActionError = true
                }
            } catch {
                actionError = error.localizedDescription
                isShowingActionError = true
            }
        }
    }

    private func setFavorite(_ favorite: Bool, for targetIDs: Set<String>) {
        guard !isWorking, let client = settings.client else { return }
        let ids = visibleAssets.filter { targetIDs.contains($0.id) }.map(\.id)
        guard !ids.isEmpty else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await client.setFavorite(ids: ids, isFavorite: favorite)
                for id in ids { states[id, default: AssetCullState()].isFavorite = favorite }
                toastMessage = favorite
                    ? String(inflected: "Favorited ^[\(ids.count) item](inflect: true)")
                    : String(inflected: "Unfavorited ^[\(ids.count) item](inflect: true)")
            } catch {
                actionError = error.localizedDescription
                isShowingActionError = true
            }
        }
    }

    private func trashTargets() {
        guard !isWorking, let client = settings.client else { return }
        let ids = trashTargetIDs
        trashTargetIDs = []
        let targets = allAssets.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return }
        let alsoDeleteLocally = settings.alsoDeleteFromPhotos
        isWorking = true
        Task {
            defer {
                isWorking = false
                isSearchingPhotoLibrary = false
            }
            do {
                // Include any paired Live Photo movies so they're trashed with the still.
                try await client.trashAssets(ids: targets.idsIncludingLivePhotoPairs)
                stats.recordTrashed(count: targets.count)
                allAssets.removeAll { ids.contains($0.id) }
                recomputeVisibleAssets()
                selectedIDs.subtract(ids)
                onTrashed(targets.count)
                // Same rule as the deck: trashing also removes the local copy.
                if alsoDeleteLocally {
                    _ = await TrashPurger.deleteLocalCopies(of: targets) { searching in
                        isSearchingPhotoLibrary = searching
                    }
                }
            } catch {
                actionError = error.localizedDescription
                isShowingActionError = true
            }
        }
    }
}
