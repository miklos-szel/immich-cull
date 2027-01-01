import SwiftUI

/// iOS Bills & Invoices browser backed by `BillsSession`.
struct BillsView: View {
    @Bindable var session: BillsSession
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

    private var configuredInvoicesAlbum: ImmichAlbum? {
        guard !settings.invoicesAlbumID.isEmpty else { return nil }
        return albums.first { $0.id == settings.invoicesAlbumID }
    }

    var body: some View {
        Group {
            if let client = settings.client {
                content(client: client)
            } else {
                ContentUnavailableView("Not connected", systemImage: "wifi.exclamationmark")
            }
        }
        .navigationTitle("Bills & Invoices")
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
                    let targets = session.candidates.filter { selectedIDs.contains($0.id) }
                    move(targets, to: album)
                }
            )
        }
        .fullScreenCover(isPresented: $isShowingCull) {
            BillsCullView(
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
            ProgressView("Searching for bills & invoices…")
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't search bills & invoices", systemImage: "wifi.exclamationmark")
            } description: {
                Text(message)
            } actions: {
                Button("Retry") { Task { await runScan(forceRefresh: true) } }
            }
        case .ready where session.candidates.isEmpty:
            ContentUnavailableView {
                Label("No bills or invoices left", systemImage: "doc.text.viewfinder")
            } description: {
                if session.skippedReviewedCount > 0 && !settings.offerReviewedBills {
                    Text(String(inflected: "All ^[\(session.skippedReviewedCount) bill](inflect: true) here have already been reviewed. Turn on “Offer Already-Reviewed” in Options to revisit them."))
                } else {
                    Text("No receipt, bill, or invoice photos were found. This tool uses Immich smart search.")
                }
            }
        case .ready:
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                    ForEach(session.candidates) { asset in
                        CleanupGridCellView(
                            asset: asset,
                            isSelected: selectedIDs.contains(asset.id),
                            caption: nil,
                            state: AssetCullState(isChecked: session.reviewedIDs.contains(asset.id)),
                            selectionTint: .accentColor,
                            client: client,
                            toggle: {
                                guard !isDeleting && !isMoving else { return }
                                if selectedIDs.contains(asset.id) {
                                    selectedIDs.remove(asset.id)
                                } else {
                                    selectedIDs.insert(asset.id)
                                }
                            }
                        )
                        .dragSelectCell(id: asset.id)
                        .contextMenu { contextMenu(for: asset) }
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

    private var selectionBar: some View {
        HStack(spacing: 10) {
            if let target = configuredInvoicesAlbum {
                Button {
                    let targets = session.candidates.filter { selectedIDs.contains($0.id) }
                    move(targets, to: target)
                } label: {
                    Label(target.displayName, systemImage: "folder.badge.plus")
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(isDeleting || isMoving)
            }

            Menu {
                if !albums.isEmpty {
                    Button("Move to Album…", systemImage: "rectangle.stack.badge.plus") {
                        isShowingMovePicker = true
                    }
                }
                Button("Keep (Mark Reviewed)", systemImage: "checkmark.circle") {
                    keepSelected()
                }
            } label: {
                Label("Actions", systemImage: "ellipsis.circle")
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(isDeleting || isMoving)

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
                Section("Sort") {
                    Picker("Sort", selection: $session.sortOrder) {
                        ForEach(BillsSortOrder.allCases) { order in
                            Label(order.label, systemImage: order.systemImage).tag(order)
                        }
                    }
                    .pickerStyle(.inline)
                }
                Section("Reviewed") {
                    Toggle("Offer Already-Reviewed", isOn: Binding(
                        get: { settings.offerReviewedBills },
                        set: { settings.offerReviewedBills = $0 }
                    ))
                }
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task { await runScan(forceRefresh: true) }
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
    private func contextMenu(for asset: ImmichAsset) -> some View {
        let targets = selectedIDs.contains(asset.id)
            ? session.candidates.filter { selectedIDs.contains($0.id) }
            : [asset]
        if let target = configuredInvoicesAlbum {
            Button("Move to \(target.displayName)", systemImage: "folder.badge.plus") {
                move(targets, to: target)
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
    }

    private var reviewTags: ToolReviewTagSettings {
        ToolReviewTagSettings(reviewTagName: settings.billsReviewTagName,
                              offerReviewed: settings.offerReviewedBills)
    }

    private var scanKey: String {
        "\(settings.billsReviewTagName)|\(settings.offerReviewedBills)|\(session.scanGeneration)"
    }

    private func runScan(forceRefresh: Bool = false) async {
        await session.scan(tags: reviewTags, forceRefresh: forceRefresh)
        if session.phase == .ready { session.lastScanKey = scanKey }
    }

    private func markSelected() {
        let targets = session.candidates.filter { selectedIDs.contains($0.id) }
        guard !targets.isEmpty else { return }
        session.markForDeletion(targets)
        selectedIDs = []
        toast = String(inflected: "Marked ^[\(targets.count) bill](inflect: true) for deletion")
    }

    private func keepSelected() {
        let targets = session.candidates.filter { selectedIDs.contains($0.id) }
        guard !targets.isEmpty else { return }
        session.markAsReviewed(targets)
        selectedIDs = []
        toast = String(inflected: "Kept ^[\(targets.count) bill](inflect: true)")
    }

    private func move(_ targets: [ImmichAsset], to album: ImmichAlbum) {
        guard !targets.isEmpty, !isMoving else { return }
        isMoving = true
        Task {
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

    private func deleteAll() {
        guard !isDeleting, !session.marked.isEmpty else { return }
        let alsoDeleteLocally = settings.alsoDeleteFromPhotos
        isDeleting = true
        Task {
            defer { isDeleting = false }
            do {
                let trashed = try await session.commitMarked()
                guard !trashed.isEmpty else { return }
                stats.recordTrashed(count: trashed.count)
                onTrashed(trashed.count)
                toast = String(inflected: "Moved ^[\(trashed.count) item](inflect: true) to Trash")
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
