import SwiftUI
import AppKit

/// Non-observable scratchpad for layout bounds, paging bookkeeping, and drag
/// anchors so scroll frames and page fetches never trigger extra SwiftUI
/// invalidations or hundreds of per-item `@State` writes.
@MainActor
private final class GridScratchStore {
    /// Bounds of the `LazyVGrid` in the `"grid"` (ScrollView) coordinate space.
    var gridBounds: CGRect = .zero
    var seenIDs: Set<String> = []
    /// Each asset's position in the fetch, for putting a failed trash back.
    var loadOrder: [String: Int] = [:]
    var checkedIDs: Set<String> = []
    var albumMemberIDs: Set<String> = []
    /// Keeps page reads and requests that shrink the list from overlapping,
    /// which is what makes the grid's `PageCursor` exact.
    let listGate = SerialGate()
    var marqueeStart: CGPoint?
    var marqueeBase: Set<String> = []
    var loadGeneration: UInt64 = 0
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
    @State private var cursor = PageCursor()
    /// The last "load more" failed; stops the automatic retry on an empty grid.
    @State private var loadMoreFailed = false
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

    // Marquee overlay rect, in the "grid" coordinate space.
    @State private var marqueeRect: CGRect?
    @State private var scratch = GridScratchStore()

    @State private var gridWidth: CGFloat = 0
    @State private var columnCount = 1
    @State private var confirmTrash = false
    @State private var showMovePicker = false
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
    /// Start fetching the next page once the user scrolls within this many
    /// items of the end of the currently loaded grid.
    private static let prefetchThreshold = 40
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
            .task(id: "\(selection.id)|\(refreshToken)|\(settings.order.rawValue)") { await load() }
            .onChange(of: filter) { _, _ in
                recomputeVisibleAssets()
                loadMoreIfSparse()
            }
            .onChange(of: hideCulled) { _, _ in
                recomputeVisibleAssets()
                loadMoreIfSparse()
            }
            .onChange(of: settings.thumbnailSize) { _, _ in updateColumnCount(for: effectiveGridWidth) }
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
            if hasMorePages && allAssets.count < Self.maxAssets && loadMoreFailed {
                ContentUnavailableView {
                    Label("Couldn't load photos", systemImage: "wifi.exclamationmark")
                } actions: {
                    Button("Retry") { Task { await loadNextPage() } }
                }
            } else if hasMorePages && allAssets.count < Self.maxAssets {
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

    private var hasMorePages: Bool { cursor.nextPage != nil }

    private var subtitle: String {
        // The selection count is already in the bottom bar.
        guard phase == .loaded else { return "" }
        let suffix = hasMorePages && allAssets.count < Self.maxAssets ? "+" : ""
        return String(inflected: "^[\(visibleAssets.count) item](inflect: true)\(suffix)")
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
                            .onAppear {
                                loadMoreIfNearEnd(assetID: asset.id)
                            }
                            .onTapGesture { handleClick(asset) }
                            .contextMenu { contextMenu(for: asset) }
                        }
                    }
                    .background(gridBoundsReader)
                    .padding(spacing)
                    if hasMorePages && allAssets.count < Self.maxAssets {
                        Group {
                            if isLoadingMore {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("Loading more…")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            } else {
                                Button("Load More") {
                                    Task { await loadNextPage() }
                                }
                                .buttonStyle(.borderless)
                                .font(.footnote)
                            }
                        }
                        .padding(.vertical, 12)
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
                .onPreferenceChange(GridBoundsKey.self) { bounds in
                    scratch.gridBounds = bounds
                    if bounds.width > 0 {
                        updateColumnCount(for: bounds.width)
                    }
                }
                .onChange(of: proxy.size.width) { _, width in
                    gridWidth = width
                    updateColumnCount(for: effectiveGridWidth)
                }
                .onAppear {
                    gridWidth = proxy.size.width
                    updateColumnCount(for: effectiveGridWidth)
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

    private var effectiveGridWidth: CGFloat {
        scratch.gridBounds.width > 0 ? scratch.gridBounds.width : max(0, gridWidth - 2 * spacing)
    }

    private func updateColumnCount(for innerWidth: CGFloat) {
        let cols = AdaptiveGridGeometry(
            gridWidth: innerWidth,
            minItemSize: settings.thumbnailSize,
            spacing: spacing
        ).columnCount
        if cols != columnCount {
            columnCount = cols
        }
    }

    // MARK: Grid bounds collection

    /// Single container-level geometry probe (never one per cell). Updates
    /// `scratch.gridBounds` in O(1) so marquee drag maps viewport points to
    /// grid-local cell indices without per-cell PreferenceKey fan-out.
    private var gridBoundsReader: some View {
        GeometryReader { geo in
            Color.clear.preference(key: GridBoundsKey.self,
                                   value: geo.frame(in: .named("grid")))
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
                if scratch.marqueeStart == nil {
                    scratch.marqueeStart = value.startLocation
                    // Additive when a modifier is held at drag start.
                    let mods = NSEvent.modifierFlags
                    scratch.marqueeBase = (mods.contains(.command) || mods.contains(.shift)) ? selectedIDs : []
                }
                let rect = CGRect(start: scratch.marqueeStart!, end: value.location)
                marqueeRect = rect
                let bounds = scratch.gridBounds
                let localRect = rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
                let geometry = AdaptiveGridGeometry(
                    gridWidth: effectiveGridWidth,
                    minItemSize: settings.thumbnailSize,
                    spacing: spacing
                )
                let indices = geometry.hitIndices(in: localRect, itemCount: visibleIDs.count)
                let hit = Set(indices.map { visibleIDs[$0] })
                let updated = scratch.marqueeBase.union(hit)
                if updated != selectedIDs {
                    selectedIDs = updated
                }
                if let firstIndex = indices.first {
                    let first = visibleIDs[firstIndex]
                    anchorID = first
                    cursorID = first
                }
            }
            .onEnded { _ in
                scratch.marqueeStart = nil
                marqueeRect = nil
                scratch.marqueeBase = []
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
                if selection == .screenshots, let target = configuredScreenshotsAlbum {
                    Button {
                        move(selectedIDs, to: target)
                    } label: {
                        Label("Move to \(target.displayName)", systemImage: "folder.badge.plus")
                    }
                }
                Button {
                    showMovePicker.toggle()
                } label: {
                    Label("Move to Album…", systemImage: "folder")
                }
                .disabled(addableAlbums.isEmpty)
                .popover(isPresented: $showMovePicker, arrowEdge: .top) {
                    QuickAlbumPickerMacView(
                        albums: addableAlbums,
                        recentAlbumIDs: settings.recentAlbumIDs,
                        onSelect: { album in
                            showMovePicker = false
                            move(selectedIDs, to: album)
                        },
                        onDismiss: { showMovePicker = false }
                    )
                }
                Button {
                    markAsCulled(selectedIDs)
                } label: {
                    Label("Mark as Culled", systemImage: "checkmark.circle")
                }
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
                Picker("Sort", selection: Binding(
                    get: { settings.order },
                    set: { settings.order = $0 }
                )) {
                    ForEach(CullOrder.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.inline)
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
        String(inflected: "Move ^[\(trashTargetIDs.count) item](inflect: true) to the Immich trash?")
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
        if selection == .screenshots, let target = configuredScreenshotsAlbum {
            Button("Move to \(target.displayName)", systemImage: "folder.badge.plus") {
                move(ids, to: target)
            }
        }
        Menu("Move to Album") {
            if addableAlbums.isEmpty {
                Text("No other albums")
            } else {
                ForEach(addableAlbums) { album in
                    Button(album.displayName) { move(ids, to: album) }
                }
            }
        }
        if let webURL = settings.serverURL?.appending(path: "photos/\(asset.id)") {
            Button("Open in Immich Web", systemImage: "safari") {
                openURL(webURL)
            }
        }
        Button("Mark as Culled", systemImage: "checkmark.circle") {
            markAsCulled(ids)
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
        if settings.skipTrashConfirmation {
            trashTargets()
        } else {
            confirmTrash = true
        }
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
        showEmptyOrLoadMore()
        let generation = scratch.loadGeneration
        let alsoDeleteLocally = settings.alsoDeleteFromPhotos
        QuitGuard.shared.run {
            do {
                try await shrinkingList(by: targets.count) {
                    try await client.trashAssets(ids: serverIDs)
                }
                onChanged(targets.count)
                // Same rule as the deck: trashing also removes the local copy.
                if alsoDeleteLocally {
                    let remain = await TrashPurger.deleteLocalCopies(of: targets)
                    if remain {
                        toast = String(localized: "Trashed on Immich; local Photos copies were kept.")
                    }
                }
            } catch {
                stats.recordTrashed(count: -targets.count)
                actionError = error.localizedDescription
                // Reloaded since: the fresh list already has them.
                guard scratch.loadGeneration == generation else { return }
                // The request failed: put back this batch only, in load order.
                let present = Set(allAssets.map(\.id))
                allAssets = (allAssets + targets.filter { !present.contains($0.id) })
                    .sorted { (scratch.loadOrder[$0.id] ?? .max) < (scratch.loadOrder[$1.id] ?? .max) }
                recomputeVisibleAssets()
                if phase == .empty, !allAssets.isEmpty { phase = .loaded }
            }
        }
    }

    private func markAsCulled(_ targetIDs: Set<String>) {
        let ids = visibleAssets.filter { targetIDs.contains($0.id) }.map(\.id)
        guard !ids.isEmpty, let client = settings.client else { return }
        let tagName = settings.markTagName
        QuitGuard.shared.run {
            do {
                let tag = try await client.upsertTag(value: tagName)
                try await client.tagAssets(tagID: tag.id, assetIDs: ids)
                scratch.checkedIDs.formUnion(ids)
                for id in ids { states[id, default: AssetCullState()].isChecked = true }
                if hideCulled {
                    recomputeVisibleAssets()
                    loadMoreIfSparse()
                }
                toast = String(localized: "Marked \(String(inflected: "^[\(ids.count) item](inflect: true)")) as \(tagName)")
                selectedIDs = []
            } catch {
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
        QuitGuard.shared.run {
            do {
                try await client.setFavorite(ids: ids, isFavorite: favorite)
                for id in ids { states[id, default: AssetCullState()].isFavorite = favorite }
                toast = favorite
                    ? String(inflected: "Favorited ^[\(ids.count) item](inflect: true)")
                    : String(inflected: "Unfavorited ^[\(ids.count) item](inflect: true)")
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

    private var configuredScreenshotsAlbum: ImmichAlbum? {
        guard !settings.screenshotsAlbumID.isEmpty else { return nil }
        return albums.first { $0.id == settings.screenshotsAlbumID }
    }

    private func add(_ targetIDs: Set<String>, to album: ImmichAlbum) {
        let ids = visibleAssets.filter { targetIDs.contains($0.id) }.map(\.id)
        guard !ids.isEmpty, let client = settings.client else { return }
        QuitGuard.shared.run {
            do {
                var change = AlbumChange()
                // Filing a photo takes it out of the "not in any album" list.
                try await shrinkingList(by: selection.isNotInAlbum ? ids.count : 0) {
                    change = try await client.addAssets(toAlbum: album.id, ids: ids)
                }
                try change.throwIfNoneApplied()
                // Mirror the destination-album badge when it's the configured one.
                if album.id == settings.destinationAlbumID {
                    for id in change.applied { states[id, default: AssetCullState()].isInDestinationAlbum = true }
                }
                toast = "Added \(change.applied.count) to \(album.displayName)"
                // Refused photos stay selected.
                selectedIDs = selectedIDs.intersection(change.failed.keys)
                actionError = change.failureMessage
                onChanged(0)
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func move(_ targetIDs: Set<String>, to album: ImmichAlbum) {
        let ids = visibleAssets.filter { targetIDs.contains($0.id) }.map(\.id)
        guard !ids.isEmpty, let client = settings.client else { return }
        QuitGuard.shared.run {
            do {
                var change = AlbumChange()
                try await shrinkingList(by: ids.count) {
                    change = try await client.moveAssets(ids: ids, toAlbum: album.id,
                                                         fromAlbums: selection.albumIDs ?? [])
                }
                try change.throwIfNoneApplied()
                settings.recordRecentAlbum(album.id)
                let movedSet = change.applied
                if case .entireLibrary = selection {
                    if album.id == settings.destinationAlbumID {
                        for id in movedSet { states[id, default: AssetCullState()].isInDestinationAlbum = true }
                    }
                    selectedIDs.subtract(movedSet)
                } else {
                    allAssets.removeAll { movedSet.contains($0.id) }
                    recomputeVisibleAssets()
                    selectedIDs.subtract(movedSet)
                    showEmptyOrLoadMore()
                }
                toast = String(localized: "Moved \(String(inflected: "^[\(movedSet.count) item](inflect: true)")) to \(album.displayName)")
                actionError = change.failureMessage
                onChanged(0)
            } catch {
                actionError = error.localizedDescription
                // Photos may have reached the album before it failed (e.g. the
                // source refused to let them go), so the counts can be stale.
                onChanged(0)
            }
        }
    }

    /// After photos left the grid: only "nothing here" once every page is in.
    private func showEmptyOrLoadMore() {
        if allAssets.isEmpty, !hasMorePages {
            phase = .empty
        } else {
            loadMoreIfSparse()
        }
    }

    /// Sends a request that takes `count` photos out of the list being paged,
    /// and moves the cursor back by as many. Also after a failure: a request
    /// that timed out may still have gone through.
    private func shrinkingList(by count: Int, _ work: @MainActor () async throws -> Void) async throws {
        try await scratch.listGate.run {
            defer { cursor.itemsRemoved(count) }
            try await work()
        }
    }

    // MARK: Loading

    /// Progressive initial load: fetches page 1 (250 items) so the grid renders
    /// immediately without stalling macOS on 5,000 items, then pages more on
    /// demand while scrolling (or until `revealID` is found).
    private func load() async {
        guard let client = settings.client else { phase = .failed("Not connected."); return }
        scratch.loadGeneration &+= 1
        let generation = scratch.loadGeneration
        phase = .loading
        allAssets = []
        visibleAssets = []
        visibleIDs = []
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
        anchorID = nil
        cursorID = nil
        if !didSetInitialFilter {
            filter = initialFilter ?? settings.mediaFilter
            didSetInitialFilter = true
        }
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
            phase = allAssets.isEmpty ? .empty : .loaded

            // If returning from the deck to an asset beyond page 1, continue
            // paging smoothly until it's loaded so we can scroll back to it.
            if let revealID, !didReveal {
                while idToIndex[revealID] == nil, hasMorePages,
                      allAssets.count < Self.maxAssets, scratch.loadGeneration == generation {
                    try Task.checkCancellation()
                    try await fetchPage(client: client, generation: generation)
                }
                if idToIndex[revealID] != nil {
                    scrollTarget = revealID
                    anchorID = revealID
                    cursorID = revealID
                    didReveal = true
                }
            }

            await seedStates(client: client, generation: generation)
        } catch is CancellationError {
            return
        } catch let urlError as URLError where urlError.code == .cancelled {
            return
        } catch {
            guard scratch.loadGeneration == generation else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    /// Triggers pagination when a cell near the end of the loaded list appears
    /// inside `LazyVGrid`. Unlike a footer `.onAppear` outside `LazyVGrid`
    /// (which fires once eagerly on load and never again), cell `.onAppear`
    /// fires lazily as the user scrolls past each 250-item page boundary.
    private func loadMoreIfNearEnd(assetID: String) {
        guard !isLoadingMore,
              hasMorePages,
              allAssets.count < Self.maxAssets,
              let idx = idToIndex[assetID],
              idx >= visibleAssets.count - Self.prefetchThreshold else { return }
        Task { await loadNextPage() }
    }

    /// If an active filter or `hideCulled` leaves fewer than one screenful of
    /// items visible, fetch another page so the user can keep browsing.
    private func loadMoreIfSparse() {
        guard phase == .loaded,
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
            // Keep paging if a filter / `hideCulled` hid every item on the
            // fetched page, so scrolling or clicking "Load More" always makes
            // visible progress until exhausted or capped.
            while hasMorePages,
                  allAssets.count < Self.maxAssets,
                  scratch.loadGeneration == generation {
                try Task.checkCancellation()
                try await fetchPage(client: client, generation: generation)
                if visibleAssets.count > beforeVisible { break }
                await Task.yield()
            }
        } catch {
            // The cursor hasn't moved, so scrolling or "Load More" can retry.
            if !Task.isCancelled { loadMoreFailed = true }
        }
    }

    private func fetchPage(client: ImmichClient, generation: UInt64) async throws {
        try await scratch.listGate.run {
            // Read inside the gate: a removal ahead of us may have moved it.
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
        // Cut short by the cap: the rest of this page is still unread.
        if allAssets.count < Self.maxAssets {
            cursor.finish(page: page, serverHasMore: result.hasMore(after: page))
        }
        recomputeVisibleAssets()
    }

    /// Same badges, same rules as the deck — runs at `.utility` priority so
    /// initial thumbnails and UI interaction stay completely responsive.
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
        if checked == nil { toast = String(localized: "Couldn't check which photos are culled.") }
        scratch.checkedIDs = checked ?? []
        scratch.albumMemberIDs = members
        states = AssetStateSeeder.states(for: allAssets, checkedIDs: checked ?? [], albumMemberIDs: members)
        if hideCulled {
            recomputeVisibleAssets()
            loadMoreIfSparse()
        }
    }
}

/// Publishes the single `LazyVGrid` container's bounds in the `"grid"` coordinate space.
private struct GridBoundsKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

private extension CGRect {
    init(start: CGPoint, end: CGPoint) {
        self.init(x: min(start.x, end.x), y: min(start.y, end.y),
                  width: abs(start.x - end.x), height: abs(start.y - end.y))
    }
}
