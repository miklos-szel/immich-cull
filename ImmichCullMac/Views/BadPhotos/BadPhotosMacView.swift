import SwiftUI
import AppKit

@MainActor
private final class BadPhotosGridScratch {
    var gridBounds: CGRect = .zero
    var marqueeStart: CGPoint?
    var marqueeBase: Set<String> = []
}

/// Sidebar tool for finding and reviewing blurry, low-resolution, poorly
/// exposed, low-quality, or broken photos. Uses the same safe Mark → Batch
/// Delete All workflow as Similar Photos, and tags kept items with
/// `settings.badReviewTagName` so they stay hidden unless *Offer Already-Reviewed*
/// is turned on in the toolbar.
struct BadPhotosMacView: View {
    @Bindable var session: BadPhotosSession
    let albums: [ImmichAlbum]
    var revealID: String? = nil
    let onStartCull: (_ startAssetID: String?) -> Void
    let onTrashed: (_ count: Int) -> Void

    @Environment(SettingsStore.self) private var settings
    @Environment(StatsStore.self) private var stats
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    @State private var selectedIDs: Set<String> = []
    @State private var anchorID: String?
    @State private var cursorID: String?
    @State private var scrollTarget: String?
    @State private var marqueeRect: CGRect?
    @State private var scratch = BadPhotosGridScratch()
    @State private var gridWidth: CGFloat = 0
    @State private var columnCount = 1
    @State private var confirmDeleteAll = false
    @State private var showMovePicker = false
    @State private var isDeleting = false
    @State private var isMoving = false
    @State private var actionError: String?
    @State private var toast: String?
    @FocusState private var gridFocused: Bool

    private let spacing: CGFloat = 8
    private static let thumbRange: ClosedRange<Double> = 100...280
    private static let thumbStep: Double = 20

