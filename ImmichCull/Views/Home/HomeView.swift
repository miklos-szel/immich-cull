import SwiftUI

struct HomeView: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.scenePhase) private var scenePhase
    @State private var albums: [ImmichAlbum] = []
    @State private var loadError: String?
    @State private var isLoading = true
    /// The selection whose full-screen stream is open, if any. Every row —
    /// entire roll, not-in-album, or an album — opens one; culling is launched
    /// from inside it.
    @State private var streamSelection: AlbumSelection?
    /// Set while a stream is dismissing to hand off into the deck; the stream's
    /// `onDismiss` then promotes it to `cullRequest`. Presenting the deck only
    /// after the grid has fully dismissed avoids stacking two covers at once.
    @State private var pendingCull: CullRequest?
    @State private var cullRequest: CullRequest?
    @State private var isShowingSettings = false
    @State private var isShowingAbout = false
    @State private var isShowingTrashBin = false
    @State private var trashCount = 0
    @State private var albumSearch = ""
    @State private var loadToken = 0
    @State private var wasBackgrounded = false
    /// Cleanup screens are pushed onto this path; emptying it means we're back
    /// on Home, which is one of the points where album counts may be stale.
    @State private var cleanupPath: [CleanupRoute] = []
    @State private var toolSessions = ToolSessions()

    var body: some View {
        NavigationStack(path: $cleanupPath) {
            Group {
                if let loadError, albums.isEmpty {
                    ContentUnavailableView {
                        Label("Couldn't load albums", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(loadError)
                    } actions: {
                        Button("Retry", action: reload)
                    }
                } else if isLoading {
                    ProgressView("Loading albums…")
                } else {
                    albumList
                }
            }
            // No title: the app's own name tells you nothing you don't already
            // know, and an inline empty title lets the bar collapse to the
            // toolbar buttons instead of reserving a large-title header.
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: showAbout) {
                        Image("Logo")
                            .resizable()
                            .scaledToFit()
                            .frame(height: 28)
                            .clipShape(.rect(cornerRadius: 6))
                    }
                    .accessibilityLabel("About immich-cull")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    TrashBinToolbarButton(
                        count: trashCount,
                        identifier: "homeTrashBinButton",
                        action: showTrashBin
                    )
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape", action: showSettings)
                }
            }
            // Anything that can trash assets or change album membership
            // refreshes the list on the way back, so counts stay truthful.
            .sheet(isPresented: $isShowingSettings, onDismiss: refreshHome) {
                SettingsView()
            }
            .sheet(isPresented: $isShowingAbout) {
                AboutView()
            }
            .sheet(isPresented: $isShowingTrashBin, onDismiss: refreshAlbums) {
                if let client = settings.client {
                    // The badge drops locally rather than by refetching: Immich's
                    // statistics endpoint lags writes, so an immediate re-read
                    // would report the pre-restore total.
                    TrashBinView(client: client) { ids, _ in
                        trashCount = max(0, trashCount - ids.count)
                    }
                }
            }
            .fullScreenCover(item: $streamSelection, onDismiss: onStreamDismissed) { selection in
                AlbumStreamView(selection: selection, albums: displayAlbums, onStartCull: { startID, filter in
                    pendingCull = CullRequest(selection: selection, startAssetID: startID, mediaFilter: filter)
                }, onTrashed: { count in
                    trashCount += count
                })
            }
            // The trash badge moves by what the deck reports rather than by a
            // statistics re-read, which would lag the writes it just made.
            .fullScreenCover(item: $cullRequest, onDismiss: refreshAlbums) { request in
                CullView(selection: request.selection, startAssetID: request.startAssetID,
                         mediaFilter: request.mediaFilter, albums: displayAlbums) { trashDelta in
                    trashCount = max(0, trashCount + trashDelta)
                }
            }
            .navigationDestination(for: CleanupRoute.self) { route in
                CleanupDestinationView(route: route, toolSessions: toolSessions, albums: displayAlbums) { trashed in
                    trashCount += trashed
                    refreshAlbums()
                }
            }
            .onChange(of: cleanupPath) { _, path in
                if path.isEmpty { refreshHome() }
            }
            // Catches edits made elsewhere (e.g. the Immich web UI), but only
            // when returning from background with Home visible — not after
            // dismissing a system Photos delete prompt, where statistics lag.
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    wasBackgrounded = true
                } else if phase == .active, wasBackgrounded {
                    wasBackgrounded = false
                    let homeVisible = streamSelection == nil && cullRequest == nil
                        && !isShowingTrashBin && !isShowingSettings
                    if homeVisible {
                        refreshHome()
                    }
                }
            }
            .task(id: loadToken) {
                async let albumsTask: Void = loadAlbums()
                async let trashTask: Void = refreshTrashCount()
                _ = await (albumsTask, trashTask)
            }
        }
    }

    private var albumList: some View {
        List {
            let client = settings.client
            let query = albumSearch.trimmingCharacters(in: .whitespacesAndNewlines)
            if query.isEmpty {
                Section {
                    EntireRollRowView(open: { streamSelection = .entireLibrary })
                    NotInAnyAlbumRowView(open: { streamSelection = .notInAnyAlbum })
                }
                Section("Tools") {
                    NavigationLink(value: CleanupRoute.similarPhotos) {
                        Label(SimilarGroupingMode.similarShots.title,
                              systemImage: SimilarGroupingMode.similarShots.systemImage)
                    }
                    NavigationLink(value: CleanupRoute.duplicates) {
                        Label(SimilarGroupingMode.duplicates.title,
                              systemImage: SimilarGroupingMode.duplicates.systemImage)
                    }
                    NavigationLink(value: CleanupRoute.badPhotos) {
                        Label("Bad Photos", systemImage: "photo.badge.exclamationmark")
                    }
                    Button {
                        streamSelection = .screenshots
                    } label: {
                        HStack {
                            Label("Screenshots", systemImage: "camera.viewfinder")
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundStyle(.tertiary)
                                .font(.footnote.weight(.semibold))
                                .accessibilityHidden(true)
                        }
                    }
                    NavigationLink(value: CleanupRoute.bills) {
                        Label("Bills & Invoices", systemImage: "doc.text.viewfinder")
                    }
                }
            }
            Section {
                ForEach(filteredAlbums) { album in
                    AlbumRowView(
                        album: album,
                        thumbnailURL: thumbnailURL(for: album, client: client),
                        apiKey: settings.apiKey,
                        open: { streamSelection = .albums([album]) }
                    )
                }
            } header: {
                HStack {
                    Text("Albums")
                    Spacer()
                    Menu {
                        Picker("Sort Albums", selection: Binding(
                            get: { settings.albumSortOrder },
                            set: { settings.albumSortOrder = $0 }
                        )) {
                            ForEach(AlbumSortOrder.allCases) { option in
                                Label(option.label, systemImage: option.systemImage).tag(option)
                            }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.arrow.down")
                            Text(settings.albumSortOrder.shortLabel)
                        }
                        .font(.caption.weight(.medium))
                        .textCase(nil)
                    }
                    .accessibilityLabel("Sort albums, \(settings.albumSortOrder.label)")
                }
            } footer: {
                if albums.isEmpty {
                    Text("No albums on this server. You can still cull the entire library.")
                } else if filteredAlbums.isEmpty {
                    Text("No albums match “\(query)”.")
                }
            }
        }
        .searchable(text: $albumSearch, prompt: "Search albums")
        .refreshable {
            async let albumsTask: Void = loadAlbums()
            async let trashTask: Void = refreshTrashCount()
            _ = await (albumsTask, trashTask)
        }
    }

    private var displayAlbums: [ImmichAlbum] {
        albums.sorted(by: settings.albumSortOrder)
    }

    private var filteredAlbums: [ImmichAlbum] {
        let query = albumSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return displayAlbums }
        return displayAlbums.filter { $0.displayName.localizedCaseInsensitiveContains(query) }
    }

    private func thumbnailURL(for album: ImmichAlbum, client: ImmichClient?) -> URL? {
        guard let client, let assetID = album.albumThumbnailAssetId else { return nil }
        return client.thumbnailURL(assetID: assetID, size: "thumbnail")
    }

    /// After the grid closes, refresh Home and, if the close was a hand-off into
    /// culling, present the deck now that no other cover is on screen.
    private func onStreamDismissed() {
        refreshAlbums()
        if let pendingCull {
            cullRequest = pendingCull
            self.pendingCull = nil
        }
    }

    private func showSettings() {
        isShowingSettings = true
    }

    private func showAbout() {
        isShowingAbout = true
    }

    private func showTrashBin() {
        isShowingTrashBin = true
    }

    private func reload() {
        isLoading = true
        loadError = nil
        loadToken += 1
    }

    /// Silent reload — no spinner, since the list is already on screen.
    private func refreshAlbums() {
        Task { await loadAlbums() }
    }

    private func refreshHome() {
        Task {
            async let albumsTask: Void = loadAlbums()
            async let trashTask: Void = refreshTrashCount()
            _ = await (albumsTask, trashTask)
        }
    }

    /// Only where no local write just happened (launch, returning to the app,
    /// Settings): after the bin, the deck, or a grid trash, the badge is moved
    /// locally, since the lagging statistics endpoint would report the old total.
    private func refreshTrashCount() async {
        guard let client = settings.client else { return }
        if let stats = try? await client.trashStatistics() {
            trashCount = stats.total
        }
    }

    private func loadAlbums() async {
        guard let client = settings.client else {
            isLoading = false
            return
        }
        do {
            albums = try await client.albums()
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
}

/// A request to open the culling deck for a selection, optionally positioned on
/// a specific photo (tapped in the grid).
private struct CullRequest: Identifiable {
    let selection: AlbumSelection
    let startAssetID: String?
    let mediaFilter: MediaTypeFilter?
    var id: String { selection.id + "|" + (startAssetID ?? "") }
}

#Preview {
    HomeView()
        .environment(SettingsStore())
        .environment(StatsStore())
}
