import SwiftUI
import AppKit

/// Non-observable storage for visible cell frames so scrolling never invalidates
/// `LibraryGridView.body` on every frame.
@MainActor
private final class GridFrameStore {
    var frames: [String: CGRect] = [:]
}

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
    /// The filter to open with instead of the Settings default — the one the
    /// grid had when it launched the deck, so returning doesn't reset it.
    var initialFilter: MediaTypeFilter?
    /// Bumped by MainView when Trash restores items so this grid reloads.
    var refreshToken = 0
    /// Also hands over the grid's media filter, so the deck's run contains
    /// the photo it was started from.
    let onStartCull: (_ startAssetID: String?, _ filter: MediaTypeFilter) -> Void
    /// Called after the library is mutated (trashed, or added to an album) so
    /// the sidebar counts refresh; `trashed` moves the trash badge locally.
    let onChanged: (_ trashed: Int) -> Void

    @Environment(SettingsStore.self) private var settings
    @Environment(StatsStore.self) private var stats
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    @State private var allAssets: [ImmichAsset] = []
    /// Cached filtered list + index lookup so render, marquee, and arrow keys
    /// don't refilter up to 5,000 items on every event.
    @State private var visibleAssets: [ImmichAsset] = []
    @State private var visibleIDs: [String] = []
    @State private var idToIndex: [String: Int] = [:]
    @State private var states: [String: AssetCullState] = [:]
    @State private var checkedIDs: Set<String> = []
    @State private var albumMemberIDs: Set<String> = []
    @State private var seenIDs: Set<String> = []
    @State private var nextPage: Int?
    @State private var isLoadingMore = false
    @State private var filter: MediaTypeFilter = .all
    @State private var hideCulled = false
    @State private var didSetInitialFilter = false

    @State private var phase: Phase = .loading
    @State private var selectedIDs: Set<String> = []
    /// Fixed end of a Shift-range (click or arrow). Separate from the cursor:
    /// when they were one value, each Shift-arrow moved the anchor too and the
    /// range never grew past two cells.
    @State private var anchorID: String?
    /// The keyboard cursor: where arrows move from and Space culls from.
    @State private var cursorID: String?
    /// Set only by keyboard moves, so the grid scrolls to follow the cursor
    /// without scrolling under a click or a marquee drag.
    @State private var scrollTarget: String?
    /// Each asset's position in the fetch, for putting a failed trash back.
    @State private var loadOrder: [String: Int] = [:]

    // Marquee drag state, in the "grid" coordinate space.
    @State private var marqueeStart: CGPoint?
    @State private var marqueeRect: CGRect?
    @State private var marqueeBase: Set<String> = []
    @State private var frameStore = GridFrameStore()

    @State private var gridWidth: CGFloat = 0
    @State private var columnCount = 1
    @State private var confirmTrash = false
    /// What the pending confirmation will trash: the selection, or the one
    /// photo a context menu was opened on.
    @State private var trashTargetIDs: Set<String> = []
    @State private var actionError: String?
    @State private var toast: String?
    /// One-shot guard so the reveal-scroll happens only on the first load.
    @State private var didReveal = false
    @FocusState private var gridFocused: Bool

    private enum Phase: Equatable { case loading, loaded, empty, failed(String) }
    private let spacing: CGFloat = 6
    private static let maxAssets = 5000
    private static let thumbRange: ClosedRange<Double> = 80...260
    private static let thumbStep: Double = 20

    var body: some View {
        content
            // The window's own title, not a principal toolbar item: macOS 26
            // draws toolbar items as glass capsules, so a plain title there
            // read as a button that did nothing.
            .navigationTitle(selection.title)
            .navigationSubtitle(subtitle)
            .toolbar { toolbarContent }
            .task(id: "\(selection.id)|\(refreshToken)") { await load() }
            .onChange(of: filter) { _, _ in recomputeVisibleAssets() }
            .onChange(of: hideCulled) { _, _ in recomputeVisibleAssets() }
            .onChange(of: settings.thumbnailSize) { _, _ in updateColumnCount(for: gridWidth) }
            .onChange(of: confirmTrash) { _, shown in
                if !shown { gridFocused = true }
            }
            .alert("Something went wrong", isPresented: Binding(
                get: { actionError != nil }, set: { if !$0 { actionError = nil; gridFocused = true } })) {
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
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                        .task(id: message) {
                            try? await Task.sleep(for: .seconds(2))
                            guard !Task.isCancelled else { return }
                            withAnimation { toast = nil }
                        }
                }
            }
            .animation(reduceMotion ? nil : .default, value: toast)
            .focusedSceneValue(\.trashCommand, TrashCommand(
                title: selectedIDs.count > 1 ? String(localized: "Move \(selectedIDs.count) Items to Trash…")
                                             : String(localized: "Move to Trash…"),
                isEnabled: !selectedIDs.isEmpty && phase == .loaded,
                perform: { requestTrash(selectedIDs) }))
            .confirmationDialog(trashPrompt, isPresented: $confirmTrash, titleVisibility: .visible) {
                Button("Move to Trash", role: .destructive, action: trashTargets)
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
                Label("Couldn't load photos", systemImage: "wifi.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                Button("Retry") { Task { await load() } }
            }
        // `.empty` is the source having nothing; the second case is the filter
        // hiding everything, which otherwise rendered as a blank grid.
        case .empty:
            ContentUnavailableView("Nothing here", systemImage: filter.systemImage,
                                   description: Text(emptyDescription))
        case .loaded where visibleAssets.isEmpty:
            if nextPage != nil && allAssets.count < Self.maxAssets {
                ProgressView("Loading more…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task(id: allAssets.count) {
                        await loadNextPage()
                    }
            } else {
                ContentUnavailableView("Nothing here", systemImage: filter.systemImage,
                                       description: Text(emptyDescription))
            }
        case .loaded:
            grid
        }
    }

    private var subtitle: String {
        // The selection count is already in the bottom bar.
        guard phase == .loaded else { return "" }
        let suffix = nextPage != nil && allAssets.count < Self.maxAssets ? "+" : ""
        return String(localized: "^[\(visibleAssets.count) item](inflect: true)\(suffix)")
    }

    /// The single-type labels ("Photos Only") don't read as a noun after "No",
    /// so those name the filter instead.
    private var emptyDescription: String {
        if hideCulled && !allAssets.isEmpty {
            return String(localized: "Everything matching this filter is already culled.")
        }
        switch filter {
        case .all: return String(localized: "No \(filter.label.lowercased()) in this source.")
        case .photosOnly, .videosOnly: return String(localized: "No items match “\(filter.label)” in this source.")
        }
    }

    private var grid: some View {
        let client = settings.client
        return GeometryReader { proxy in
            ScrollViewReader { reader in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: settings.thumbnailSize), spacing: spacing)],
                              spacing: spacing) {
                        ForEach(visibleAssets) { asset in
                            GridCellView(
                                asset: asset,
                                client: client,
                                apiKey: settings.apiKey,
                                state: states[asset.id] ?? AssetCullState(),
                                isSelected: selectedIDs.contains(asset.id),
                                isCursor: cursorID == asset.id
                            )
                            .id(asset.id)
                            .background(cellFrameReader(for: asset.id))
                            .onTapGesture { handleClick(asset) }
                            .contextMenu { contextMenu(for: asset) }
                        }
                    }
                    .padding(spacing)
                    if nextPage != nil && allAssets.count < Self.maxAssets {
                        ProgressView()
                            .controlSize(.small)
                            .padding(.vertical, 12)
                            .onAppear {
                                Task { await loadNextPage() }
                            }
                    } else if allAssets.count >= Self.maxAssets {
                        Text("Showing the first \(Self.maxAssets.formatted()) items.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.bottom, spacing)
                    }
                }
                .coordinateSpace(.named("grid"))
                .overlay(alignment: .topLeading) { marqueeOverlay }
                .gesture(marqueeGesture)
                .onPreferenceChange(CellFrameKey.self) { frameStore.frames = $0 }
                .onChange(of: proxy.size.width) { _, width in
                    gridWidth = width
                    updateColumnCount(for: width)
                }
                .onAppear {
                    gridWidth = proxy.size.width
                    updateColumnCount(for: proxy.size.width)
                    revealIfNeeded(using: reader)
                }
                .onChange(of: scrollTarget) { _, id in
                    guard let id else { return }
                    // No anchor: scroll only as far as needed to show the cell.
                    reader.scrollTo(id)
                    scrollTarget = nil
                }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($gridFocused)
        .onAppear { gridFocused = true }
        .onKeyPress(phases: .down) { handleKey($0) }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
    }

    private func updateColumnCount(for width: CGFloat) {
        // Subtract horizontal padding (2 * spacing) from available grid width,
        // then add 1 * spacing for the trailing gap formula: (inner + spacing) = (width - spacing).
        let usable = max(0, width - spacing)
        columnCount = max(1, Int(usable / (settings.thumbnailSize + spacing)))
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
                let hit = Set(frameStore.frames.filter { $0.value.intersects(rect) }.keys)
                selectedIDs = marqueeBase.union(hit)
                // First in grid order: use the cached index map rather than scanning all assets.
                if let first = hit.min(by: { (idToIndex[$0] ?? .max) < (idToIndex[$1] ?? .max) }) {
                    anchorID = first
                    cursorID = first
                }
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
        cursorID = asset.id
    }

    private func toggle(_ id: String) {
        if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
    }

    private func selectRange(from anchor: String, to target: String) {
        guard let a = idToIndex[anchor], let b = idToIndex[target] else { return }
        let range = a <= b ? a...b : b...a
        selectedIDs = Set(visibleIDs[range])
    }

    // MARK: Keyboard

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        // Configured bindings win before bare defaults (e.g. if Trash is bound to Space).
        if settings.matches(press, .selectAll) {
            selectedIDs = Set(visibleIDs)
            return .handled
        }
        if settings.matches(press, .trash) && !selectedIDs.isEmpty {
            requestTrash(selectedIDs)
            return .handled
        }
        if settings.matches(press, .startCulling) {
            startCull()
            return .handled
        }
        if settings.matches(press, .favorite) && !selectedIDs.isEmpty {
            toggleFavorite(for: selectedIDs)
            return .handled
        }
        // Bare Space opens the culling deck, from the focused/first-selected photo.
        if press.key == .space, press.modifiers.isEmpty {
            startCull(at: cursorID)
            return .handled
        }
        if press.key == .escape, press.modifiers.isEmpty, !selectedIDs.isEmpty {
            selectedIDs = []
            return .handled
        }
        let nonShift = press.modifiers.subtracting([.shift, .numericPad])
        guard nonShift.isEmpty else { return .ignored }
        switch press.key {
        case .leftArrow: moveCursor(by: -1, extend: press.modifiers.contains(.shift)); return .handled
        case .rightArrow: moveCursor(by: 1, extend: press.modifiers.contains(.shift)); return .handled
        case .upArrow: moveCursor(by: -columnCount, extend: press.modifiers.contains(.shift)); return .handled
        case .downArrow: moveCursor(by: columnCount, extend: press.modifiers.contains(.shift)); return .handled
        default: return .ignored
        }
    }

    private func moveCursor(by delta: Int, extend: Bool) {
        guard !visibleIDs.isEmpty else { return }
        let next: Int
        let currentIndex: Int
        if let cursorID, let idx = idToIndex[cursorID] {
            currentIndex = idx
            next = min(max(idx + delta, 0), visibleIDs.count - 1)
        } else {
            // Starting from no cursor lands on the first item instead of skipping it.
            currentIndex = 0
            next = 0
        }
        let nextID = visibleIDs[next]
        if extend {
            // The anchor stays put, so repeated Shift-arrows grow the range.
            let anchor = anchorID.flatMap { idToIndex[$0] } ?? currentIndex
            anchorID = visibleIDs[anchor]
            let range = anchor <= next ? anchor...next : next...anchor
            selectedIDs = Set(visibleIDs[range])
        } else {
            selectedIDs = [nextID]
            anchorID = nextID
        }
        cursorID = nextID
        scrollTarget = nextID
    }

    // MARK: Bottom bar

    private var bottomBar: some View {
        HStack(spacing: 10) {
            if !selectedIDs.isEmpty {
                Text("\(selectedIDs.count) selected")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Button {
                    startCull()
                } label: {
                    Label("Cull from Selection", systemImage: "rectangle.portrait.on.rectangle.portrait.angled")
                }
                Button {
                    toggleFavorite(for: selectedIDs)
                } label: {
                    Label(selectionAllFavorited ? "Unfavorite" : "Favorite",
                          systemImage: selectionAllFavorited ? "heart.slash" : "heart")
                }
                Menu {
                    if addableAlbums.isEmpty {
                        Text("No other albums")
                    } else {
                        ForEach(addableAlbums) { album in
                            Button(album.displayName) { add(selectedIDs, to: album) }
                        }
                    }
                } label: {
                    Label("Add to Album", systemImage: "rectangle.stack.badge.plus")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Button(role: .destructive) {
                    requestTrash(selectedIDs)
                } label: {
                    Label("Move \(selectedIDs.count) to Trash", systemImage: "trash")
                }
                // No `.keyboardShortcut` here on purpose: `.onKeyPress` handles
                // `.trash` when the grid is focused, so typing/backspacing in
                // the sidebar album search field is never intercepted.
            }
            Spacer()
            thumbnailSizeControl
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private var thumbnailSizeControl: some View {
        @Bindable var settings = settings
        return HStack(spacing: 6) {
            Button("Smaller", systemImage: "photo") { adjustThumbnailSize(by: -Self.thumbStep) }
                .labelStyle(.iconOnly)
                .imageScale(.small)
                .keyboardShortcut("-", modifiers: .command)
            Slider(value: $settings.thumbnailSize, in: Self.thumbRange, step: 10)
                .frame(width: 100)
                .accessibilityLabel("Thumbnail size")
            Button("Larger", systemImage: "photo") { adjustThumbnailSize(by: Self.thumbStep) }
                .labelStyle(.iconOnly)
                .imageScale(.large)
                .keyboardShortcut("=", modifiers: .command)
        }
        .buttonStyle(.borderless)
        .help("Thumbnail size (⌘− / ⌘=)")
    }

    private func adjustThumbnailSize(by delta: Double) {
        settings.thumbnailSize = min(max(settings.thumbnailSize + delta, Self.thumbRange.lowerBound),
                                     Self.thumbRange.upperBound)
    }

    private var selectionAllFavorited: Bool {
        !selectedIDs.isEmpty && selectedIDs.allSatisfy { states[$0]?.isFavorite == true }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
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
                Toggle("Hide Already-Culled in Grid", isOn: $hideCulled)
                Toggle("Offer Already-Culled Photos When Culling", isOn: Binding(
                    get: { settings.reOfferChecked }, set: { settings.reOfferChecked = $0 }))
            } label: {
                // A plain HStack, not a Label: the toolbar forces labels to
                // icon-only, which hid which filter is active.
                HStack(spacing: 4) {
                    Image(systemName: filter.systemImage)
                    Text(filter.label)
                    if hideCulled {
                        Image(systemName: "eye.slash.fill")
                            .foregroundStyle(.secondary)
                            .help("Already-culled items are hidden in this grid")
                    } else if settings.reOfferChecked {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(.secondary)
                            .help("Already-culled photos are offered when culling")
                    }
                }
            }
            .fixedSize()
            .help("Show photos, videos, or both; filter or re-offer culled items")

            if !visibleAssets.isEmpty {
                Button(selectedIDs.count == visibleAssets.count ? "Deselect All" : "Select All") {
                    selectedIDs = selectedIDs.count == visibleAssets.count ? [] : Set(visibleIDs)
                }
            }

            Button {
                startCull(forceFirst: true)
            } label: {
                Label("Start Culling", systemImage: "play.fill")
            }
            .disabled(visibleAssets.isEmpty)
        }
    }

    private var trashPrompt: String {
        String(localized: "Move ^[\(trashTargetIDs.count) item](inflect: true) to the Immich trash?")
    }

    // MARK: Context menu

    /// Right-click acts on the selection when the clicked photo is part of it,
    /// otherwise on that photo alone — the Finder/Photos rule.
    private func contextTargets(for asset: ImmichAsset) -> Set<String> {
        selectedIDs.contains(asset.id) ? selectedIDs : [asset.id]
    }

    @ViewBuilder
    private func contextMenu(for asset: ImmichAsset) -> some View {
        let ids = contextTargets(for: asset)
        Button("Cull from Here", systemImage: "rectangle.portrait.on.rectangle.portrait.angled") {
            startCull(at: asset.id)
        }
        let isFav = ids.allSatisfy { states[$0]?.isFavorite == true }
        Button(isFav ? "Unfavorite" : "Favorite", systemImage: isFav ? "heart.slash" : "heart") {
            setFavorite(!isFav, for: ids)
        }
        Menu("Add to Album") {
            if addableAlbums.isEmpty {
                Text("No other albums")
            } else {
                ForEach(addableAlbums) { album in
                    Button(album.displayName) { add(ids, to: album) }
                }
            }
        }
        if let webURL = settings.serverURL?.appending(path: "photos/\(asset.id)") {
            Button("Open in Immich Web", systemImage: "safari") {
                openURL(webURL)
            }
        }
        Divider()
        Button(ids.count == 1 ? String(localized: "Move to Trash…")
                              : String(localized: "Move \(ids.count) Items to Trash…"),
               systemImage: "trash", role: .destructive) {
            requestTrash(ids)
        }
    }

    // MARK: Actions

    private func recomputeVisibleAssets() {
        visibleAssets = allAssets.filter { asset in
            guard filter.includes(asset.type) else { return false }
            if hideCulled, states[asset.id]?.isChecked == true { return false }
            return true
        }
        visibleIDs = visibleAssets.map(\.id)
        idToIndex = Dictionary(uniqueKeysWithValues: visibleIDs.enumerated().map { ($1, $0) })
        let visibleSet = Set(visibleIDs)
        selectedIDs.formIntersection(visibleSet)
        if let cursorID, !visibleSet.contains(cursorID) { self.cursorID = nil }
        if let anchorID, !visibleSet.contains(anchorID) { self.anchorID = nil }
    }

    private func startCull(at explicitID: String? = nil, forceFirst: Bool = false) {
        guard !visibleAssets.isEmpty else { return }
        if forceFirst { onStartCull(nil, filter); return }
        // Prefer an explicit photo (the keyboard cursor), then the first
        // selected, else the beginning.
        let validExplicit = explicitID.flatMap { idToIndex[$0] != nil ? $0 : nil }
        let start = validExplicit ?? visibleIDs.first { selectedIDs.contains($0) }
        onStartCull(start, filter)
    }

    /// Scrolls the culled asset back into view when returning from the deck.
    /// One-shot per grid appearance so later reloads don't yank the scroll.
    private func revealIfNeeded(using reader: ScrollViewProxy) {
        guard !didReveal, let revealID, idToIndex[revealID] != nil else { return }
        didReveal = true
        DispatchQueue.main.async {
            withAnimation(.easeInOut) {
                reader.scrollTo(revealID, anchor: .center)
            }
            anchorID = revealID
            cursorID = revealID
        }
    }

    /// Asks before trashing `ids`; the dialog's button runs `trashTargets`.
    private func requestTrash(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        trashTargetIDs = ids
        confirmTrash = true
    }

    private func trashTargets() {
        let targets = visibleAssets.filter { trashTargetIDs.contains($0.id) }
        trashTargetIDs = []
        guard !targets.isEmpty, let client = settings.client else { return }
        let ids = Set(targets.map(\.id))
        let serverIDs = targets.idsIncludingLivePhotoPairs
        allAssets.removeAll { ids.contains($0.id) }
        recomputeVisibleAssets()
        stats.recordTrashed(count: targets.count)
        if allAssets.isEmpty { phase = .empty }
        let alsoDeleteLocally = settings.alsoDeleteFromPhotos
        Task {
            do {
                try await client.trashAssets(ids: serverIDs)
                onChanged(targets.count)
                // Same rule as the deck: trashing also removes the local copy.
                if alsoDeleteLocally {
                    let remain = await TrashPurger.deleteLocalCopies(of: targets)
                    if remain {
                        toast = String(localized: "Trashed on Immich; local Photos copies were kept.")
                    }
                }
            } catch {
                // The request failed: put back this batch only, in load order.
                let present = Set(allAssets.map(\.id))
                allAssets = (allAssets + targets.filter { !present.contains($0.id) })
                    .sorted { (loadOrder[$0.id] ?? .max) < (loadOrder[$1.id] ?? .max) }
                recomputeVisibleAssets()
                stats.recordTrashed(count: -targets.count)
                if phase == .empty, !allAssets.isEmpty { phase = .loaded }
                actionError = error.localizedDescription
            }
        }
    }

    private func toggleFavorite(for targetIDs: Set<String>) {
        let allFav = targetIDs.allSatisfy { states[$0]?.isFavorite == true }
        setFavorite(!allFav, for: targetIDs)
    }

    private func setFavorite(_ favorite: Bool, for targetIDs: Set<String>) {
        let ids = visibleAssets.filter { targetIDs.contains($0.id) }.map(\.id)
        guard !ids.isEmpty, let client = settings.client else { return }
        Task {
            do {
                try await client.setFavorite(ids: ids, isFavorite: favorite)
                for id in ids { states[id, default: AssetCullState()].isFavorite = favorite }
                toast = favorite
                    ? String(localized: "Favorited ^[\(ids.count) item](inflect: true)")
                    : String(localized: "Unfavorited ^[\(ids.count) item](inflect: true)")
            } catch {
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

    private func add(_ targetIDs: Set<String>, to album: ImmichAlbum) {
        let ids = visibleAssets.filter { targetIDs.contains($0.id) }.map(\.id)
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

    /// Progressive initial load: fetches page 1 (250 items) so the grid renders
    /// immediately without stalling macOS on 5,000 items, then pages more on
    /// demand while scrolling (or until `revealID` is found).
    private func load() async {
        guard let client = settings.client else { phase = .failed("Not connected."); return }
        phase = .loading
        allAssets = []
        visibleAssets = []
        visibleIDs = []
        idToIndex = [:]
        states = [:]
        loadOrder = [:]
        seenIDs = []
        nextPage = nil
        isLoadingMore = false
        selectedIDs = []
        anchorID = nil
        cursorID = nil
        if !didSetInitialFilter {
            filter = initialFilter ?? settings.mediaFilter
            didSetInitialFilter = true
        }
        do {
            try await fetchPage(1, client: client)
            phase = allAssets.isEmpty ? .empty : .loaded

            // If returning from the deck to an asset beyond page 1, continue
            // paging smoothly until it's loaded so we can scroll back to it.
            if let revealID, !didReveal {
                while idToIndex[revealID] == nil, let page = nextPage, allAssets.count < Self.maxAssets {
                    try Task.checkCancellation()
                    try await fetchPage(page, client: client)
                }
                if idToIndex[revealID] != nil {
                    scrollTarget = revealID
                    anchorID = revealID
                    cursorID = revealID
                    didReveal = true
                }
            }

            await seedStates(client: client)
        } catch is CancellationError {
            return
        } catch let urlError as URLError where urlError.code == .cancelled {
            return
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func loadNextPage() async {
        guard !isLoadingMore, let page = nextPage, allAssets.count < Self.maxAssets,
              let client = settings.client else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            try await fetchPage(page, client: client)
        } catch {
            // Leave nextPage intact so scrolling can retry on transient errors.
        }
    }

    private func fetchPage(_ page: Int, client: ImmichClient) async throws {
        let result = try await client.searchAssets(
            page: page, size: ImmichClient.pageSize, order: settings.order.apiValue,
            albumIDs: selection.albumIDs, tagIDs: nil,
            isNotInAlbum: selection.isNotInAlbum ? true : nil,
            visibility: "timeline", withExif: false
        )
        try Task.checkCancellation()
        let remainingBudget = max(0, Self.maxAssets - allAssets.count)
        var added: [ImmichAsset] = []
        added.reserveCapacity(min(result.assets.items.count, remainingBudget))
        for item in result.assets.items where (item.type == .image || item.type == .video) && seenIDs.insert(item.id).inserted {
            added.append(item)
            if added.count >= remainingBudget { break }
        }
        let baseIndex = allAssets.count
        for (offset, asset) in added.enumerated() {
            loadOrder[asset.id] = baseIndex + offset
        }
        allAssets += added
        if !checkedIDs.isEmpty || !albumMemberIDs.isEmpty || added.contains(where: { $0.isFavorite == true }) {
            let pageStates = AssetStateSeeder.states(for: added, checkedIDs: checkedIDs, albumMemberIDs: albumMemberIDs)
            for (id, state) in pageStates { states[id] = state }
        }
        if let next = result.assets.nextPage, let nextInt = Int(next), nextInt > page,
           allAssets.count < Self.maxAssets {
            nextPage = nextInt
        } else {
            nextPage = nil
        }
        recomputeVisibleAssets()
    }

    /// Same badges, same rules as the deck — runs at `.utility` priority so
    /// initial thumbnails and UI interaction stay completely responsive.
    private func seedStates(client: ImmichClient) async {
        let tagValues = settings.checkedTagNames + [settings.markTagName]
        let destAlbumID = settings.destinationAlbumID
        let albumIDs = selection.albumIDs
        let notInAlbum = selection.isNotInAlbum ? true : nil
        let (checked, members) = await Task.detached(priority: .utility) { () -> (Set<String>, Set<String>) in
            async let checkedTask = try? AssetStateSeeder.checkedIDs(
                client: client, tagValues: tagValues, albumIDs: albumIDs, isNotInAlbum: notInAlbum
            )
            async let membersTask = try? AssetStateSeeder.albumMemberIDs(client: client, albumID: destAlbumID)
            return await (checkedTask ?? [], membersTask ?? [])
        }.value
        guard !Task.isCancelled else { return }
        checkedIDs = checked
        albumMemberIDs = members
        states = AssetStateSeeder.states(for: allAssets, checkedIDs: checked, albumMemberIDs: members)
        if hideCulled { recomputeVisibleAssets() }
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
