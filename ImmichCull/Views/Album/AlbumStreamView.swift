import SwiftUI

/// Non-observable scratchpad for paging bookkeeping so page fetches never
/// trigger extra SwiftUI invalidations.
@MainActor
private final class AlbumStreamScratch {
    var seenIDs: Set<String> = []
    var loadOrder: [String: Int] = [:]
    var checkedIDs: Set<String> = []
    var albumMemberIDs: Set<String> = []
    let listGate = SerialGate()
    var loadGeneration: UInt64 = 0
}

/// Full-screen stream of assets in a selection — an album, the entire roll,
/// the not-in-any-album pile, or Screenshots — with progressive paging,
/// Photos-style drag selection, date asc/desc sort, Move to Album (searchable
/// sheet), Mark as Culled, and batch trash.
struct AlbumStreamView: View {
    let selection: AlbumSelection
    /// Albums available for quick "Move to Album" / "Add to Album" filing.
    var albums: [ImmichAlbum] = []
    /// Hands the cull request up to Home, which dismisses this grid and presents
    /// the deck — rather than stacking the deck on top of the grid.
    var onStartCull: (_ startAssetID: String?, _ filter: MediaTypeFilter) -> Void = { _, _ in }
    /// How many assets this grid moved to the trash, for Home's badge.
    var onTrashed: (Int) -> Void = { _ in }

    @Environment(SettingsStore.self) private var settings
    @Environment(StatsStore.self) private var stats
    @Environment(\.dismiss) private var dismiss

    private static let maxAssets = 5000
    private static let prefetchThreshold = 40

    @State private var allAssets: [ImmichAsset] = []
    @State private var visibleAssets: [ImmichAsset] = []
    @State private var visibleAssetIDs: [String] = []
    @State private var idToIndex: [String: Int] = [:]
    @State private var states: [String: AssetCullState] = [:]
    @State private var cursor = PageCursor()
    @State private var isLoadingMore = false
    @State private var loadMoreFailed = false
    @State private var scratch = AlbumStreamScratch()

    @State private var filter: MediaTypeFilter = .all
    @State private var hideCulled = false
    @State private var didSetInitialFilter = false
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var loadToken = 0
    @State private var selectedIDs: Set<String> = []
    @State private var isConfirmingTrash = false
    @State private var trashTargetIDs: Set<String> = []
    @State private var isShowingMovePicker = false
    @State private var moveTargetIDs: Set<String> = []
    @State private var isWorking = false
    @State private var isSearchingPhotoLibrary = false
    @State private var actionError: String?
    @State private var isShowingActionError = false
    @State private var toastMessage: String?

    private var hasMorePages: Bool { cursor.nextPage != nil }

    private var allSelected: Bool {
        !visibleAssets.isEmpty && selectedIDs.count == visibleAssets.count
    }

    private var addableAlbums: [ImmichAlbum] {
        let current = Set(selection.albumIDs ?? [])
        return albums.filter { !current.contains($0.id) }
    }

    private var configuredScreenshotsAlbum: ImmichAlbum? {
        guard selection == .screenshots, !settings.screenshotsAlbumID.isEmpty else { return nil }
        return albums.first { $0.id == settings.screenshotsAlbumID }
    }

