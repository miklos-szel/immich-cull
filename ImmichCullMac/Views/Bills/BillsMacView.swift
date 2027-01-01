import SwiftUI
import AppKit

@MainActor
private final class BillsGridScratch {
    var gridBounds: CGRect = .zero
    var marqueeStart: CGPoint?
    var marqueeBase: Set<String> = []
}

/// Sidebar tool for finding, sorting, culling, and filing receipts, bills, and
/// invoices into another album.
struct BillsMacView: View {
    @Bindable var session: BillsSession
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
    @State private var scratch = BillsGridScratch()
    @State private var gridWidth: CGFloat = 0
    @State private var columnCount = 1
    @State private var showMovePicker = false
    @State private var confirmDeleteAll = false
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
            .navigationTitle("Bills & Invoices")
            .navigationSubtitle(subtitle)
            .toolbar { toolbarContent }
            .task(id: scanKey) {
                guard session.lastScanKey != scanKey else { return }
                await runScan()
            }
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
                title: selectedIDs.count > 1 ? String(localized: "Mark \(selectedIDs.count) Bills for Deletion")
                                             : String(localized: "Mark for Deletion"),
                isEnabled: !selectedIDs.isEmpty && session.phase == .ready && !isDeleting && !isMoving,
                perform: { markSelected() }
            ))
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch session.phase {
        case .idle, .loading:
            ProgressView("Searching for bills & invoices…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't search bills & invoices", systemImage: "wifi.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                Button("Retry") { Task { await runScan(forceRefresh: true) } }
            }
        case .ready:
            if session.candidates.isEmpty {
                emptyState
            } else {
                gridContent
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        ContentUnavailableView {
            Label("No bills or invoices left", systemImage: "doc.text.viewfinder")
        } description: {
            if session.skippedReviewedCount > 0 && !settings.offerReviewedBills {
                Text("No unreviewed bills or invoices remain (\(session.skippedReviewedCount) already reviewed). Turn on Offer Already-Reviewed in the toolbar to revisit them.")
            } else {
                Text("No receipt, bill, or invoice photos were found. This tool uses Immich smart search, which requires machine learning on the server.")
            }
        } actions: {
            if session.skippedReviewedCount > 0 && !settings.offerReviewedBills {
                Button("Offer Already-Reviewed") {
                    settings.offerReviewedBills = true
                }
            }
            Button("Refresh") {
                Task { await runScan(forceRefresh: true) }
            }
        }
    }

    // MARK: Grid

    private var gridContent: some View {
        ScrollViewReader { proxy in
            ScrollView {
                ZStack(alignment: .topLeading) {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: settings.thumbnailSize), spacing: spacing)],
                        spacing: spacing
                    ) {
                        ForEach(session.candidates) { asset in
                            billTile(asset)
                                .id(asset.id)
                        }
                    }
                    .background(gridBoundsReader)
                    .padding(spacing)

                    marqueeOverlay
                }
                .coordinateSpace(name: "billsGrid")
                .contentShape(.rect)
                .gesture(marqueeGesture)
                .onTapGesture {
                    selectedIDs = []
                    gridFocused = true
                }
            }
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear { updateGridWidth(geo.size.width) }
                        .onChange(of: geo.size.width) { _, w in updateGridWidth(w) }
                }
            )
            .onPreferenceChange(BillsGridBoundsKey.self) { scratch.gridBounds = $0 }
            .onChange(of: scrollTarget) { _, target in
                guard let target else { return }
                proxy.scrollTo(target)
                scrollTarget = nil
            }
            .onAppear {
                gridFocused = true
                if let revealID, idToIndex[revealID] != nil {
                    cursorID = revealID
                    anchorID = revealID
                    selectedIDs = [revealID]
                    scrollTarget = revealID
                }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($gridFocused)
        .onKeyPress(phases: .down) { handleKey($0) }
    }

    private func billTile(_ asset: ImmichAsset) -> some View {
        let isSelected = selectedIDs.contains(asset.id)
        let isCursor = cursorID == asset.id
        let isReviewed = session.reviewedIDs.contains(asset.id)
        return ZStack(alignment: .topTrailing) {
            if let client = settings.client {
                RemoteImageMacView(
                    url: client.thumbnailURL(assetID: asset.id, size: "thumbnail"),
                    apiKey: settings.apiKey,
                    contentMode: .fill
                )
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                .aspectRatio(1, contentMode: .fit)
                .clipped()
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(.rect(cornerRadius: 4))
            }

            if isReviewed {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.white, .green)
                    .padding(5)
                    .help("Already reviewed")
            }

            if isSelected {
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color.accentColor, lineWidth: 3)
            } else if isCursor {
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color.accentColor.opacity(0.45), lineWidth: 1.5)
            }
        }
        .contentShape(.rect)
        .onTapGesture(count: 2) {
            onStartCull(asset.id)
        }
        .onTapGesture {
            handleClick(asset)
        }
        .contextMenu { contextMenu(for: asset) }
        .accessibilityLabel(asset.originalFileName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var gridBoundsReader: some View {
        GeometryReader { geo in
            Color.clear.preference(key: BillsGridBoundsKey.self,
                                   value: geo.frame(in: .named("billsGrid")))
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
        DragGesture(minimumDistance: 8, coordinateSpace: .named("billsGrid"))
            .onChanged { value in
                if scratch.marqueeStart == nil {
                    scratch.marqueeStart = value.startLocation
                    let mods = NSEvent.modifierFlags
                    scratch.marqueeBase = (mods.contains(.command) || mods.contains(.shift)) ? selectedIDs : []
                }
                let rect = CGRect(start: scratch.marqueeStart!, end: value.location)
                marqueeRect = rect
                let bounds = scratch.gridBounds
                let localRect = rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
                let geometry = AdaptiveGridGeometry(
                    gridWidth: max(1, gridWidth - spacing * 2),
                    minItemSize: settings.thumbnailSize,
                    spacing: spacing
                )
                let indices = geometry.hitIndices(in: localRect, itemCount: visibleIDs.count)
                let hit = Set(indices.map { visibleIDs[$0] })
                let updated = scratch.marqueeBase.union(hit)
                if updated != selectedIDs { selectedIDs = updated }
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

    // MARK: Selection & Keyboard

    private func updateGridWidth(_ width: CGFloat) {
        gridWidth = width
        let usable = max(1, width - spacing * 2)
        let geometry = AdaptiveGridGeometry(gridWidth: usable, minItemSize: settings.thumbnailSize, spacing: spacing)
        columnCount = geometry.columnCount
    }

    private func handleClick(_ asset: ImmichAsset) {
        gridFocused = true
        let mods = NSEvent.modifierFlags
        if mods.contains(.command) {
            if selectedIDs.contains(asset.id) { selectedIDs.remove(asset.id) } else { selectedIDs.insert(asset.id) }
            anchorID = asset.id
        } else if mods.contains(.shift), let anchor = anchorID,
                  let a = idToIndex[anchor], let b = idToIndex[asset.id] {
            let range = a <= b ? a...b : b...a
            selectedIDs = Set(visibleIDs[range])
        } else {
            selectedIDs = [asset.id]
            anchorID = asset.id
        }
        cursorID = asset.id
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        if settings.matches(press, .selectAll) {
            selectedIDs = Set(visibleIDs)
            return .handled
        }
        if settings.matches(press, .trash) && !selectedIDs.isEmpty {
            markSelected()
            return .handled
        }
        if settings.matches(press, .startCulling) {
            onStartCull(cursorID ?? selectedIDs.first)
            return .handled
        }
        if press.key == .space, press.modifiers.isEmpty {
            onStartCull(cursorID ?? selectedIDs.first)
            return .handled
        }
        if press.key == .escape {
            selectedIDs = []
            return .handled
        }
        if settings.matches(press, .undo), session.canUndo {
            undoAction()
            return .handled
        }

        let step: Int? = switch press.key {
        case .leftArrow: -1
        case .rightArrow: 1
        case .upArrow: -columnCount
        case .downArrow: columnCount
        default: nil
        }
        if let step, !visibleIDs.isEmpty {
            moveCursor(by: step, extend: press.modifiers.contains(.shift))
            return .handled
        }
        return .ignored
    }

    private func moveCursor(by step: Int, extend: Bool) {
        guard !visibleIDs.isEmpty else { return }
        let currentIdx = cursorID.flatMap { idToIndex[$0] } ?? 0
        let nextIdx = min(max(currentIdx + step, 0), visibleIDs.count - 1)
        let nextID = visibleIDs[nextIdx]
        cursorID = nextID
        scrollTarget = nextID
        if extend, let anchor = anchorID, let a = idToIndex[anchor] {
            let range = a <= nextIdx ? a...nextIdx : nextIdx...a
            selectedIDs = Set(visibleIDs[range])
        } else {
            selectedIDs = [nextID]
            anchorID = nextID
        }
    }

    // MARK: Selection Bar & Toolbar

    private var configuredInvoicesAlbum: ImmichAlbum? {
        guard !settings.invoicesAlbumID.isEmpty else { return nil }
        return albums.first { $0.id == settings.invoicesAlbumID }
    }

    private var selectionBar: some View {
        HStack(spacing: 12) {
            if selectedIDs.isEmpty {
                Text("^[\(session.candidates.count) bill](inflect: true) · click or drag to select, Space or double-click to cull")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Text("^[\(selectedIDs.count) selected](inflect: true)")
                    .font(.callout.monospacedDigit())

                if let target = configuredInvoicesAlbum {
                    Button("Move to \(target.displayName)", systemImage: "folder.badge.plus") {
                        moveSelected(to: target)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isDeleting || isMoving)
                }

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
                            moveSelected(to: album)
                        },
                        onDismiss: { showMovePicker = false }
                    )
                }

                Button("Keep", systemImage: "checkmark.circle") {
                    keepSelected()
                }
                .disabled(isDeleting || isMoving)

                Button("Mark for Deletion", systemImage: "trash", role: .destructive) {
                    markSelected()
                }
                .tint(.red)
                .disabled(isDeleting || isMoving)
            }

            Spacer()

            HStack(spacing: 6) {
                Button("Smaller", systemImage: "photo") { adjustThumb(-Self.thumbStep) }
                    .labelStyle(.iconOnly)
                    .imageScale(.small)
                    .keyboardShortcut("-", modifiers: .command)
                Slider(value: Binding(
                    get: { settings.thumbnailSize },
                    set: { settings.thumbnailSize = $0 }
                ), in: Self.thumbRange, step: 10)
                    .frame(width: 90)
                    .accessibilityLabel("Thumbnail size")
                Button("Larger", systemImage: "photo") { adjustThumb(Self.thumbStep) }
                    .labelStyle(.iconOnly)
                    .imageScale(.large)
                    .keyboardShortcut("=", modifiers: .command)
            }
            .buttonStyle(.borderless)
            .help("Thumbnail size (⌘− / ⌘=)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func adjustThumb(_ delta: Double) {
        settings.thumbnailSize = min(max(settings.thumbnailSize + delta, Self.thumbRange.lowerBound),
                                     Self.thumbRange.upperBound)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup {
            Menu {
                Picker("Sort", selection: $session.sortOrder) {
                    ForEach(BillsSortOrder.allCases) { order in
                        Label(order.label, systemImage: order.systemImage).tag(order)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: session.sortOrder.systemImage)
                    Text(session.sortOrder.label)
                }
            }
            .fixedSize()
            .help("Sort bills & invoices")

            Toggle(isOn: Binding(
                get: { settings.offerReviewedBills },
                set: { settings.offerReviewedBills = $0 }
            )) {
                Label("Offer Already-Reviewed", systemImage: settings.offerReviewedBills ? "eye.fill" : "eye.slash")
            }
            .fixedSize()
            .help("Show or hide bills you already kept or filed (tagged “\(settings.billsReviewTagName)”)")

            Button {
                Task { await runScan(forceRefresh: true) }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(session.phase == .loading || isDeleting || isMoving)

            if !session.candidates.isEmpty {
                Button(selectedIDs.count == session.candidates.count ? "Deselect All" : "Select All") {
                    selectedIDs = selectedIDs.count == session.candidates.count ? [] : Set(visibleIDs)
                }
            }

            Button {
                onStartCull(cursorID ?? selectedIDs.first)
            } label: {
                Label("Start Culling", systemImage: "play.fill")
            }
            .disabled(session.candidates.isEmpty)
        }
    }

    // MARK: Context Menu

    private func contextTargets(for asset: ImmichAsset) -> [ImmichAsset] {
        let ids = selectedIDs.contains(asset.id) ? selectedIDs : [asset.id]
        return session.candidates.filter { ids.contains($0.id) }
    }

    @ViewBuilder
    private func contextMenu(for asset: ImmichAsset) -> some View {
        let targets = contextTargets(for: asset)
        Button("Cull from Here", systemImage: "rectangle.portrait.on.rectangle.portrait.angled") {
            onStartCull(asset.id)
        }
        if let target = configuredInvoicesAlbum {
            Button("Move to \(target.displayName)", systemImage: "folder.badge.plus") {
                move(targets, to: target)
            }
        }
        Menu("Move to Album") {
            if albums.isEmpty {
                Text("No albums on server")
            } else {
                ForEach(albums) { album in
                    Button(album.displayName) {
                        move(targets, to: album)
                    }
                }
            }
        }
        Button("Keep (Mark Reviewed)", systemImage: "checkmark.circle") {
            session.markAsReviewed(targets)
            selectedIDs.subtract(targets.map(\.id))
        }
        Button("Mark for Deletion", systemImage: "trash", role: .destructive) {
            session.markForDeletion(targets)
            selectedIDs.subtract(targets.map(\.id))
        }
        if let webURL = settings.serverURL?.appending(path: "photos/\(asset.id)") {
            Divider()
            Button("Open in Immich Web", systemImage: "safari") { openURL(webURL) }
        }
    }

    // MARK: Actions

    private var scanKey: String {
        "\(settings.billsReviewTagName)|\(settings.offerReviewedBills)|\(session.scanGeneration)"
    }

    private var reviewTags: ToolReviewTagSettings {
        ToolReviewTagSettings(reviewTagName: settings.billsReviewTagName,
                              offerReviewed: settings.offerReviewedBills)
    }

    private func runScan(forceRefresh: Bool = false) async {
        await session.scan(tags: reviewTags, forceRefresh: forceRefresh)
        session.lastScanKey = scanKey
    }

    private func markSelected() {
        let targets = session.candidates.filter { selectedIDs.contains($0.id) }
        guard !targets.isEmpty else { return }
        session.markForDeletion(targets)
        selectedIDs = []
    }

    private func keepSelected() {
        let targets = session.candidates.filter { selectedIDs.contains($0.id) }
        guard !targets.isEmpty else { return }
        session.markAsReviewed(targets)
        selectedIDs = []
        toast = String(inflected: "Kept ^[\(targets.count) item](inflect: true)")
    }

    private func moveSelected(to album: ImmichAlbum) {
        let targets = session.candidates.filter { selectedIDs.contains($0.id) }
        move(targets, to: album)
    }

    private func move(_ targets: [ImmichAsset], to album: ImmichAlbum) {
        guard !targets.isEmpty, !isMoving else { return }
        isMoving = true
        QuitGuard.shared.run {
            defer { isMoving = false }
            do {
                let change = try await session.moveToAlbum(targets, album: album)
                settings.recordRecentAlbum(album.id)
                selectedIDs.subtract(change.applied)
                onTrashed(0)
                toast = String(localized: "Moved \(String(inflected: "^[\(change.applied.count) item](inflect: true)")) to \(album.displayName)")
                actionError = change.failureMessage
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private func undoAction() {
        if let focus = session.undo() {
            cursorID = focus
            scrollTarget = focus
        }
    }

    private func deleteAll() {
        guard !isDeleting, !session.marked.isEmpty else { return }
        isDeleting = true
        QuitGuard.shared.run {
            defer { isDeleting = false }
            do {
                let trashed = try await session.commitMarked()
                if settings.alsoDeleteFromPhotos {
                    _ = await TrashPurger.deleteLocalCopies(of: trashed)
                }
                stats.recordTrashed(count: trashed.count)
                onTrashed(trashed.count)
                toast = String(inflected: "Moved ^[\(trashed.count) item](inflect: true) to Trash")
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private var subtitle: String {
        switch session.phase {
        case .ready:
            return String(inflected: "^[\(session.candidates.count) bill](inflect: true) · \(session.sortOrder.label)")
        case .loading, .idle:
            return String(localized: "Searching…")
        case .failed:
            return ""
        }
    }

    private var deleteAllPrompt: String {
        String(inflected: "Move ^[\(session.marked.count) bill](inflect: true) to the Immich trash?")
    }

    private var deleteAllMessage: String {
        settings.alsoDeleteFromPhotos
            ? String(localized: "Matching items will also be removed from this Mac's Photos library.")
            : String(localized: "You can restore them from the Trash bin.")
    }
}

private struct BillsGridBoundsKey: PreferenceKey {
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
