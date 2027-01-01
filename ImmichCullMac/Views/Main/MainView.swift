import SwiftUI

/// A sidebar source (library / unsorted / a specific album).
///
/// Albums are identified by ID, not by the `ImmichAlbum` value: that value
/// changes whenever its asset count does (e.g. after trashing from it), and a
/// value-keyed selection then matched no row and the sidebar lost its highlight.
enum SidebarItem: Hashable {
    case entireLibrary
    case notInAnyAlbum
    case album(id: String)
    case similarPhotos
    case duplicates
    case badPhotos
    case screenshots
    case billsInvoices
}

/// A request to open the culling deck for a selection, optionally at a photo.
struct CullRequest: Identifiable {
    let selection: AlbumSelection
    let startAssetID: String?
    /// The grid's filter when the deck was launched from it.
    let mediaFilter: MediaTypeFilter?
    var id: String { selection.id + "|" + (startAssetID ?? "") }
}

struct MainView: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.scenePhase) private var scenePhase

    @State private var albums: [ImmichAlbum] = []
    @State private var displayAlbums: [ImmichAlbum] = []
    @State private var loadError: String?
    @State private var isLoading = true
    @State private var wasBackgrounded = false
    @State private var selection: SidebarItem? = .entireLibrary
    @State private var trashCount = 0
    @State private var cullRequest: CullRequest?
    @State private var isCullingBadPhotos = false
    @State private var badPhotosStartID: String?
    @State private var badPhotosRevealID: String?
    @State private var isCullingBills = false
    @State private var billsStartID: String?
    @State private var billsRevealID: String?
    @State private var showTrash = false
    /// After culling, the asset the grid should scroll back to.
    @State private var revealAssetID: String?
    /// The grid's filter when it launched the deck, so the rebuilt grid comes
    /// back with it instead of the Settings default.
    @State private var lastGridFilter: MediaTypeFilter?
    /// The Similar Photos / Duplicates sessions, kept here so their results
    /// and pending marks survive visiting another sidebar item.
    @State private var toolSessions = ToolSessions()
    @State private var quitCloser: UUID?
    @State private var albumSearch = ""
    @State private var gridRefreshToken = 0
    @State private var restoredFromTrash = false

    var body: some View {
        Group {
            if let request = cullRequest {
                // The deck fills the whole (resizable) main window rather than a
                // fixed-size sheet, so the culling window can be resized freely.
                CullMacView(selection: request.selection, startAssetID: request.startAssetID,
                            mediaFilter: request.mediaFilter, initialTrashCount: trashCount,
                            albums: displayAlbums) { revealID, trashDelta in
                    revealAssetID = revealID
                    lastGridFilter = request.mediaFilter
                    cullRequest = nil
                    // Local, not a statistics re-read: that endpoint lags the
                    // writes that just happened and would show the old total.
                    trashCount = max(0, trashCount + trashDelta)
                    refreshAlbums()
                }
            } else if isCullingBadPhotos, let client = settings.client {
                BadPhotosCullMacView(
                    session: toolSessions.badPhotosSession(client: client, initialOrder: settings.order),
                    startAssetID: badPhotosStartID,
                    onTrashed: { trashed in
                        trashCount += trashed
                        refreshAlbums()
                    },
                    onClose: { revealID in
                        badPhotosRevealID = revealID
                        badPhotosStartID = nil
                        isCullingBadPhotos = false
                    }
                )
            } else if isCullingBills, let client = settings.client {
                BillsCullMacView(
                    session: toolSessions.billsSession(client: client, initialOrder: settings.order),
                    albums: displayAlbums,
                    startAssetID: billsStartID,
                    onTrashed: { trashed in
                        trashCount += trashed
                        refreshAlbums()
                    },
                    onClose: { revealID in
                        billsRevealID = revealID
                        billsStartID = nil
                        isCullingBills = false
                    }
                )
            } else {
                NavigationSplitView {
                    sidebar
                        .navigationSplitViewColumnWidth(min: 220, ideal: 260)
                } detail: {
                    detail
                }
                .onChange(of: selection) { _, _ in
                    lastGridFilter = nil
                    revealAssetID = nil
                    badPhotosRevealID = nil
                    billsRevealID = nil
                }
            }
        }
        .sheet(isPresented: $showTrash, onDismiss: {
            refreshAlbums()
            if restoredFromTrash {
                restoredFromTrash = false
                gridRefreshToken += 1
            }
        }) {
            if let client = settings.client {
                TrashBinMacView(client: client) { ids, restored in
                    trashCount = max(0, trashCount - ids.count)
                    if restored { restoredFromTrash = true }
                }
                .frame(minWidth: 760, idealWidth: 1000, maxWidth: .infinity,
                       minHeight: 560, idealHeight: 760, maxHeight: .infinity)
            }
        }
        .onAppear {
            let sessions = toolSessions
            QuitGuard.shared.unsentMarks = { sessions.unsentMarkCount }
            quitCloser = QuitGuard.shared.addCloser { await sessions.waitForPendingWrites() }
        }
        .onDisappear {
            QuitGuard.shared.unsentMarks = { 0 }
            if let quitCloser { QuitGuard.shared.removeCloser(quitCloser) }
        }
        .onChange(of: settings.albumSortOrder) { _, order in
            displayAlbums = albums.sorted(by: order)
        }
        .task {
            async let albumsTask: Void = loadAlbums()
            async let trashTask: Void = refreshTrashCount()
            _ = await (albumsTask, trashTask)
        }
        // Catches edits made elsewhere (e.g. the Immich web UI) when returning
        // from background — not on initial launch where `.task` already runs.
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                wasBackgrounded = true
            } else if phase == .active, wasBackgrounded {
                wasBackgrounded = false
                Task {
                    async let albumsTask: Void = loadAlbums()
                    async let trashTask: Void = refreshTrashCount()
                    _ = await (albumsTask, trashTask)
                }
            }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $selection) {
            Section {
                Label("Entire Library", systemImage: "photo.on.rectangle.angled")
                    .tag(SidebarItem.entireLibrary)
                Label("Not in Any Album", systemImage: "questionmark.folder")
                    .tag(SidebarItem.notInAnyAlbum)
            }
            Section("Tools") {
                Label(SimilarGroupingMode.similarShots.title,
                      systemImage: SimilarGroupingMode.similarShots.systemImage)
                    .tag(SidebarItem.similarPhotos)
                Label(SimilarGroupingMode.duplicates.title,
                      systemImage: SimilarGroupingMode.duplicates.systemImage)
                    .tag(SidebarItem.duplicates)
                Label("Bad Photos", systemImage: "photo.badge.exclamationmark")
                    .tag(SidebarItem.badPhotos)
                Label("Screenshots", systemImage: "camera.viewfinder")
                    .tag(SidebarItem.screenshots)
                Label("Bills & Invoices", systemImage: "doc.text.viewfinder")
                    .tag(SidebarItem.billsInvoices)
            }
            Section {
                ForEach(sidebarAlbums) { album in
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(album.displayName).lineLimit(1)
                            Text("^[\(album.assetCount) item](inflect: true)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "rectangle.stack")
                    }
                    .tag(SidebarItem.album(id: album.id))
                }
                if !isLoading {
                    if albums.isEmpty {
                        Text("No albums on this server.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if sidebarAlbums.isEmpty {
                        Text("No albums match “\(albumSearch)”.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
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
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.up.arrow.down")
                            Text(settings.albumSortOrder.shortLabel)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Sort albums")
                }
            }
        }
        .searchable(text: $albumSearch, placement: .sidebar, prompt: "Search albums")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Button {
                    showTrash = true
                } label: {
                    HStack(spacing: 6) {
                        Label("Trash", systemImage: "trash")
                        if trashCount > 0 {
                            Text(trashCount > 999 ? "999+" : "\(trashCount)")
                                .font(.caption.monospacedDigit())
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(.red, in: .capsule)
                                .foregroundStyle(.white)
                        }
                    }
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(settings.shortcut(for: .showTrash))
                Spacer()
                SettingsLink {
                    Label("Settings", systemImage: "gearshape")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help("Settings (⌘,)")
            }
            .padding(8)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
        }
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        // Only with nothing to show: a failed refresh must not replace the grid
        // (and its selection) the user is working in.
        if let loadError, albums.isEmpty {
            ContentUnavailableView {
                Label("Couldn't load albums", systemImage: "wifi.exclamationmark")
            } description: {
                Text(loadError)
            } actions: {
                Button("Retry") { Task { await loadAlbums() } }
            }
        } else if selection == .badPhotos, let client = settings.client {
            BadPhotosMacView(session: toolSessions.badPhotosSession(client: client, initialOrder: settings.order),
                             albums: displayAlbums,
                             revealID: badPhotosRevealID) { startID in
                badPhotosStartID = startID
                isCullingBadPhotos = true
            } onTrashed: { trashed in
                trashCount += trashed
                refreshAlbums()
            }
            .id(SidebarItem.badPhotos)
        } else if selection == .billsInvoices, let client = settings.client {
            BillsMacView(session: toolSessions.billsSession(client: client, initialOrder: settings.order),
                         albums: displayAlbums,
                         revealID: billsRevealID) { startID in
                billsStartID = startID
                isCullingBills = true
            } onTrashed: { trashed in
                trashCount += trashed
                refreshAlbums()
            }
            .id(SidebarItem.billsInvoices)
        } else if let selection, let mode = toolMode(for: selection), let client = settings.client {
            SimilarPhotosMacView(mode: mode,
                                 session: toolSessions.session(for: mode, client: client, initialOrder: settings.order),
                                 albums: displayAlbums) { trashed in
                trashCount += trashed
                refreshAlbums()
            }
            .id(selection)
        } else if let selection, let source = albumSelection(for: selection) {
            LibraryGridView(selection: source, albums: displayAlbums,
                            revealID: revealAssetID, initialFilter: lastGridFilter,
                            refreshToken: gridRefreshToken) { assetID, filter in
                cullRequest = CullRequest(selection: source, startAssetID: assetID, mediaFilter: filter)
            } onChanged: { trashed in
                trashCount = max(0, trashCount + trashed)
                refreshAlbums()
            }
            .id(selection)
        } else {
            ContentUnavailableView("Pick a source", systemImage: "sidebar.left",
                                   description: Text("Choose the library, the unsorted pile, or an album to begin."))
        }
    }

    private func albumSelection(for item: SidebarItem) -> AlbumSelection? {
        switch item {
        case .entireLibrary: .entireLibrary
        case .notInAnyAlbum: .notInAnyAlbum
        case .album(let id): albums.first { $0.id == id }.map { .albums([$0]) }
        case .screenshots: .screenshots
        case .similarPhotos, .duplicates, .badPhotos, .billsInvoices: nil
        }
    }

    private func toolMode(for item: SidebarItem) -> SimilarGroupingMode? {
        switch item {
        case .similarPhotos: .similarShots
        case .duplicates: .duplicates
        default: nil
        }
    }

    /// Albums shown in the sidebar, narrowed by the search field.
    private var sidebarAlbums: [ImmichAlbum] {
        let query = albumSearch.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return displayAlbums }
        return displayAlbums.filter {
            $0.displayName.localizedCaseInsensitiveContains(query)
        }
    }

    // MARK: Data

    /// Album counts only. The trash badge is adjusted locally by whoever
    /// changed the bin: the statistics endpoint lags writes, so re-reading it
    /// right after one puts the stale total back.
    private func refreshAlbums() {
        Task { await loadAlbums() }
    }

    private func loadAlbums() async {
        guard let client = settings.client else { isLoading = false; return }
        do {
            let loaded = try await client.albums()
            albums = loaded
            displayAlbums = loaded.sorted(by: settings.albumSortOrder)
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

    private func refreshTrashCount() async {
        guard let client = settings.client else { return }
        if let stats = try? await client.trashStatistics() {
            trashCount = stats.total
        }
    }
}
