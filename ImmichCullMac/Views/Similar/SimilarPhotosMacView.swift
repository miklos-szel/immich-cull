import SwiftUI

/// Finds groups of photos to choose between — similar shots or Immich
/// duplicates — lists them, and shows the selected one side by side.
///
/// Deciding a group only marks its rejects; "Delete All" sends every mark to
/// the Immich trash in one request and removes the Photos copies in one
/// batch, so macOS asks for confirmation once instead of once per group.
/// The session belongs to the main window, so marks and results survive
/// visiting another sidebar item.
struct SimilarPhotosMacView: View {
    let mode: SimilarGroupingMode
    @Bindable var session: SimilarPhotosSession
    /// For the similar-shots scope menu.
    let albums: [ImmichAlbum]
    /// Called after photos are trashed, with how many, so the sidebar's trash
    /// badge moves locally.
    let onTrashed: (_ count: Int) -> Void

    @Environment(SettingsStore.self) private var settings
    @Environment(StatsStore.self) private var stats
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedGroupID: String?
    @State private var isDeleting = false
    @State private var actionError: String?
    @State private var confirmDeleteAll = false
    @State private var toast: String?

    private static let gapOptions: [TimeInterval] = [2, 5, 15, 60, 300, 1800]

    var body: some View {
        content
            // Fill the window so the bar sits at its bottom edge even when the
            // content is a small, centred empty state.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !session.marked.isEmpty || session.canUndoMark || isDeleting {
                    MarkedForDeletionBarView(
                        marked: session.marked,
                        client: settings.client,
                        apiKey: settings.apiKey,
                        canUndo: session.canUndoMark,
                        isDeleting: isDeleting,
                        onUnmark: { session.unmark($0) },
                        onUndo: undoMark,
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
            .navigationTitle(mode.title)
            .navigationSubtitle(subtitle)
            .toolbar { toolbarContent }
            .task(id: scanKey) {
                // Coming back to the tool shows the results it left with.
                guard session.lastScanKey != scanKey else { return }
                await scan()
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
                        .padding(.horizontal, 14).padding(.vertical, 8)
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
            .onChange(of: session.sortOrder) { _, _ in
                if mode == .similarShots, session.needsRescanForSortOrder {
                    session.scanGeneration += 1
                } else {
                    session.resortGroups()
                }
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

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let client = settings.client {
            switch session.phase {
            case .idle, .loading:
                ProgressView("Loading photos…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .analyzing(let done, let total):
                ProgressView(value: Double(done), total: Double(max(total, 1))) {
                    Text("Comparing photos taken close together…")
                } currentValueLabel: {
                    Text("\(done) of \(total)")
                }
                .frame(width: 320)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Couldn't load photos", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(message)
                } actions: {
                    Button("Retry") { session.scanGeneration += 1 }
                }
            case .ready where session.groups.isEmpty:
                ContentUnavailableView {
                    Label(emptyTitle, systemImage: mode.systemImage)
                } description: {
                    Text(emptyDescription)
                }
            case .ready:
                HStack(spacing: 0) {
                    ScrollViewReader { listReader in
                        List(selection: $selectedGroupID) {
                            ForEach(session.groups) { group in
                                SimilarGroupRowView(group: group,
                                                    trashCount: session.toTrash(in: group).count,
                                                    isExact: mode == .duplicates && session.isExactDuplicate(group),
                                                    client: client, apiKey: settings.apiKey)
                                    .id(group.id)
                                    .tag(group.id)
                            }
                        }
                        .frame(width: 230)
                        .onChange(of: selectedGroupID) { _, id in
                            if let id { listReader.scrollTo(id) }
                        }
                    }
                    Divider()
                    if let group = selectedGroup {
                        SimilarGroupCompareView(
                            group: group, session: session, client: client, apiKey: settings.apiKey,
                            isApplying: isDeleting,
                            onApply: { mark(group) },
                            onKeepAll: { keepAll(group) },
                            onMoveGroup: moveGroup)
                        .id(group.id)
                    } else {
                        ContentUnavailableView("Pick a group", systemImage: mode.systemImage)
                    }
                }
                .onAppear(perform: ensureSelection)
                .onChange(of: session.groups) { _, _ in ensureSelection() }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var selectedGroup: SimilarGroup? {
        session.groups.first { $0.id == selectedGroupID }
    }

    private var subtitle: String {
        // Nothing to count on an empty result: the empty state says it.
        guard session.phase == .ready, !session.groups.isEmpty else { return "" }
        let groups = session.groups.count == 1 ? String(localized: "1 group")
                                                : String(localized: "\(session.groups.count) groups")
        guard mode == .similarShots else { return groups }
        return String(localized: "\(groups) · \(session.scannedCount) photos checked")
    }

    private var emptyTitle: String {
        if !session.marked.isEmpty || session.canUndoMark { return String(localized: "All groups decided") }
        return mode == .similarShots ? String(localized: "No similar photos") : String(localized: "No duplicates")
    }

    private var emptyDescription: String {
        if !session.marked.isEmpty {
            return String(localized: "Delete the marked photos below, or undo a mark to look again.")
        }
        if session.canUndoMark {
            return String(localized: "Every group has been kept. Use Undo Mark below to revisit a decision.")
        }
        if session.hiddenReviewedGroupCount > 0 && !settings.offerReviewedSimilar {
            return String(inflected: "All ^[\(session.hiddenReviewedGroupCount) group](inflect: true) here have already been reviewed. Turn on “Offer Already-Reviewed” in the toolbar to revisit them.")
        }
        switch mode {
        case .similarShots:
            return String(localized: "No photos taken within \(gapLabel(session.maxGap).lowercased()) of each other look alike here. Try a longer window or a looser match.")
        case .duplicates:
            return String(localized: "Immich reports no duplicates. It finds them in a background job (Administration → Jobs → Duplicate Detection).")
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup {
            if mode == .similarShots {
                // Keyed by AlbumSelection.id rather than the ImmichAlbum struct
                // value so assetCount refreshes don't invalidate Picker selection.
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
                            .frame(maxWidth: 180, alignment: .leading)
                    }
                }
                .fixedSize()
                .help("Where to look for similar photos")

                Menu {
                    Picker("Taken Within", selection: $session.maxGap) {
                        ForEach(Self.gapOptions, id: \.self) { gap in
                            Text(gapLabel(gap)).tag(gap)
                        }
                    }
                    .pickerStyle(.inline)
                    Picker("Match", selection: $session.strictness) {
                        ForEach(SimilarityStrictness.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                        Text("\(gapLabel(session.maxGap)) · \(session.strictness.label)")
                    }
                }
                .fixedSize()
                .help("How close in time, and how alike, photos must be to be grouped")
            }

            if mode == .duplicates, session.phase == .ready, !session.groups.isEmpty {
                Button(action: markExactDuplicates) {
                    if session.isCheckingAlbums {
                        Label("Checking Albums…", systemImage: "hourglass")
                    } else {
                        Label("Mark Exact Copies (\(exactCopyCount))", systemImage: "wand.and.stars")
                    }
                }
                .labelStyle(.titleAndIcon)
                .disabled(session.isCheckingAlbums || exactCopyCount == 0 || isDeleting)
                .help("Mark the extra copies in every group whose copies have the same file size and are in the same albums")
            }

            Menu {
                Picker("Sort", selection: $session.sortOrder) {
                    ForEach(CullOrder.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.inline)
                Divider()
                Toggle("Offer Already-Reviewed", isOn: Binding(
                    get: { settings.offerReviewedSimilar },
                    set: { settings.offerReviewedSimilar = $0 }
                ))
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: settings.offerReviewedSimilar ? "eye" : "eye.slash")
                    Text(settings.offerReviewedSimilar ? "Incl. Reviewed" : "Unreviewed")
                }
            }
            .fixedSize()
            .help("Show or hide groups you already reviewed (tagged “\(settings.similarReviewTagName)”)")

            Button {
                session.invalidateCache()
                session.scanGeneration += 1
            } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
            }
            .help("Look again (marked photos stay marked)")
        }
    }

    private func gapLabel(_ gap: TimeInterval) -> String {
        gap < 60 ? String(localized: "Within \(Int(gap)) s") : String(localized: "Within \(Int(gap / 60)) min")
    }

    // MARK: Scanning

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

    private var scanKey: String {
        let tagKey = "\(reviewTags.reviewTagName)|\(reviewTags.offerReviewed)"
        switch mode {
        case .similarShots:
            return "\(mode.rawValue)|\(session.scope.id)|\(session.maxGap)|\(session.strictness.rawValue)|\(tagKey)|\(session.scanGeneration)"
        case .duplicates:
            return "\(mode.rawValue)|\(tagKey)|\(session.scanGeneration)"
        }
    }

    private func scan() async {
        let key = scanKey
        selectedGroupID = nil
        switch mode {
        case .similarShots:
            if session.canReclusterLocally(scope: session.scope, maxGap: session.maxGap, tags: reviewTags) {
                session.reclusterLocally(strictness: session.strictness,
                                         offerReviewed: reviewTags.offerReviewed)
            } else {
                await session.scanSimilarShots(in: session.scope, maxGap: session.maxGap,
                                               strictness: session.strictness, tags: reviewTags)
            }
        case .duplicates:
            await session.loadDuplicates(tags: reviewTags)
        }
        if session.phase == .ready { session.lastScanKey = key }
    }

    private var reviewTags: ToolReviewTagSettings {
        ToolReviewTagSettings(reviewTagName: settings.similarReviewTagName,
                              offerReviewed: settings.offerReviewedSimilar)
    }

    private func ensureSelection() {
        let groups = session.groups
        if selectedGroupID == nil || !groups.contains(where: { $0.id == selectedGroupID }) {
            selectedGroupID = groups.first?.id
        }
    }

    private func moveGroup(by offset: Int) {
        let groups = session.groups
        guard !groups.isEmpty else { return }
        let index = groups.firstIndex { $0.id == selectedGroupID } ?? 0
        selectedGroupID = groups[min(max(index + offset, 0), groups.count - 1)].id
    }

    // MARK: Marking

    /// Copies the exact-duplicate cleanup would mark: all but one per group.
    private var exactCopyCount: Int {
        session.exactDuplicateGroups.reduce(0) { $0 + $1.assets.count - 1 }
    }

    private func markExactDuplicates() {
        let marked = session.markExactDuplicates()
        ensureSelection()
        guard !marked.isEmpty else { return }
        toast = marked.count == 1 ? String(localized: "Marked 1 exact copy for deletion")
                                  : String(localized: "Marked \(marked.count) exact copies for deletion")
    }

    private func keepAll(_ group: SimilarGroup) {
        let index = session.groups.firstIndex { $0.id == group.id } ?? 0
        session.keepAll(of: group)
        let remaining = session.groups
        selectedGroupID = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)].id
    }

    /// Decides the group — its unkept photos join the marks — and moves on to
    /// the group that took its place.
    private func mark(_ group: SimilarGroup) {
        let index = session.groups.firstIndex { $0.id == group.id } ?? 0
        session.mark(group)
        let remaining = session.groups
        selectedGroupID = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)].id
    }

    private func undoMark() {
        if let restoredGroupID = session.undoMark() {
            selectedGroupID = restoredGroupID
        } else {
            ensureSelection()
        }
    }

    // MARK: Deleting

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

    /// One request to Immich, then one batch for the Photos library, so the
    /// system's delete confirmation appears once. Same rules as the other
    /// trash paths: Live Photo pairs go together and the lifetime tally moves.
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
}
