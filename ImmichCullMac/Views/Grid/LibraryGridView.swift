import SwiftUI
import AppKit

/// Full browse grid for a source, with macOS-Photos-style multi-select:
/// click selects one, Cmd-click toggles, Shift-click ranges, drag marquee, and
/// arrow keys move a cursor. Selected assets can be trashed in bulk or used to
/// start the culling deck.
struct LibraryGridView: View {
    let selection: AlbumSelection
    /// Albums the selection can be filed into (from the sidebar's list).
    let albums: [ImmichAlbum]
    /// After returning from the deck, the asset to scroll back into view.
    let revealID: String?
    /// Also hands over the grid's media filter, so the deck's run contains
    /// the photo it was started from.
    let onStartCull: (_ startAssetID: String?, _ filter: MediaTypeFilter) -> Void
    /// Called after the library is mutated (trashed, or added to an album) so
    /// the sidebar counts refresh; `trashed` moves the trash badge locally.
    let onChanged: (_ trashed: Int) -> Void

    @Environment(SettingsStore.self) private var settings
    @Environment(StatsStore.self) private var stats

    @State private var allAssets: [ImmichAsset] = []
    @State private var states: [String: AssetCullState] = [:]
    @State private var filter: MediaTypeFilter = .all
    @State private var didSetInitialFilter = false

    @State private var phase: Phase = .loading
    @State private var selectedIDs: Set<String> = []
    /// Anchor for Shift-range selection and arrow extension.
    @State private var anchorID: String?

    // Marquee drag state, in the "grid" coordinate space.
    @State private var marqueeStart: CGPoint?
    @State private var marqueeRect: CGRect?
    @State private var marqueeBase: Set<String> = []
    @State private var cellFrames: [String: CGRect] = [:]

    @State private var columnCount = 1
    @State private var confirmTrash = false
    @State private var actionError: String?
    @State private var toast: String?
    /// One-shot guard so the reveal-scroll happens only on the first load.
    @State private var didReveal = false
    @FocusState private var gridFocused: Bool

    private enum Phase: Equatable { case loading, loaded, empty, failed(String) }
    private let spacing: CGFloat = 6
    private static let maxAssets = 5000

    private var assets: [ImmichAsset] {
        allAssets.filter { filter.includes($0.type) }
    }

    var body: some View {
        content
            .toolbar { toolbarContent }
            .task(id: selection.id) { await load() }
            .onChange(of: filter) { _, _ in
                // Drop now-hidden assets from the selection so a hidden asset
                // can't inflate the count or get trashed off-screen.
                selectedIDs.formIntersection(Set(assets.map(\.id)))
            }
            .alert("Something went wrong", isPresented: Binding(
                get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(actionError ?? "")
            }
            .overlay(alignment: .top) {
                if let message = toast {
                    Text(message)
                        .font(.callout)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.thinMaterial, in: .capsule)
                        .shadow(radius: 4)
                        .padding(.top, 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .task(id: message) {
                            try? await Task.sleep(for: .seconds(2))
                            withAnimation { toast = nil }
                        }
                }
            }
            .animation(.default, value: toast)
            .confirmationDialog(trashPrompt, isPresented: $confirmTrash, titleVisibility: .visible) {
                Button("Move to Trash", role: .destructive, action: trashSelected)
                Button("Cancel", role: .cancel) {}
            }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            ProgressView("Loading…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't load photos", systemImage: "photo.badge.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                Button("Retry") { Task { await load() } }
            }
        // `.empty` is the source having nothing; the second case is the filter
        // hiding everything, which otherwise rendered as a blank grid.
        case .empty, .loaded where assets.isEmpty:
            ContentUnavailableView("Nothing here", systemImage: filter.systemImage,
                                   description: Text(emptyDescription))
        case .loaded:
            grid
        }
    }

    /// The single-type labels ("Photos Only") don't read as a noun after "No",
    /// so those name the filter instead.
    private var emptyDescription: String {
        switch filter {
        case .all: String(localized: "No \(filter.label.lowercased()) in this source.")
        case .photosOnly, .videosOnly: String(localized: "No items match “\(filter.label)” in this source.")
        }
    }