    private var visibleIDs: [String] { session.candidates.map(\.id) }
    private var idToIndex: [String: Int] {
        Dictionary(uniqueKeysWithValues: visibleIDs.enumerated().map { ($1, $0) })
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Bad Photos")
            .navigationSubtitle(subtitle)
            .toolbar { toolbarContent }
            .task(id: scanKey) {
                guard session.lastScanKey != scanKey else { return }
                await runScan()
            }
            .onChange(of: session.sensitivity) { _, _ in session.rebuildCandidates() }
            .onChange(of: session.issueFilter) { _, _ in session.rebuildCandidates() }
            .onChange(of: session.sortOrder) { _, _ in session.rebuildCandidates() }
            .onChange(of: session.candidates) { _, list in
                let valid = Set(list.map(\.id))
                selectedIDs.formIntersection(valid)
                if let cursorID, !valid.contains(cursorID) { self.cursorID = nil }
                if let anchorID, !valid.contains(anchorID) { self.anchorID = nil }
            }
            .onChange(of: session.errorMessage) { _, message in
                guard let message else { return }
                actionError = message
                session.errorMessage = nil
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if session.phase == .ready && !session.candidates.isEmpty {
                        selectionBar
                    }
                    if !session.marked.isEmpty || session.canUndo || isDeleting {
                        MarkedForDeletionBarView(
                            marked: session.marked,
                            client: settings.client,
                            apiKey: settings.apiKey,
                            canUndo: session.canUndo,
                            isDeleting: isDeleting,
                            onUnmark: { session.unmark($0) },
                            onUndo: undoAction,
                            onDeleteAll: {
                                if settings.skipTrashConfirmation {
                                    deleteAll()
                                } else {
                                    confirmDeleteAll = true
                                }
                            }
                        )
                    }
                }
            }
            .confirmationDialog(deleteAllPrompt, isPresented: $confirmDeleteAll, titleVisibility: .visible) {
                Button("Move to Trash", role: .destructive, action: deleteAll)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(deleteAllMessage)
            }
            .overlay(alignment: .top) {
                if let toast {
                    Text(toast)
                        .font(.callout)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.thinMaterial, in: .capsule)
                        .shadow(radius: 4)
                        .padding(.top, 10)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                        .task(id: toast) {
                            try? await Task.sleep(for: .seconds(3))
                            guard !Task.isCancelled else { return }
                            withAnimation { self.toast = nil }
                        }
                }
            }
            .animation(reduceMotion ? nil : .default, value: toast)
            .alert("Something went wrong", isPresented: Binding(
                get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(actionError ?? "")
            }
            .focusedSceneValue(\.trashCommand, TrashCommand(
                title: selectedIDs.count > 1 ? String(localized: "Mark \(selectedIDs.count) Photos for Deletion")
                                             : String(localized: "Mark for Deletion"),
                isEnabled: !selectedIDs.isEmpty && session.phase == .ready && !isDeleting,
                perform: { markSelected() }
            ))
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch session.phase {
        case .idle, .loading:
            ProgressView("Loading photos…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .analyzing(let done, let total):
            ProgressView(value: Double(done), total: Double(max(total, 1))) {
                Text("Checking sharpness, exposure, resolution, and quality…")
            } currentValueLabel: {
                Text("\(done) of \(total)")
            }
            .frame(width: 360)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't scan photos", systemImage: "wifi.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                Button("Retry") {
                    session.invalidateCache()
                    session.scanGeneration += 1
                }
            }
        case .ready where session.candidates.isEmpty:
            ContentUnavailableView {
                Label(emptyTitle, systemImage: "checkmark.seal")
            } description: {
                Text(emptyDescription)
            }
        case .ready:
            VStack(spacing: 0) {
                filterChipBar
                Divider()
                grid
            }
        }
    }

    private var filterChipBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chipButton(title: String(localized: "All (\(session.totalFlaggedCount))"),
                           systemImage: "square.grid.2x2",
                           isSelected: session.issueFilter == nil) {
                    session.issueFilter = nil
                }
                ForEach(BadPhotoIssue.allCases) { issue in
                    let count = session.issueCounts[issue] ?? 0
                    if count > 0 {
                        chipButton(title: "\(issue.label) (\(count))",
                                   systemImage: issue.systemImage,
                                   isSelected: session.issueFilter == issue) {
                            session.issueFilter = (session.issueFilter == issue) ? nil : issue
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(.bar)
    }

    private func chipButton(title: String, systemImage: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(isSelected ? Color.accentColor : Color.secondary.opacity(0.14), in: .capsule)
                .foregroundStyle(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private var grid: some View {
        let client = settings.client
        return GeometryReader { proxy in
            ScrollViewReader { reader in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: settings.thumbnailSize), spacing: spacing)],
                              spacing: spacing) {
                        ForEach(session.candidates) { candidate in
                            BadPhotoCardView(
                                candidate: candidate,
                                client: client,
                                apiKey: settings.apiKey,
                                isSelected: selectedIDs.contains(candidate.id),
                                isCursor: cursorID == candidate.id
                            )
                            .id(candidate.id)
                            .onTapGesture(count: 2) {
                                onStartCull(candidate.id)
                            }
                            .onTapGesture(count: 1) {
                                handleClick(candidate)
                            }
                            .contextMenu { contextMenu(for: candidate) }
                        }
                    }
                    .background(gridBoundsReader)
                    .padding(spacing)
                }
                .coordinateSpace(.named("badGrid"))
                .overlay(alignment: .topLeading) { marqueeOverlay }
                .gesture(marqueeGesture)
                .onPreferenceChange(BadGridBoundsKey.self) { bounds in
                    scratch.gridBounds = bounds
                    if bounds.width > 0 { updateColumnCount(for: bounds.width) }
                }
                .onChange(of: proxy.size.width) { _, width in
                    gridWidth = width
                    updateColumnCount(for: effectiveGridWidth)
                }
                .onAppear {
                    gridWidth = proxy.size.width
                    updateColumnCount(for: effectiveGridWidth)
                    if let revealID {
                        cursorID = revealID
                        scrollTarget = revealID
                    }
                }
                .onChange(of: revealID) { _, id in
                    guard let id else { return }
                    cursorID = id
                    scrollTarget = id
                }
                .onChange(of: scrollTarget) { _, id in
                    guard let id else { return }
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
        if cols != columnCount { columnCount = cols }
    }

    private var gridBoundsReader: some View {
        GeometryReader { geo in
            Color.clear.preference(key: BadGridBoundsKey.self,
                                   value: geo.frame(in: .named("badGrid")))
        }
    }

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
        DragGesture(minimumDistance: 8, coordinateSpace: .named("badGrid"))
            .onChanged { value in
                if scratch.marqueeStart == nil {
                    scratch.marqueeStart = value.startLocation
                    let mods = NSEvent.modifierFlags
                    scratch.marqueeBase = (mods.contains(.command) || mods.contains(.shift)) ? selectedIDs : []
                }
                let start = scratch.marqueeStart!
                let rect = CGRect(x: min(start.x, value.location.x),
                                  y: min(start.y, value.location.y),
                                  width: abs(start.x - value.location.x),
                                  height: abs(start.y - value.location.y))
                marqueeRect = rect
                let bounds = scratch.gridBounds
                let localRect = rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
                let geo = AdaptiveGridGeometry(gridWidth: effectiveGridWidth,
                                               minItemSize: settings.thumbnailSize,
                                               spacing: spacing)
                let ids = visibleIDs
                let indices = geo.hitIndices(in: localRect, itemCount: ids.count)
                let hit = Set(indices.map { ids[$0] })
                let updated = scratch.marqueeBase.union(hit)
                if updated != selectedIDs { selectedIDs = updated }
                if let firstIndex = indices.first {
                    anchorID = ids[firstIndex]
                    cursorID = ids[firstIndex]
                }
            }
            .onEnded { _ in
                scratch.marqueeStart = nil
                marqueeRect = nil
                scratch.marqueeBase = []
                gridFocused = true
            }
    }

    // MARK: Selection bar

    private var selectionBar: some View {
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
                Button("Keep (Reviewed)", systemImage: "checkmark.circle") {
                    keepSelected()
                }
                .help("Keep selected photos and hide them from future scans (K)")
                Button("Move to Album…", systemImage: "folder") {
                    showMovePicker.toggle()
                }
                .disabled(albums.isEmpty || isDeleting || isMoving)
                .popover(isPresented: $showMovePicker, arrowEdge: .top) {
                    QuickAlbumPickerMacView(
                        albums: albums,
                        recentAlbumIDs: settings.recentAlbumIDs,
                        onSelect: { album in
                            showMovePicker = false
                            let targets = session.candidates.filter { selectedIDs.contains($0.id) }.map(\.asset)
                            move(targets, to: album)
                        },
                        onDismiss: { showMovePicker = false }
                    )
                }
                Button(role: .destructive) {
                    markSelected()
                } label: {
                    Label("Mark \(selectedIDs.count) for Deletion", systemImage: "trash")
                }
            } else {
                Text("Select photos, press Return or Space to cull, K to keep, or \(settings.shortcut(for: .trash).displayString) to mark for deletion")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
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
                .frame(width: 96)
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

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup {
            Menu {
                Picker("Search In", selection: scopeIDBinding) {
                    Text("Entire Library").tag(AlbumSelection.entireLibrary.id)
                    Text("Not in Any Album").tag(AlbumSelection.notInAnyAlbum.id)
                    if !albums.isEmpty {
                        Divider()
                        ForEach(albums) { album in
                            Text(album.displayName).tag(album.id)
                        }
                    }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "photo.on.rectangle.angled")
                    Text(session.scope.title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 110, alignment: .leading)
                }
            }
            .fixedSize()

            Menu {
                Picker("Sensitivity", selection: $session.sensitivity) {
                    ForEach(PhotoQualitySensitivity.allCases) { level in
                        Text(level.label).tag(level)
                    }
                }
                .pickerStyle(.inline)
                Divider()
                Picker("Sort", selection: $session.sortOrder) {
                    ForEach(BadPhotoSortOrder.allCases) { order in
                        Text(order.label).tag(order)
                    }
                }
                .pickerStyle(.inline)
                Divider()
                // In here rather than a menu of its own: at the window's minimum
                // width a third menu overflowed the toolbar, and macOS then
                // re-laid it out forever, at 100% CPU.
                Toggle("Offer Already-Reviewed", isOn: Binding(
                    get: { settings.offerReviewedBad },
                    set: { settings.offerReviewedBad = $0 }
                ))
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "slider.horizontal.3")
                    Text(session.sensitivity.label)
                    if settings.offerReviewedBad {
                        Image(systemName: "eye")
                            .accessibilityLabel("Including already-reviewed photos")
                    }
                }
            }
            .fixedSize()
            .help(session.sensitivity.summary)

            if !session.candidates.isEmpty {
                Button(selectedIDs.count == session.candidates.count ? "Deselect All" : "Select All") {
                    selectedIDs = selectedIDs.count == session.candidates.count ? [] : Set(visibleIDs)
                }
            }

            Button {
                session.invalidateCache()
                session.scanGeneration += 1
            } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
            }
            .help("Scan again (marked photos stay marked)")

            Button {
                onStartCull(nil)
            } label: {
                Label("Start Culling", systemImage: "play.fill")
            }
            .disabled(session.candidates.isEmpty)
        }
    }

    // MARK: Context menu & interaction

    @ViewBuilder
    private func contextMenu(for candidate: BadPhotoCandidate) -> some View {
        let targets = selectedIDs.contains(candidate.id)
            ? session.candidates.filter { selectedIDs.contains($0.id) }.map(\.asset)
            : [candidate.asset]
        Button("Cull from Here", systemImage: "rectangle.portrait.on.rectangle.portrait.angled") {
            onStartCull(candidate.id)
        }
        Button(targets.count == 1 ? String(localized: "Keep (Mark Reviewed)")
                                  : String(localized: "Keep \(targets.count) Photos (Mark Reviewed)"),
               systemImage: "checkmark.circle") {
            keepAssets(targets)
        }
        Menu("Move to Album") {
            if albums.isEmpty {
                Text("No albums on server")
            } else {
                ForEach(albums) { album in
                    Button(album.displayName) { move(targets, to: album) }
                }
            }
        }
        if let webURL = settings.serverURL?.appending(path: "photos/\(candidate.asset.id)") {
            Button("Open in Immich Web", systemImage: "safari") { openURL(webURL) }
        }
        Divider()
        Button(targets.count == 1 ? String(localized: "Mark for Deletion")
                                  : String(localized: "Mark \(targets.count) for Deletion"),
               systemImage: "trash", role: .destructive) {
            markAssets(targets)
        }
    }

    private func handleClick(_ candidate: BadPhotoCandidate) {
        gridFocused = true
        let mods = NSEvent.modifierFlags
        if mods.contains(.command) {
            if selectedIDs.contains(candidate.id) { selectedIDs.remove(candidate.id) }
            else { selectedIDs.insert(candidate.id) }
            anchorID = candidate.id
        } else if mods.contains(.shift), let anchor = anchorID {
            let map = idToIndex
            if let a = map[anchor], let b = map[candidate.id] {
                let ids = visibleIDs
                selectedIDs = Set(ids[min(a, b)...max(a, b)])
            }
        } else {
            selectedIDs = [candidate.id]
            anchorID = candidate.id
        }
        cursorID = candidate.id
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        let ids = visibleIDs
        guard !ids.isEmpty else { return .ignored }
        if settings.matches(press, .selectAll) {
            selectedIDs = Set(ids)
            return .handled
        }
        if settings.matches(press, .trash), !selectedIDs.isEmpty {
            markSelected()
            return .handled
        }
        if settings.matches(press, .startCulling) {
            startCull()
            return .handled
        }
        if press.key == .space, press.modifiers.isEmpty {
            startCull()
            return .handled
        }
        if press.key == .escape, press.modifiers.isEmpty, !selectedIDs.isEmpty {
            selectedIDs = []
            return .handled
        }
        if press.modifiers.isEmpty, press.characters.lowercased() == "k", !selectedIDs.isEmpty {
            keepSelected()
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
        let ids = visibleIDs
        guard !ids.isEmpty else { return }
        let map = idToIndex
        let currentIndex = cursorID.flatMap { map[$0] } ?? 0
        let next = cursorID == nil ? 0 : min(max(currentIndex + delta, 0), ids.count - 1)
        let nextID = ids[next]
        if extend {
            let anchor = anchorID.flatMap { map[$0] } ?? currentIndex
            anchorID = ids[anchor]
            selectedIDs = Set(ids[min(anchor, next)...max(anchor, next)])
        } else {
            selectedIDs = [nextID]
            anchorID = nextID
        }
        cursorID = nextID
        scrollTarget = nextID
    }

    private func startCull() {
        let start = cursorID ?? visibleIDs.first { selectedIDs.contains($0) } ?? visibleIDs.first
        onStartCull(start)
    }

    // MARK: Actions

    private func markSelected() {
        let targets = session.candidates.filter { selectedIDs.contains($0.id) }.map(\.asset)
        markAssets(targets)
    }

    private func markAssets(_ assets: [ImmichAsset]) {
        let added = session.markForDeletion(assets)
        guard !added.isEmpty else { return }
        selectedIDs.subtract(added.map(\.id))
        toast = added.count == 1 ? String(localized: "Marked 1 photo for deletion")
                                 : String(localized: "Marked \(added.count) photos for deletion")
    }

    private func keepSelected() {
        let targets = session.candidates.filter { selectedIDs.contains($0.id) }.map(\.asset)
        keepAssets(targets)
    }

    private func keepAssets(_ assets: [ImmichAsset]) {
        guard !assets.isEmpty else { return }
        session.markAsReviewed(assets)
        selectedIDs.subtract(assets.map(\.id))
        toast = assets.count == 1 ? String(localized: "Kept 1 photo (marked reviewed)")
                                  : String(localized: "Kept \(assets.count) photos (marked reviewed)")
    }

    private func undoAction() {
        if let focus = session.undo() {
            cursorID = focus
            scrollTarget = focus
        }
    }

    private func deleteAll() {
        guard !isDeleting else { return }
        let alsoDeleteLocally = settings.alsoDeleteFromPhotos
        isDeleting = true
        QuitGuard.shared.run {
            defer { isDeleting = false }
            do {
                let trashed = try await session.commitMarked()
                guard !trashed.isEmpty else { return }
                toast = trashed.count == 1 ? String(localized: "Moved 1 photo to the trash")
                                           : String(localized: "Moved \(trashed.count) photos to the trash")
                stats.recordTrashed(count: trashed.count)
                onTrashed(trashed.count)
                if alsoDeleteLocally {
                    let remain = await TrashPurger.deleteLocalCopies(of: trashed)
                    if remain {
                        toast = String(localized: "Trashed on Immich; local Photos copies were kept.")
                    }
                }
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    // MARK: Scanning & copy

    private var scopeIDBinding: Binding<String> {
        Binding(
            get: { session.scope.id },
            set: { newID in
                if newID == AlbumSelection.entireLibrary.id {
                    session.scope = .entireLibrary
                } else if newID == AlbumSelection.notInAnyAlbum.id {
                    session.scope = .notInAnyAlbum
                } else if let album = albums.first(where: { $0.id == newID }) {
                    session.scope = .albums([album])
                }
            }
        )
    }

    private var reviewTags: ToolReviewTagSettings {
        ToolReviewTagSettings(reviewTagName: settings.badReviewTagName,
                              offerReviewed: settings.offerReviewedBad)
    }

    private var fetchOrder: CullOrder {
        session.sortOrder == .oldestFirst ? .oldestFirst : .newestFirst
    }

    private var scanKey: String {
        "\(session.scope.id)|\(reviewTags.reviewTagName)|\(reviewTags.offerReviewed)|\(fetchOrder.rawValue)|\(session.scanGeneration)"
    }

    private func runScan() async {
        let key = scanKey
        selectedIDs = []
        await session.scan(in: session.scope, sensitivity: session.sensitivity, tags: reviewTags, order: fetchOrder)
        if session.phase == .ready { session.lastScanKey = key }
    }

    private func move(_ targets: [ImmichAsset], to album: ImmichAlbum) {
        guard !targets.isEmpty, !isMoving, let client = settings.client else { return }
        let ids = targets.map(\.id)
        // The scope picker stays live while the request runs.
        let scope = session.scope
        isMoving = true
        QuitGuard.shared.run {
            defer { isMoving = false }
            do {
                let change = try await client.moveAssets(ids: ids, toAlbum: album.id,
                                                         fromAlbums: scope.albumIDs ?? [])
                try change.throwIfNoneApplied()
                settings.recordRecentAlbum(album.id)
                session.markAsReviewed(targets.filter { change.applied.contains($0.id) })
                selectedIDs.subtract(change.applied)
                onTrashed(0)
                toast = String(localized: "Moved \(String(inflected: "^[\(change.applied.count) item](inflect: true)")) to \(album.displayName)")
                actionError = change.failureMessage
            } catch {
                actionError = error.localizedDescription
                // Photos may have reached the album before it failed (e.g. the
                // source refused to let them go), so the counts can be stale.
                onTrashed(0)
            }
        }
    }

    private var subtitle: String {
        guard session.phase == .ready, session.totalFlaggedCount > 0 else { return "" }
        return String(inflected: "^[\(session.totalFlaggedCount) flagged](inflect: true) · \(session.scannedCount) checked")
    }

    private var emptyTitle: String {
        if !session.marked.isEmpty || session.canUndo { return String(localized: "All flagged photos reviewed") }
        return String(localized: "No bad photos found")
    }

    private var emptyDescription: String {
        if !session.marked.isEmpty {
            return String(localized: "Delete the marked photos below, or undo to revisit them.")
        }
        if session.skippedReviewedCount > 0 && !settings.offerReviewedBad {
            return String(inflected: "Skipped ^[\(session.skippedReviewedCount) already-reviewed photo](inflect: true). Turn on “Offer Already-Reviewed” in the sensitivity menu to revisit them, or switch to Aggressive sensitivity.")
        }
        if session.sensitivity == .aggressive {
            return String(localized: "Nothing tripped the aggressive thresholds here. Try a different scope.")
        }
        return String(localized: "Nothing tripped the \(session.sensitivity.label.lowercased()) thresholds here. Try Aggressive sensitivity or a different scope.")
    }

    private var deleteAllPrompt: String {
        let count = session.marked.count
        return count == 1 ? String(localized: "Move 1 marked photo to the Immich trash?")
                          : String(localized: "Move \(count) marked photos to the Immich trash?")
    }

    private var deleteAllMessage: String {
        settings.alsoDeleteFromPhotos
            ? String(localized: "Their copies in this Mac's Photos library are removed too — macOS asks you to confirm that once, for all of them. You can restore them from the Immich trash.")
            : String(localized: "You can restore them from the Immich trash.")
    }
}

private struct BadGridBoundsKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}
