import SwiftUI

/// iOS Bad Photos scanner & reviewer backed by `BadPhotosSession`.
struct BadPhotosView: View {
    @Bindable var session: BadPhotosSession
    let albums: [ImmichAlbum]
    let onTrashed: (Int) -> Void

    @Environment(SettingsStore.self) private var settings
    @Environment(StatsStore.self) private var stats

    @State private var selectedIDs: Set<String> = []
    @State private var isShowingCull = false
    @State private var isShowingMovePicker = false
    @State private var isDeleting = false
    @State private var isMoving = false
    @State private var actionError: String?
    @State private var toast: String?

    private var visibleIDs: [String] { session.candidates.map(\.id) }
    private var allSelected: Bool {
        !session.candidates.isEmpty && selectedIDs.count == session.candidates.count
    }

    private var fetchOrder: CullOrder {
        session.sortOrder == .oldestFirst ? .oldestFirst : .newestFirst
    }

    var body: some View {
        Group {
            if let client = settings.client {
                content(client: client)
            } else {
                ContentUnavailableView("Not connected", systemImage: "wifi.exclamationmark")
            }
        }
        .navigationTitle("Bad Photos")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let client = settings.client {
                VStack(spacing: 0) {
                    if !selectedIDs.isEmpty {
                        selectionBar
                    }
                    if !session.marked.isEmpty || session.canUndo || isDeleting {
                        MarkedForDeletionBarIOSView(
                            marked: session.marked,
                            client: client,
                            canUndo: session.canUndo,
                            isDeleting: isDeleting,
                            onUnmark: { session.unmark($0) },
                            onUndo: { session.undo() },
                            onDeleteAll: deleteAll
                        )
                    }
                }
            }
        }
        .overlay(alignment: .top) {
            if let toast {
                Text(toast)
                    .font(.subheadline)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.thinMaterial, in: .capsule)
                    .shadow(radius: 4)
                    .padding(.top, 8)
                    .task(id: toast) {
                        try? await Task.sleep(for: .seconds(2.5))
                        guard !Task.isCancelled else { return }
                        withAnimation { self.toast = nil }
                    }
            }
        }
        .sheet(isPresented: $isShowingMovePicker) {
            AlbumPickerSheetView(
                title: String(localized: "Move to Album"),
                albums: albums,
                recentAlbumIDs: settings.recentAlbumIDs,
                onSelect: { album in
                    let targets = session.candidates.filter { selectedIDs.contains($0.id) }.map(\.asset)
                    move(targets, to: album)
                }
            )
        }
        .fullScreenCover(isPresented: $isShowingCull) {
            BadPhotosCullView(
                session: session,
                albums: albums,
                startAssetID: selectedIDs.count == 1 ? selectedIDs.first : nil,
                onTrashed: onTrashed
            )
        }
        .task(id: scanKey) {
            guard session.lastScanKey != scanKey else { return }
            await runScan()
        }
        .onChange(of: session.sensitivity) { _, _ in session.rebuildCandidates() }
        .onChange(of: session.issueFilter) { _, _ in session.rebuildCandidates() }
        .onChange(of: session.sortOrder) { _, _ in session.rebuildCandidates() }
        .onChange(of: session.candidates) { _, list in
            selectedIDs.formIntersection(Set(list.map(\.id)))
        }
        .onChange(of: session.errorMessage) { _, message in
            guard let message else { return }
            actionError = message
            session.errorMessage = nil
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
    }

    @ViewBuilder
    private func content(client: ImmichClient) -> some View {
        switch session.phase {
        case .idle, .loading:
            ProgressView("Loading photos…")
        case .analyzing(let done, let total):
            VStack(spacing: 12) {
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                    .padding(.horizontal, 40)
                Text("Checking sharpness & quality (\(done) of \(total))…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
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
                issueChipBar
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                        ForEach(session.candidates) { candidate in
                            BadPhotoCardIOSView(
                                candidate: candidate,
                                isSelected: selectedIDs.contains(candidate.id),
                                client: client,
                                toggle: {
                                    guard !isDeleting && !isMoving else { return }
                                    if selectedIDs.contains(candidate.id) {
                                        selectedIDs.remove(candidate.id)
                                    } else {
                                        selectedIDs.insert(candidate.id)
                                    }
                                }
                            )
                            .dragSelectCell(id: candidate.id)
                            .contextMenu { contextMenu(for: candidate) }
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 4)
                }
                .dragSelection(
                    ids: visibleIDs,
                    isEnabled: !isDeleting && !isMoving,
                    autoScroll: true,
                    isSelected: { selectedIDs.contains($0) },
                    onPaint: { id, selected in
                        if selected { selectedIDs.insert(id) } else { selectedIDs.remove(id) }
                    }
                )
            }
        }
    }

    private var issueChipBar: some View {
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
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .background(.bar)
    }

    private func chipButton(title: String, systemImage: String, isSelected: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isSelected ? Color.accentColor : Color.secondary.opacity(0.16), in: .capsule)
                .foregroundStyle(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private var selectionBar: some View {
        HStack(spacing: 10) {
            Button {
                keepSelected()
            } label: {
                Label("Keep", systemImage: "checkmark.circle")
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(isDeleting || isMoving)

            if !albums.isEmpty {
                Button {
                    isShowingMovePicker = true
                } label: {
                    Label("Album", systemImage: "folder")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(isDeleting || isMoving)
            }

            Button(role: .destructive) {
                markSelected()
            } label: {
                Label("Mark \(selectedIDs.count)", systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.large)
            .disabled(isDeleting || isMoving)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button("Cull", systemImage: "rectangle.portrait.on.rectangle.portrait.angled") {
                isShowingCull = true
            }
            .disabled(session.candidates.isEmpty || isDeleting)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Section("Search In") {
                    Picker("Search In", selection: scopeIDBinding) {
                        Text("Entire Library").tag(AlbumSelection.entireLibrary.id)
                        Text("Not in Any Album").tag(AlbumSelection.notInAnyAlbum.id)
                        ForEach(albums) { album in
                            Text(album.displayName).tag(album.id)
                        }
                    }
                    .pickerStyle(.inline)
                }
                Section("Sensitivity") {
                    Picker("Sensitivity", selection: $session.sensitivity) {
                        ForEach(PhotoQualitySensitivity.allCases) { level in
                            Text(level.label).tag(level)
                        }
                    }
                    .pickerStyle(.inline)
                }
                Section("Sort") {
                    Picker("Sort", selection: $session.sortOrder) {
                        ForEach(BadPhotoSortOrder.allCases) { order in
                            Label(order.label, systemImage: order.systemImage).tag(order)
                        }
                    }
                    .pickerStyle(.inline)
                }
                Section("Reviewed") {
                    Toggle("Offer Already-Reviewed", isOn: Binding(
                        get: { settings.offerReviewedBad },
                        set: { settings.offerReviewedBad = $0 }
                    ))
                }
                Button("Rescan", systemImage: "arrow.clockwise") {
                    session.invalidateCache()
                    session.scanGeneration += 1
                }
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .accessibilityLabel("Options")
        }
        if !session.candidates.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                Button(allSelected ? "Deselect All" : "Select All") {
                    selectedIDs = allSelected ? [] : Set(visibleIDs)
                }
            }
        }
    }

    @ViewBuilder
    private func contextMenu(for candidate: BadPhotoCandidate) -> some View {
        let targets = selectedIDs.contains(candidate.id)
            ? session.candidates.filter { selectedIDs.contains($0.id) }.map(\.asset)
            : [candidate.asset]
        Button("Keep (Mark Reviewed)", systemImage: "checkmark.circle") {
            session.markAsReviewed(targets)
            selectedIDs.subtract(targets.map(\.id))
        }
        Button("Mark for Deletion", systemImage: "trash", role: .destructive) {
            session.markForDeletion(targets)
            selectedIDs.subtract(targets.map(\.id))
        }
    }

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

    private var scanKey: String {
        "\(session.scope.id)|\(reviewTags.reviewTagName)|\(reviewTags.offerReviewed)|\(fetchOrder.rawValue)|\(session.scanGeneration)"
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
            return String(inflected: "Skipped ^[\(session.skippedReviewedCount) already-reviewed photo](inflect: true). Turn on “Offer Already-Reviewed” in Options to revisit them.")
        }
        return String(localized: "Nothing tripped the \(session.sensitivity.label.lowercased()) thresholds here.")
    }

    private func runScan() async {
        let key = scanKey
        selectedIDs = []
        await session.scan(in: session.scope, sensitivity: session.sensitivity, tags: reviewTags, order: fetchOrder)
        if session.phase == .ready { session.lastScanKey = key }
    }

    private func markSelected() {
        let targets = session.candidates.filter { selectedIDs.contains($0.id) }.map(\.asset)
        let added = session.markForDeletion(targets)
        guard !added.isEmpty else { return }
        selectedIDs.subtract(added.map(\.id))
        toast = String(inflected: "Marked ^[\(added.count) photo](inflect: true) for deletion")
    }

    private func keepSelected() {
        let targets = session.candidates.filter { selectedIDs.contains($0.id) }.map(\.asset)
        guard !targets.isEmpty else { return }
        session.markAsReviewed(targets)
        selectedIDs.subtract(targets.map(\.id))
        toast = String(inflected: "Kept ^[\(targets.count) photo](inflect: true)")
    }

    private func move(_ targets: [ImmichAsset], to album: ImmichAlbum) {
        guard !targets.isEmpty, !isMoving, let client = settings.client else { return }
        let scope = session.scope
        isMoving = true
        Task {
            defer { isMoving = false }
            do {
                let change = try await client.moveAssets(ids: targets.map(\.id), toAlbum: album.id,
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
                onTrashed(0)
            }
        }
    }

    private func deleteAll() {
        guard !isDeleting else { return }
        let alsoDeleteLocally = settings.alsoDeleteFromPhotos
        isDeleting = true
        Task {
            defer { isDeleting = false }
            do {
                let trashed = try await session.commitMarked()
                guard !trashed.isEmpty else { return }
                stats.recordTrashed(count: trashed.count)
                onTrashed(trashed.count)
                toast = String(inflected: "Moved ^[\(trashed.count) photo](inflect: true) to Trash")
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
}
