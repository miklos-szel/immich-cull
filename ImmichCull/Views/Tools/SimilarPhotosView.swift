import SwiftUI

/// iOS Similar Photos & Duplicates browser backed by `SimilarPhotosSession`.
struct SimilarPhotosView: View {
    let mode: SimilarGroupingMode
    @Bindable var session: SimilarPhotosSession
    let albums: [ImmichAlbum]
    let onTrashed: (Int) -> Void

    @Environment(SettingsStore.self) private var settings
    @Environment(StatsStore.self) private var stats

    @State private var isDeleting = false
    @State private var actionError: String?
    @State private var toast: String?

    private static let gapOptions: [TimeInterval] = [2, 5, 15, 60, 300, 1800]

    private var exactCopyCount: Int {
        session.exactDuplicateGroups.reduce(0) { $0 + $1.assets.count - 1 }
    }

    var body: some View {
        Group {
            if let client = settings.client {
                content(client: client)
            } else {
                ContentUnavailableView("Not connected", systemImage: "wifi.exclamationmark")
            }
        }
        .navigationTitle(mode.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let client = settings.client, !session.marked.isEmpty || session.canUndoMark || isDeleting {
                MarkedForDeletionBarIOSView(
                    marked: session.marked,
                    client: client,
                    canUndo: session.canUndoMark,
                    isDeleting: isDeleting,
                    onUnmark: { session.unmark($0) },
                    onUndo: { session.undoMark() },
                    onDeleteAll: deleteAll
                )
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
        .task(id: scanKey) {
            guard session.lastScanKey != scanKey else { return }
            await scan()
        }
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

    @ViewBuilder
    private func content(client: ImmichClient) -> some View {
        switch session.phase {
        case .idle, .loading:
            ProgressView("Loading photos…")
        case .analyzing(let done, let total):
            VStack(spacing: 12) {
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                    .padding(.horizontal, 40)
                Text("Comparing photos (\(done) of \(total))…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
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
            List {
                if mode == .duplicates {
                    Section {
                        Button(action: markExactDuplicates) {
                            HStack {
                                Label(
                                    session.isCheckingAlbums
                                        ? String(localized: "Checking albums…")
                                        : String(localized: "Mark Exact Copies (\(exactCopyCount))"),
                                    systemImage: session.isCheckingAlbums ? "hourglass" : "wand.and.stars"
                                )
                                Spacer()
                            }
                        }
                        .disabled(session.isCheckingAlbums || exactCopyCount == 0 || isDeleting)
                    } footer: {
                        Text("Only marks extras when every copy has the same file size and album membership.")
                    }
                }
                Section {
                    ForEach(session.groups) { group in
                        NavigationLink {
                            SimilarGroupCompareIOSView(
                                initialGroupID: group.id,
                                session: session,
                                client: client,
                                onMarkedToast: { toast = $0 }
                            )
                        } label: {
                            groupRow(group, client: client)
                        }
                    }
                } header: {
                    let countText = String(inflected: "^[\(session.groups.count) group](inflect: true)")
                    Text("\(countText) · \(session.sortOrder.label)")
                }
            }
        }
    }

    private func groupRow(_ group: SimilarGroup, client: ImmichClient) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(group.takenAt?.formatted(date: .abbreviated, time: .shortened) ?? String(localized: "Unknown date"))
                    .font(.subheadline.weight(.medium))
                Spacer()
                if mode == .duplicates, session.isExactDuplicate(group) {
                    Text("Exact")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.green.opacity(0.18), in: .capsule)
                        .foregroundStyle(.green)
                }
                Text("^[\(group.assets.count) photo](inflect: true)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 4) {
                ForEach(group.assets.prefix(5)) { asset in
                    RemoteImageView(
                        url: client.thumbnailURL(assetID: asset.id, size: "thumbnail"),
                        apiKey: client.apiKey,
                        contentMode: .fill
                    )
                    .frame(width: 56, height: 56)
                    .clipShape(.rect(cornerRadius: 6))
                }
            }
        }
        .padding(.vertical, 2)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                if mode == .similarShots {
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
                    Section("Matching") {
                        Picker("Taken Within", selection: $session.maxGap) {
                            ForEach(Self.gapOptions, id: \.self) { gap in
                                Text(gapLabel(gap)).tag(gap)
                            }
                        }
                        Picker("Match", selection: $session.strictness) {
                            ForEach(SimilarityStrictness.allCases) { option in
                                Text(option.label).tag(option)
                            }
                        }
                    }
                }
                Section("Sort") {
                    Picker("Sort", selection: $session.sortOrder) {
                        ForEach(CullOrder.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                }
                Section("Reviewed") {
                    Toggle("Offer Already-Reviewed", isOn: Binding(
                        get: { settings.offerReviewedSimilar },
                        set: { settings.offerReviewedSimilar = $0 }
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
    }

    private var emptyTitle: String {
        if !session.marked.isEmpty || session.canUndoMark { return String(localized: "All groups decided") }
        return mode == .similarShots ? String(localized: "No similar photos") : String(localized: "No duplicates")
    }

    private var emptyDescription: String {
        if !session.marked.isEmpty {
            return String(localized: "Delete the marked photos below, or undo to look again.")
        }
        if session.canUndoMark {
            return String(localized: "Every group has been kept. Use Undo below to revisit a decision.")
        }
        if session.hiddenReviewedGroupCount > 0 && !settings.offerReviewedSimilar {
            return String(inflected: "All ^[\(session.hiddenReviewedGroupCount) group](inflect: true) here have already been reviewed. Turn on “Offer Already-Reviewed” in Options to revisit them.")
        }
        switch mode {
        case .similarShots:
            return String(localized: "No photos taken within \(gapLabel(session.maxGap).lowercased()) of each other look alike here.")
        case .duplicates:
            return String(localized: "Immich reports no duplicates. Run Duplicate Detection on the server.")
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
        ToolReviewTagSettings(reviewTagName: settings.similarReviewTagName,
                              offerReviewed: settings.offerReviewedSimilar)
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

    private func gapLabel(_ gap: TimeInterval) -> String {
        gap < 60 ? String(localized: "Within \(Int(gap)) s") : String(localized: "Within \(Int(gap / 60)) min")
    }

    private func scan() async {
        let key = scanKey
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

    private func markExactDuplicates() {
        let marked = session.markExactDuplicates()
        guard !marked.isEmpty else { return }
        toast = String(inflected: "Marked ^[\(marked.count) exact copy](inflect: true) for deletion")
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