    private var grid: some View {
        GeometryReader { proxy in
            ScrollViewReader { reader in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: settings.thumbnailSize), spacing: spacing)],
                              spacing: spacing) {
                        ForEach(assets) { asset in
                            GridCellView(
                                asset: asset,
                                client: settings.client,
                                apiKey: settings.apiKey,
                                state: states[asset.id] ?? AssetCullState(),
                                isSelected: selectedIDs.contains(asset.id),
                                isCursor: anchorID == asset.id
                            )
                            .id(asset.id)
                            .background(cellFrameReader(for: asset.id))
                            .onTapGesture { handleClick(asset) }
                        }
                    }
                    .padding(spacing)
                    if allAssets.count >= Self.maxAssets {
                        Text("Showing the first \(Self.maxAssets.formatted()) items.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.bottom, spacing)
                    }
                }
                .coordinateSpace(.named("grid"))
                .overlay(alignment: .topLeading) { marqueeOverlay }
                .gesture(marqueeGesture)
                .onPreferenceChange(CellFrameKey.self) { cellFrames = $0 }
                .onChange(of: proxy.size.width) { _, width in
                    columnCount = max(1, Int((width + spacing) / (settings.thumbnailSize + spacing)))
                }
                .onAppear {
                    columnCount = max(1, Int((proxy.size.width + spacing) / (settings.thumbnailSize + spacing)))
                    revealIfNeeded(using: reader)
                }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($gridFocused)
        .onAppear { gridFocused = true }
        .onKeyPress(phases: .down) { handleKey($0) }
        .safeAreaInset(edge: .bottom) { bottomBar }
    }

    // MARK: Cell frame collection

    private func cellFrameReader(for id: String) -> some View {
        GeometryReader { geo in
            Color.clear.preference(key: CellFrameKey.self,
                                   value: [id: geo.frame(in: .named("grid"))])
        }
    }

    // MARK: Marquee

    @ViewBuilder
    private var marqueeOverlay: some View {
        if let rect = marqueeRect {
            Rectangle()
                .fill(Color.accentColor.opacity(0.15))
                .overlay(Rectangle().stroke(Color.accentColor, lineWidth: 1))
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .allowsHitTesting(false)
        }
    }

    private var marqueeGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .named("grid"))
            .onChanged { value in
                if marqueeStart == nil {
                    marqueeStart = value.startLocation
                    // Additive when a modifier is held at drag start.
                    let mods = NSEvent.modifierFlags
                    marqueeBase = (mods.contains(.command) || mods.contains(.shift)) ? selectedIDs : []
                }
                let rect = CGRect(start: marqueeStart!, end: value.location)
                marqueeRect = rect
                let hit = cellFrames.filter { $0.value.intersects(rect) }.keys
                selectedIDs = marqueeBase.union(hit)
                anchorID = hit.first
            }
            .onEnded { _ in
                marqueeStart = nil
                marqueeRect = nil
                marqueeBase = []
                gridFocused = true
            }
    }

    // MARK: Click selection

    private func handleClick(_ asset: ImmichAsset) {
        gridFocused = true
        let mods = NSEvent.modifierFlags
        if mods.contains(.command) {
            toggle(asset.id)
            anchorID = asset.id
        } else if mods.contains(.shift), let anchor = anchorID {
            selectRange(from: anchor, to: asset.id)
        } else {
            selectedIDs = [asset.id]
            anchorID = asset.id
        }
    }

    private func toggle(_ id: String) {
        if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
    }

    private func selectRange(from anchor: String, to target: String) {
        let ids = assets.map(\.id)
        guard let a = ids.firstIndex(of: anchor), let b = ids.firstIndex(of: target) else { return }
        let range = a <= b ? a...b : b...a
        selectedIDs = Set(ids[range])
    }

    // MARK: Keyboard

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        // Space opens the culling deck, from the focused/first-selected photo.
        if press.key == .space, press.modifiers.isEmpty {
            startCull(at: anchorID)
            return .handled
        }
        if settings.matches(press, .selectAll) {
            selectedIDs = Set(assets.map(\.id))
            return .handled
        }
        if press.key == .escape {
            selectedIDs = []
            return .handled
        }
        if settings.matches(press, .trash) && !selectedIDs.isEmpty {
            confirmTrash = true
            return .handled
        }
        if settings.matches(press, .startCulling) {
            startCull()
            return .handled
        }
        switch press.key {
        case .leftArrow: moveCursor(by: -1, extend: press.modifiers.contains(.shift)); return .handled
        case .rightArrow: moveCursor(by: 1, extend: press.modifiers.contains(.shift)); return .handled
        case .upArrow: moveCursor(by: -columnCount, extend: press.modifiers.contains(.shift)); return .handled
        case .downArrow: moveCursor(by: columnCount, extend: press.modifiers.contains(.shift)); return .handled
        default: return .ignored
        }
    }

    private func moveCursor(by delta: Int, extend: Bool) {
        let ids = assets.map(\.id)
        guard !ids.isEmpty else { return }
        let currentIndex = anchorID.flatMap { ids.firstIndex(of: $0) } ?? 0
        let next = min(max(currentIndex + delta, 0), ids.count - 1)
        let nextID = ids[next]
        if extend, let anchor = selectionAnchor(in: ids) {
            let range = anchor <= next ? anchor...next : next...anchor
            selectedIDs = Set(ids[range])
        } else {
            selectedIDs = [nextID]
        }
        anchorID = nextID
    }

    private func selectionAnchor(in ids: [String]) -> Int? {
        anchorID.flatMap { ids.firstIndex(of: $0) }
    }

    // MARK: Bottom bar

    @ViewBuilder
    private var bottomBar: some View {
        if !selectedIDs.isEmpty {
            HStack {
                Text("\(selectedIDs.count) selected")
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    startCull()
                } label: {
                    Label("Cull from Selection", systemImage: "rectangle.portrait.on.rectangle.portrait.angled")
                }
                Menu {
                    if addableAlbums.isEmpty {
                        Text("No other albums")
                    } else {
                        ForEach(addableAlbums) { album in
                            Button(album.displayName) { addSelected(to: album) }
                        }
                    }
                } label: {
                    Label("Add to Album", systemImage: "rectangle.stack.badge.plus")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Button(role: .destructive) {
                    confirmTrash = true
                } label: {
                    Label("Move \(selectedIDs.count) to Trash", systemImage: "trash")
                }
                // The configured binding, not a hardcoded ⌫, so rebinding
                // Trash in Settings actually moves it.
                .keyboardShortcut(settings.shortcut(for: .trash))
            }
            .padding(10)
            .background(.bar)
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Text(selection.title).font(.headline)
        }
        ToolbarItemGroup {
            // A Menu, not a menu-style Picker: the toolbar renders a Picker's
            // selection icon-only but keeps the title's width, leaving an
            // empty gap beside the icon.
            Menu {
                Picker("Media", selection: $filter) {
                    ForEach(MediaTypeFilter.allCases) { option in
                        Label(option.label, systemImage: option.systemImage).tag(option)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Divider()
                // The grid always shows everything (culled photos carry a
                // badge); this decides what a deck started from here offers.
                Toggle("Offer Already-Culled Photos When Culling", isOn: Binding(
                    get: { settings.reOfferChecked }, set: { settings.reOfferChecked = $0 }))
            } label: {
                // A plain HStack, not a Label: the toolbar forces labels to
                // icon-only, which hid which filter is active.
                HStack(spacing: 4) {
                    Image(systemName: filter.systemImage)
                    Text(filter.label)
                    if settings.reOfferChecked {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(.secondary)
                            .help("Already-culled photos are offered when culling")
                    }
                }
            }
            .fixedSize()
            .help("Show photos, videos, or both; choose whether culling re-offers culled photos")

            if !assets.isEmpty {
                Button(selectedIDs.count == assets.count ? "Deselect All" : "Select All") {
                    selectedIDs = selectedIDs.count == assets.count ? [] : Set(assets.map(\.id))
                }
            }

            Button {
                startCull(forceFirst: true)
            } label: {
                Label("Start Culling", systemImage: "play.fill")
            }
            .disabled(assets.isEmpty)
        }
    }

    private var trashPrompt: String {
        selectedIDs.count == 1 ? "Move 1 asset to the Immich trash?"
                               : "Move \(selectedIDs.count) assets to the Immich trash?"
    }

    // MARK: Actions

    private func startCull(at explicitID: String? = nil, forceFirst: Bool = false) {
        guard !assets.isEmpty else { return }
        if forceFirst { onStartCull(nil, filter); return }
        // Prefer an explicit photo (the keyboard cursor), then the first
        // selected, else the beginning.
        let ordered = assets.map(\.id)
        let start = explicitID ?? ordered.first { selectedIDs.contains($0) }
        onStartCull(start, filter)
    }

    /// Scrolls the culled asset back into view when returning from the deck.
    /// One-shot per grid appearance so later reloads don't yank the scroll.
    private func revealIfNeeded(using reader: ScrollViewProxy) {
        guard !didReveal, let revealID, assets.contains(where: { $0.id == revealID }) else { return }
        didReveal = true
        DispatchQueue.main.async {
            withAnimation(.easeInOut) {
                reader.scrollTo(revealID, anchor: .center)
            }
            anchorID = revealID
        }
    }

    private func trashSelected() {
        let targets = assets.filter { selectedIDs.contains($0.id) }
        guard !targets.isEmpty, let client = settings.client else { return }
        let ids = Set(targets.map(\.id))
        let serverIDs = targets.idsIncludingLivePhotoPairs
        // Snapshots for rollback if the server call fails (copy-on-write, so
        // these cost nothing until the optimistic mutation below copies).
        let priorAssets = allAssets
        let priorPhase = phase
        allAssets.removeAll { ids.contains($0.id) }
        selectedIDs = []
        stats.recordTrashed(count: targets.count)
        if assets.isEmpty { phase = .empty }
        let alsoDeleteLocally = settings.alsoDeleteFromPhotos
        Task {
            do {
                try await client.trashAssets(ids: serverIDs)
                onChanged(targets.count)
                // Same rule as the deck: trashing also removes the local copy.
                if alsoDeleteLocally {
                    _ = await TrashPurger.deleteLocalCopies(of: targets)
                }
            } catch {
                // The request failed, so undo the optimistic removal, the trash
                // tally, and the phase — leave the grid exactly as it was.
                allAssets = priorAssets
                stats.recordTrashed(count: -targets.count)
                phase = priorPhase
                actionError = error.localizedDescription
            }
        }
    }

    /// Albums the selection can be filed into — all albums except the one
    /// currently being browsed (adding to it would be a no-op).
    private var addableAlbums: [ImmichAlbum] {
        let current = Set(selection.albumIDs ?? [])
        return albums.filter { !current.contains($0.id) }
    }

    private func addSelected(to album: ImmichAlbum) {
        let ids = assets.filter { selectedIDs.contains($0.id) }.map(\.id)
        guard !ids.isEmpty, let client = settings.client else { return }
        Task {
            do {
                try await client.addAssets(toAlbum: album.id, ids: ids)
                // Mirror the destination-album badge when it's the configured one.
                if album.id == settings.destinationAlbumID {
                    for id in ids { states[id, default: AssetCullState()].isInDestinationAlbum = true }
                }
                toast = "Added \(ids.count) to \(album.displayName)"
                selectedIDs = []
                onChanged(0)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    // MARK: Loading

    private func load() async {
        guard let client = settings.client else { phase = .failed("Not connected."); return }
        phase = .loading
        selectedIDs = []
        anchorID = nil
        if !didSetInitialFilter {
            filter = settings.mediaFilter
            didSetInitialFilter = true
        }
        do {
            let fetched = try await client.fetchAssets(
                albumIDs: selection.albumIDs, tagIDs: nil, order: settings.order.apiValue,
                limit: Self.maxAssets, isNotInAlbum: selection.isNotInAlbum ? true : nil, visibility: "timeline")
            allAssets = fetched.filter { $0.type == .image || $0.type == .video }
            phase = allAssets.isEmpty ? .empty : .loaded
            await seedStates(client: client)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// Same badges, same rules as the deck — including album membership.
    private func seedStates(client: ImmichClient) async {
        states = await AssetStateSeeder.seed(allAssets, client: client, settings: settings)
    }
}

/// Publishes each visible cell's frame in the "grid" coordinate space.
private struct CellFrameKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private extension CGRect {
    init(start: CGPoint, end: CGPoint) {
        self.init(x: min(start.x, end.x), y: min(start.y, end.y),
                  width: abs(start.x - end.x), height: abs(start.y - end.y))
    }
}
