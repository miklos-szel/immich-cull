import SwiftUI

/// Owns one `CullSession` and presents the deck / summary. Rendered inline in
/// the resizable main window (not a sheet), so the window drives the deck's
/// size — see `MainView` and the macOS culling convention.
struct CullMacView: View {
    let selection: AlbumSelection
    let startAssetID: String?
    /// The grid's media filter at launch, so the photo you started from is in the run.
    var mediaFilter: MediaTypeFilter?
    /// Pre-existing Immich trash count passed from MainView so the in-deck
    /// trash button badge updates immediately without waiting on statistics.
    var initialTrashCount = 0
    /// Server albums passed from MainView for the deck's Quick Album Picker (`⇧A`).
    var albums: [ImmichAlbum] = []
    /// Returns to the library, passing the asset that was on screen so the grid
    /// can scroll back to it, plus the net change to the Immich trash count.
    let onClose: (_ revealAssetID: String?, _ trashDelta: Int) -> Void

    @Environment(SettingsStore.self) private var settings
    @Environment(StatsStore.self) private var stats

    @State private var session: CullSession?
    @State private var isClosing = false
    @State private var showTrash = false
    @State private var quitCloser: UUID?
    @State private var trashBaseline = 0
    @State private var preexistingRemoved = 0

    private var trashCount: Int {
        max(0, trashBaseline + (session?.trashedCount ?? 0))
    }

    var body: some View {
        Group {
            if let session {
                switch session.phase {
                case .loading:
                    ProgressView("Loading photos…").frame(maxWidth: .infinity, maxHeight: .infinity)
                case .active:
                    CullDeckMacView(session: session, albums: albums, isPaused: showTrash || isClosing)
                        .disabled(isClosing)
                case .finished where session.isLoadingMoreAssets:
                    // The queue emptied before the next page arrived.
                    ProgressView("Loading more photos…").frame(maxWidth: .infinity, maxHeight: .infinity)
                case .finished:
                    CullSummaryMacView(session: session) { close(revealing: nil) }
                        .disabled(isClosing)
                case .failed(let message):
                    ContentUnavailableView {
                        Label("Couldn't start culling", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(message)
                    } actions: {
                        // Same start photo: a retry must not open the run elsewhere.
                        Button("Retry") { Task { await session.start(focusAssetID: startAssetID) } }
                        Button("Close") { close(revealing: nil) }
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // The window's own toolbar and title, not a second header bar under it.
        .navigationTitle(selection.title)
        .navigationSubtitle(session?.isSearchingPhotoLibrary == true
                            ? String(localized: "Finding these photos in your Photos library…") : "")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    // Hand back the asset on screen so the grid returns to it.
                    close(revealing: session?.current?.id)
                } label: {
                    Label("Done", systemImage: "chevron.left")
                }
                .help("Back to the library")
                .keyboardShortcut(.cancelAction)
                .disabled(isClosing)
            }
            if session?.isSearchingPhotoLibrary == true {
                ToolbarItem {
                    ProgressView().controlSize(.small)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showTrash = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "trash")
                        if trashCount > 0 {
                            Text(trashCount > 999 ? "999+" : "\(trashCount)")
                                .font(.caption.monospacedDigit())
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(.red, in: .capsule)
                                .foregroundStyle(.white)
                        }
                    }
                }
                .help("Show Trash Bin (\(settings.shortcut(for: .showTrash).displayString))")
                .keyboardShortcut(settings.shortcut(for: .showTrash))
                .disabled(isClosing)
                .accessibilityLabel(trashCount > 0 ? "Trash bin, \(trashCount) items" : "Trash bin")
            }
        }
        .sheet(isPresented: $showTrash) {
            if let client = settings.client {
                TrashBinMacView(client: client) { ids, restored in
                    let ownedBySession = session?.forgetTrashedAssets(ids: ids, restored: restored) ?? 0
                    let preexisting = ids.count - ownedBySession
                    trashBaseline = max(0, trashBaseline - preexisting)
                    preexistingRemoved += preexisting
                }
                .frame(minWidth: 760, idealWidth: 1000, maxWidth: .infinity,
                       minHeight: 560, idealHeight: 760, maxHeight: .infinity)
            }
        }
        .onAppear { trashBaseline = initialTrashCount }
        .task { await startSession() }
        // The window can close, or the app sign out, without going through Done.
        .onDisappear {
            if let quitCloser { QuitGuard.shared.removeCloser(quitCloser) }
            guard !isClosing, let session else { return }
            QuitGuard.shared.run { await session.close() }
        }
    }

    private func startSession() async {
        guard session == nil, let client = settings.client else { return }
        let newSession = CullSession(settings: settings, client: client, selection: selection,
                                     stats: stats, mediaFilter: mediaFilter)
        session = newSession
        quitCloser = QuitGuard.shared.addCloser { await newSession.close() }
        await newSession.start(focusAssetID: startAssetID)
    }

    /// Leaving ends the session: its queued server work finishes and its
    /// trashes are removed from the Photos library — whether or not the run
    /// reached the end — before the grid comes back.
    private func close(revealing assetID: String?) {
        guard !isClosing else { return }
        isClosing = true
        QuitGuard.shared.run {
            await session?.close()
            onClose(assetID, (session?.trashedCount ?? 0) - preexistingRemoved)
        }
    }
}