    private var moveActionTitle: String {
        if case .entireLibrary = selection { return String(localized: "Add to Album") }
        return String(localized: "Move to Album")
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
                    if hasMorePages && allAssets.count < Self.maxAssets && loadMoreFailed {
                        ContentUnavailableView {
                            Label("Couldn't load photos", systemImage: "wifi.exclamationmark")
                        } actions: {
                            Button("Retry") { Task { await loadNextPage() } }
                        }
                    } else if hasMorePages && allAssets.count < Self.maxAssets {
                        ProgressView("Loading more…")
                            .task(id: allAssets.count) { await loadNextPage() }
                    } else {
                        ContentUnavailableView {
                            Label("Nothing here", systemImage: filter.systemImage)
                        } description: {
                            Text(emptyDescription)
                        }
                    }
                } else if let client {
                    grid(client: client)
                }
            }
            .navigationTitle(selection.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: dismiss.callAsFunction) {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close grid")
                    .accessibilityIdentifier("albumStreamDone")
                    .disabled(isWorking)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cull", systemImage: "rectangle.portrait.on.rectangle.portrait.angled") {
                        startCulling(from: selectedIDs.count == 1 ? selectedIDs.first : nil)
                    }
                    .accessibilityIdentifier("albumStreamCull")
                    .disabled(visibleAssets.isEmpty || isWorking)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    MediaFilterToolbarButton(
                        filter: filter,
                        select: { filter = $0 },
                        offersCulled: settings.reOfferChecked,
                        setOffersCulled: { settings.reOfferChecked = $0 },
                        hideCulledInGrid: $hideCulled,
                        order: Binding(
                            get: { settings.order },
                            set: { settings.order = $0 }
                        )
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
            .sheet(isPresented: $isShowingMovePicker) {
                AlbumPickerSheetView(
                    title: moveActionTitle,
                    albums: addableAlbums,
                    recentAlbumIDs: settings.recentAlbumIDs,
                    onSelect: { album in
                        let targets = moveTargetIDs
                        moveTargetIDs = []
                        move(targets, to: album)
                    }
                )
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
            .onChange(of: filter) {
                recomputeVisibleAssets()
                loadMoreIfSparse()
            }
            .onChange(of: hideCulled) {
                recomputeVisibleAssets()
                loadMoreIfSparse()
            }
            .task(id: "\(selection.id)|\(loadToken)|\(settings.order.rawValue)") { await load() }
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
                    .onAppear { loadMoreIfNearEnd(assetID: asset.id) }
                    .contextMenu { cellContextMenu(for: asset) }
                }
            }
            .padding(.horizontal, 4)
            if hasMorePages && allAssets.count < Self.maxAssets {
                if isLoadingMore {
                    ProgressView()
                        .padding()
                } else {
                    Button("Load More") {
                        Task { await loadNextPage() }
                    }
                    .font(.footnote)
                    .padding()
                }
            } else if allAssets.count >= Self.maxAssets {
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
        if let target = configuredScreenshotsAlbum {
            Button("Move to \(target.displayName)", systemImage: "folder.badge.plus") {
                move(targets, to: target)
            }
        }
        if !addableAlbums.isEmpty {
            Button("\(moveActionTitle)…", systemImage: "rectangle.stack.badge.plus") {
                moveTargetIDs = targets
                isShowingMovePicker = true
            }
        }
        Button("Mark as Culled", systemImage: "checkmark.circle") {
            markAsCulled(targets)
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
                    if let target = configuredScreenshotsAlbum {
                        Button {
                            move(selectedIDs, to: target)
                        } label: {
                            Label(target.displayName, systemImage: "folder.badge.plus")
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .disabled(isWorking)
                    }
                    Menu {
                        if !addableAlbums.isEmpty {
                            Button("\(moveActionTitle)…", systemImage: "rectangle.stack.badge.plus") {
                                moveTargetIDs = selectedIDs
                                isShowingMovePicker = true
                            }
                        }
                        let allFav = selectedIDs.allSatisfy { states[$0]?.isFavorite == true }
                        Button(allFav ? "Unfavorite" : "Favorite", systemImage: allFav ? "heart.slash" : "heart") {
                            setFavorite(!allFav, for: selectedIDs)
                        }
                        Button("Mark as Culled", systemImage: "checkmark.circle") {
                            markAsCulled(selectedIDs)
                        }
                    } label: {
                        Label("Actions", systemImage: "ellipsis.circle")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(isWorking)

                    Button(role: .destructive) {
                        requestTrash(selectedIDs)
                    } label: {
                        Label("Move \(selectedIDs.count) to Trash", systemImage: "trash")
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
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
        idToIndex = Dictionary(uniqueKeysWithValues: visibleAssetIDs.enumerated().map { ($1, $0) })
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
        if settings.skipTrashConfirmation {
            trashTargets()
        } else {
            isConfirmingTrash = true
        }
    }

    private func retry() {
        isLoading = true
        loadError = nil
        loadToken += 1
    }

    // MARK: Progressive paging

    private func load() async {
        if !didSetInitialFilter {
            filter = settings.mediaFilter
            didSetInitialFilter = true
        }
        guard let client = settings.client else {
            loadError = String(localized: "Not connected to a server.")
            isLoading = false
            return
        }
        scratch.loadGeneration &+= 1
        let generation = scratch.loadGeneration
        isLoading = true
        loadError = nil
        allAssets = []
        visibleAssets = []
        visibleAssetIDs = []
        idToIndex = [:]
        states = [:]
        scratch.loadOrder = [:]
        scratch.seenIDs = []
        scratch.checkedIDs = []
        scratch.albumMemberIDs = []
        cursor = PageCursor()
        loadMoreFailed = false
        isLoadingMore = false
        selectedIDs = []

        do {
            try await fetchPage(client: client, generation: generation)
            var pagesFetched = 1
            while allAssets.isEmpty, hasMorePages, pagesFetched < 20,
                  scratch.loadGeneration == generation {
                try Task.checkCancellation()
                try await fetchPage(client: client, generation: generation)
                pagesFetched += 1
            }
            guard scratch.loadGeneration == generation else { return }
            isLoading = false
            await seedStates(client: client, generation: generation)
        } catch is CancellationError {
            return
        } catch let urlError as URLError where urlError.code == .cancelled {
            return
        } catch {
            guard scratch.loadGeneration == generation else { return }
            loadError = error.localizedDescription
            isLoading = false
        }
    }

    private func loadMoreIfNearEnd(assetID: String) {
        guard !isLoadingMore,
              hasMorePages,
              allAssets.count < Self.maxAssets,
              let idx = idToIndex[assetID],
              idx >= visibleAssets.count - Self.prefetchThreshold else { return }
        Task { await loadNextPage() }
    }

    private func loadMoreIfSparse() {
        guard !isLoading,
              !isLoadingMore,
              hasMorePages,
              allAssets.count < Self.maxAssets,
              visibleAssets.count < Self.prefetchThreshold else { return }
        Task { await loadNextPage() }
    }

    private func loadNextPage() async {
        guard !isLoadingMore, hasMorePages, allAssets.count < Self.maxAssets,
              let client = settings.client else { return }
        let generation = scratch.loadGeneration
        isLoadingMore = true
        loadMoreFailed = false
        defer { isLoadingMore = false }
        let beforeVisible = visibleAssets.count
        do {
            while hasMorePages,
                  allAssets.count < Self.maxAssets,
                  scratch.loadGeneration == generation {
                try Task.checkCancellation()
                try await fetchPage(client: client, generation: generation)
                if visibleAssets.count > beforeVisible { break }
                await Task.yield()
            }
        } catch {
            if !Task.isCancelled { loadMoreFailed = true }
        }
    }

    private func fetchPage(client: ImmichClient, generation: UInt64) async throws {
        try await scratch.listGate.run {
            guard scratch.loadGeneration == generation, let page = cursor.nextPage else { return }
            try await readPage(page, client: client, generation: generation)
        }
    }

    private func readPage(_ page: Int, client: ImmichClient, generation: UInt64) async throws {
        let result = try await client.searchAssets(
            page: page, size: ImmichClient.pageSize, order: settings.order.apiValue,
            albumIDs: selection.albumIDs, tagIDs: nil,
            isNotInAlbum: selection.isNotInAlbum ? true : nil,
            visibility: "timeline", withExif: selection.needsExif
        )
        try Task.checkCancellation()
        guard scratch.loadGeneration == generation else { return }
        let remainingBudget = max(0, Self.maxAssets - allAssets.count)
        var added: [ImmichAsset] = []
        added.reserveCapacity(min(result.assets.items.count, remainingBudget))
        for item in result.assets.items where selection.includesAsset(item) && scratch.seenIDs.insert(item.id).inserted {
            added.append(item)
            if added.count >= remainingBudget { break }
        }
        let baseIndex = allAssets.count
        for (offset, asset) in added.enumerated() {
            scratch.loadOrder[asset.id] = baseIndex + offset
        }
        allAssets += added
        if !scratch.checkedIDs.isEmpty || !scratch.albumMemberIDs.isEmpty || added.contains(where: { $0.isFavorite == true }) {
            let pageStates = AssetStateSeeder.states(
                for: added,
                checkedIDs: scratch.checkedIDs,
                albumMemberIDs: scratch.albumMemberIDs
            )
            var updated = states
            updated.merge(pageStates) { _, new in new }
            states = updated
        }
        if allAssets.count < Self.maxAssets {
            cursor.finish(page: page, serverHasMore: result.hasMore(after: page))
        }
        recomputeVisibleAssets()
    }

    private func shrinkingList(by count: Int, _ work: @MainActor () async throws -> Void) async throws {
        try await scratch.listGate.run {
            defer { cursor.itemsRemoved(count) }
            try await work()
        }
    }

    /// The same badges, by the same rules, as the deck — album membership included.
    private func seedStates(client: ImmichClient, generation: UInt64) async {
        let tagValues = settings.checkedTagNames + [settings.markTagName]
        let destAlbumID = (selection == .screenshots && !settings.screenshotsAlbumID.isEmpty)
            ? settings.screenshotsAlbumID
            : settings.destinationAlbumID
        let albumIDs = selection.albumIDs
        let notInAlbum = selection.isNotInAlbum ? true : nil
        let (checked, members) = await Task.detached(priority: .utility) { () -> (Set<String>?, Set<String>) in
            async let checkedTask = try? AssetStateSeeder.checkedIDs(
                client: client, tagValues: tagValues, albumIDs: albumIDs, isNotInAlbum: notInAlbum
            )
            async let membersTask = try? AssetStateSeeder.albumMemberIDs(client: client, albumID: destAlbumID)
            return await (checkedTask, membersTask ?? [])
        }.value
        guard !Task.isCancelled, scratch.loadGeneration == generation else { return }
        if checked == nil {
            toastMessage = String(localized: "Couldn't check which photos are culled.")
        }
        scratch.checkedIDs = checked ?? []
        scratch.albumMemberIDs = members
        states = AssetStateSeeder.states(for: allAssets, checkedIDs: checked ?? [], albumMemberIDs: members)
        if hideCulled {
            recomputeVisibleAssets()
            loadMoreIfSparse()
        }
    }

    // MARK: Actions

    private func move(_ targetIDs: Set<String>, to album: ImmichAlbum) {
        guard !isWorking, let client = settings.client else { return }
        let ids = visibleAssets.filter { targetIDs.contains($0.id) }.map(\.id)
        guard !ids.isEmpty else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                var change = AlbumChange()
                if case .entireLibrary = selection {
                    change = try await client.addAssets(toAlbum: album.id, ids: ids)
                } else {
                    try await shrinkingList(by: ids.count) {
                        change = try await client.moveAssets(ids: ids, toAlbum: album.id,
                                                             fromAlbums: selection.albumIDs ?? [])
                    }
                }
                try change.throwIfNoneApplied()
                settings.recordRecentAlbum(album.id)
                let movedSet = change.applied
                if case .entireLibrary = selection {
                    if album.id == settings.destinationAlbumID {
                        for id in movedSet { states[id, default: AssetCullState()].isInDestinationAlbum = true }
                    }
                    selectedIDs.subtract(movedSet)
                    toastMessage = String(localized: "Added \(String(inflected: "^[\(movedSet.count) item](inflect: true)")) to \(album.displayName)")
                } else {
                    allAssets.removeAll { movedSet.contains($0.id) }
                    recomputeVisibleAssets()
                    selectedIDs.subtract(movedSet)
                    loadMoreIfSparse()
                    toastMessage = String(localized: "Moved \(String(inflected: "^[\(movedSet.count) item](inflect: true)")) to \(album.displayName)")
                }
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

    private func markAsCulled(_ targetIDs: Set<String>) {
        guard !isWorking, let client = settings.client else { return }
        let ids = visibleAssets.filter { targetIDs.contains($0.id) }.map(\.id)
        guard !ids.isEmpty else { return }
        let tagName = settings.markTagName
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let tag = try await client.upsertTag(value: tagName)
                try await client.tagAssets(tagID: tag.id, assetIDs: ids)
                scratch.checkedIDs.formUnion(ids)
                for id in ids { states[id, default: AssetCullState()].isChecked = true }
                if hideCulled {
                    recomputeVisibleAssets()
                    loadMoreIfSparse()
                }
                selectedIDs.subtract(ids)
                toastMessage = String(localized: "Marked \(String(inflected: "^[\(ids.count) item](inflect: true)")) as \(tagName)")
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
        let generation = scratch.loadGeneration
        allAssets.removeAll { ids.contains($0.id) }
        recomputeVisibleAssets()
        selectedIDs.subtract(ids)
        stats.recordTrashed(count: targets.count)
        loadMoreIfSparse()
        isWorking = true
        Task {
            defer {
                isWorking = false
                isSearchingPhotoLibrary = false
            }
            do {
                try await shrinkingList(by: targets.count) {
                    try await client.trashAssets(ids: targets.idsIncludingLivePhotoPairs)
                }
                onTrashed(targets.count)
                if alsoDeleteLocally {
                    _ = await TrashPurger.deleteLocalCopies(of: targets) { searching in
                        isSearchingPhotoLibrary = searching
                    }
                }
            } catch {
                stats.recordTrashed(count: -targets.count)
                actionError = error.localizedDescription
                isShowingActionError = true
                guard scratch.loadGeneration == generation else { return }
                let present = Set(allAssets.map(\.id))
                allAssets = (allAssets + targets.filter { !present.contains($0.id) })
                    .sorted { (scratch.loadOrder[$0.id] ?? .max) < (scratch.loadOrder[$1.id] ?? .max) }
                recomputeVisibleAssets()
            }
        }
    }
}
