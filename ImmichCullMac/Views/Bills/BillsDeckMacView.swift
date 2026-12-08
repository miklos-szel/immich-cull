import SwiftUI

/// Single-card, keyboard-first culling view for Bills & Invoices:
/// 2.5× full-res zoom with pan (`Z`), 2-up compare (`C`), toggleable filmstrip (`F`),
/// EXIF info popover (`I`), shortcut cheat sheet (`?`), Quick Album Picker (`⇧A`)
/// to move bills into another album, and `Trash` / `Keep` / `Back` / `Undo` actions.
struct BillsDeckMacView: View {
    let deck: BillsDeckSession
    let session: BillsSession
    let albums: [ImmichAlbum]
    let onClose: () -> Void

    @Environment(SettingsStore.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @FocusState private var focused: Bool
    @State private var showInfo = false
    @State private var showShortcuts = false
    @State private var showAlbumPicker = false
    @State private var isMoving = false
    @State private var moveError: String?
    @State private var isComparing = false
    @State private var isZoomed = false
    @State private var panOffset: CGSize = .zero
    @State private var dragDelta: CGSize = .zero
    @State private var hudFeedback: (id: UUID, label: String, icon: String, tint: Color)?

    private var configuredInvoicesAlbum: ImmichAlbum? {
        guard !settings.invoicesAlbumID.isEmpty else { return nil }
        return albums.first { $0.id == settings.invoicesAlbumID }
    }

    private var comparePeer: (asset: ImmichAsset, isNext: Bool)? {
        if let next = deck.upNext { return (next, true) }
        if let prev = deck.priorReviewed { return (prev, false) }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if isComparing, let current = deck.current, let peer = comparePeer, let client = settings.client {
                compareView(left: current, right: peer.asset, rightIsNext: peer.isNext, client: client)
            } else {
                card
            }
            if settings.showFilmstrip, let client = settings.client {
                Divider()
                filmstrip(client: client)
            }
            progressStrip
            Divider()
            footer
        }
        .overlay {
            if showShortcuts {
                ZStack {
                    Color.black.opacity(0.25)
                        .ignoresSafeArea()
                        .onTapGesture { showShortcuts = false }
                    ShortcutCheatSheetMacView { showShortcuts = false }
                }
                .transition(.opacity)
            }
        }
        .overlay(alignment: .top) {
            if let hud = hudFeedback {
                Label(hud.label, systemImage: hud.icon)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(hud.tint)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.thinMaterial, in: .capsule)
                    .shadow(radius: 4)
                    .padding(.top, 12)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
                    .task(id: hud.id) {
                        try? await Task.sleep(for: .milliseconds(900))
                        guard !Task.isCancelled else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                            if hudFeedback?.id == hud.id { hudFeedback = nil }
                        }
                    }
            }
        }
        .alert("Couldn't move to album", isPresented: Binding(
            get: { moveError != nil }, set: { if !$0 { moveError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(moveError ?? "")
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(phases: .down) { handleKey($0) }
        .focusedSceneValue(\.trashCommand, TrashCommand(
            title: String(localized: "Mark for Deletion"),
            isEnabled: deck.current != nil && !isMoving,
            perform: trashCurrent
        ))
        .onChange(of: deck.current?.id) { _, _ in
            resetZoom()
            if isComparing && comparePeer == nil {
                isComparing = false
            }
        }
        .onChange(of: showInfo) { _, shown in if !shown { focused = true } }
        .onChange(of: showShortcuts) { _, shown in if !shown { focused = true } }
        .onChange(of: showAlbumPicker) { _, shown in if !shown { focused = true } }
    }

    // MARK: Progress strip

    private var progressStrip: some View {
        let total = max(deck.totalCount, 1)
        let fraction = min(max(Double(deck.reviewedCount) / Double(total), 0), 1)
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Color.secondary.opacity(0.15)
                Color.accentColor
                    .frame(width: geo.size.width * fraction)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: fraction)
            }
        }
        .frame(height: 2)
    }

    // MARK: Card

    @ViewBuilder
    private var card: some View {
        let client = settings.client
        GeometryReader { geo in
            ZStack {
                Color(nsColor: .windowBackgroundColor)

                if let current = deck.current, let client {
                    RemoteImageMacView(
                        url: isZoomed
                            ? client.originalURL(assetID: current.id)
                            : client.thumbnailURL(assetID: current.id),
                        apiKey: settings.apiKey,
                        contentMode: .fit,
                        placeholderURL: isZoomed
                            ? client.thumbnailURL(assetID: current.id)
                            : client.thumbnailURL(assetID: current.id, size: "thumbnail"),
                        fallbackURL: client.originalURL(assetID: current.id)
                    )
                    .id(current.id)
                    .scaleEffect(isZoomed ? 2.5 : 1)
                    .offset(isZoomed ? clampedOffset(in: geo.size) : .zero)
                    .gesture(isZoomed ? panGesture(in: geo.size) : nil)
                    .onTapGesture(count: 2) { toggleZoom() }
                    .contextMenu {
                        if let target = configuredInvoicesAlbum {
                            Button("Move to \(target.displayName)", systemImage: "folder.badge.plus") {
                                moveCurrent(to: target)
                            }
                        }
                        Menu("Move to Album") {
                            ForEach(albums) { album in
                                Button(album.displayName) { moveCurrent(to: album) }
                            }
                        }
                        Button("Keep (Mark Reviewed)", systemImage: "checkmark.circle", action: keepCurrent)
                        Button("Mark for Deletion", systemImage: "trash", role: .destructive, action: trashCurrent)
                        if let webURL = settings.serverURL?.appending(path: "photos/\(current.id)") {
                            Divider()
                            Button("Open in Immich Web", systemImage: "safari") {
                                openURL(webURL)
                            }
                        }
                    }

                    if isZoomed {
                        VStack {
                            HStack {
                                Spacer()
                                Button {
                                    resetZoom()
                                } label: {
                                    Label("2.5× · Drag to pan · Z to reset", systemImage: "minus.magnifyingglass")
                                        .font(.caption)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(.thinMaterial, in: .capsule)
                                }
                                .buttonStyle(.plain)
                                .padding(12)
                            }
                            Spacer()
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
    }

    // MARK: 2-Up Compare

    @ViewBuilder
    private func compareView(left: ImmichAsset, right: ImmichAsset, rightIsNext: Bool, client: ImmichClient) -> some View {
        HStack(spacing: 12) {
            comparePane(asset: left, label: String(localized: "1 · Current"), client: client,
                        pickAction: rightIsNext ? { pickCompareLeft() } : nil)
            Divider()
            comparePane(asset: right, label: rightIsNext ? String(localized: "2 · Up Next") : String(localized: "2 · Previous"),
                        client: client, pickAction: rightIsNext ? { pickCompareRight() } : nil)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func comparePane(asset: ImmichAsset, label: String, client: ImmichClient,
                             pickAction: (() -> Void)?) -> some View {
        VStack(spacing: 8) {
            RemoteImageMacView(
                url: client.thumbnailURL(assetID: asset.id),
                apiKey: settings.apiKey,
                contentMode: .fit,
                placeholderURL: client.thumbnailURL(assetID: asset.id, size: "thumbnail"),
                fallbackURL: client.originalURL(assetID: asset.id)
            )
            .id(asset.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(.rect(cornerRadius: 6))

            HStack {
                Text(label).font(.caption.weight(.medium))
                Spacer()
                if let pickAction {
                    Button("Keep This One", action: pickAction)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            }
        }
    }

    // MARK: Filmstrip

    private func filmstrip(client: ImmichClient) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(deck.recentReviewed) { item in
                        filmstripTile(item, isCurrent: false, isDimmed: true, client: client) { }
                    }
                    ForEach(Array(deck.queue.prefix(30))) { item in
                        let isCur = item.id == deck.current?.id
                        filmstripTile(item, isCurrent: isCur, isDimmed: false, client: client) {
                            deck.jump(to: item)
                        }
                        .id(item.id)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .frame(height: 64)
            .background(.bar)
            .onChange(of: deck.current?.id) { _, id in
                if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } }
            }
        }
    }

    private func filmstripTile(_ asset: ImmichAsset, isCurrent: Bool, isDimmed: Bool,
                               client: ImmichClient, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            RemoteImageMacView(
                url: client.thumbnailURL(assetID: asset.id, size: "thumbnail"),
                apiKey: settings.apiKey,
                contentMode: .fill,
                showSpinner: false
            )
            .frame(width: 48, height: 48)
            .clipped()
            .clipShape(.rect(cornerRadius: 4))
            .opacity(isDimmed ? 0.45 : 1)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(isCurrent ? Color.accentColor : .clear, lineWidth: 2.5)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(deck.reviewedCount + 1) of \(max(deck.totalCount, 1))")
                    .font(.callout.monospacedDigit().weight(.medium))
                HStack(spacing: 10) {
                    Label("\(deck.movedCount)", systemImage: "folder.fill")
                        .foregroundStyle(.tint)
                    Label("\(deck.keptCount)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Label("\(deck.trashedCount)", systemImage: "trash.fill")
                        .foregroundStyle(.red)
                }
                .font(.caption.monospacedDigit())
            }
            .frame(minWidth: 140, alignment: .leading)

            Spacer()

            HStack(spacing: 10) {
                Button {
                    deck.goToPrevious()
                } label: {
                    Label("Previous", systemImage: "arrow.left")
                }
                .disabled(!deck.canGoToPrevious || isMoving)
                .help("Previous (\(settings.shortcut(for: .previousImage).displayString))")

                Button {
                    keepCurrent()
                } label: {
                    Label("Keep", systemImage: "checkmark.circle")
                }
                .disabled(deck.current == nil || isMoving)
                .help("Keep & tag reviewed (\(settings.shortcut(for: .nextImage).displayString) / K)")

                if let target = configuredInvoicesAlbum {
                    Button {
                        moveCurrent(to: target)
                    } label: {
                        Label("Move to \(target.displayName)", systemImage: "folder.badge.plus")
                    }
                    .disabled(deck.current == nil || isMoving)
                    .help("Move to \(target.displayName) (\(settings.shortcut(for: .saveToAlbum).displayString))")
                }

                Button {
                    showAlbumPicker.toggle()
                } label: {
                    Label("Move to Album…", systemImage: "folder")
                }
                .disabled(deck.current == nil || albums.isEmpty || isMoving)
                .help("Move to another album (⇧A)")
                .popover(isPresented: $showAlbumPicker, arrowEdge: .top) {
                    QuickAlbumPickerMacView(
                        albums: albums,
                        recentAlbumIDs: settings.recentAlbumIDs,
                        onSelect: { album in
                            showAlbumPicker = false
                            moveCurrent(to: album)
                        },
                        onDismiss: { showAlbumPicker = false }
                    )
                }

                Button(role: .destructive) {
                    trashCurrent()
                } label: {
                    Label("Trash", systemImage: "trash")
                }
                .tint(.red)
                .disabled(deck.current == nil || isMoving)
                .help("Mark for deletion (\(settings.shortcut(for: .trash).displayString))")

                Button {
                    undoAction()
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                .disabled(!deck.canUndo || isMoving)
                .help("Undo (\(settings.shortcut(for: .undo).displayString))")
            }
            .buttonStyle(.bordered)
            .controlSize(.large)

            Spacer()

            HStack(spacing: 6) {
                Button("Info", systemImage: "info.circle") { showInfo.toggle() }
                    .popover(isPresented: $showInfo, arrowEdge: .top) {
                        if let current = deck.current, let client = settings.client {
                            AssetInfoMacView(asset: current, client: client)
                        }
                    }
                    .disabled(deck.current == nil)
                    .help("File & EXIF info (I)")

                Button("Filmstrip", systemImage: "film") { settings.showFilmstrip.toggle() }
                    .help("Toggle filmstrip (F)")

                Button("Compare", systemImage: "rectangle.split.2x1") { toggleCompare() }
                    .disabled(comparePeer == nil)
                    .help("2-up compare (C)")

                Button("Shortcuts", systemImage: "questionmark.circle") { showShortcuts.toggle() }
                    .help("Keyboard shortcuts (?)")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .frame(minWidth: 140, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: Actions & Keys

    private func trashCurrent() {
        guard deck.current != nil, !isMoving else { return }
        deck.trashCurrent()
        showHUD(String(localized: "Marked for Trash"), icon: "trash.fill", tint: .red)
    }

    private func keepCurrent() {
        guard deck.current != nil, !isMoving else { return }
        deck.keepCurrent()
    }

    private func moveCurrent(to album: ImmichAlbum) {
        guard deck.current != nil, !isMoving else { return }
        isMoving = true
        Task {
            defer { isMoving = false }
            do {
                try await deck.moveCurrent(to: album)
                settings.recordRecentAlbum(album.id)
                showHUD(String(localized: "Moved to \(album.displayName)"), icon: "folder.fill", tint: .accentColor)
            } catch {
                moveError = error.localizedDescription
            }
        }
    }

    private func undoAction() {
        guard deck.canUndo, !isMoving else { return }
        deck.undo()
        showHUD(String(localized: "Undone"), icon: "arrow.uturn.backward", tint: .orange)
    }

    private func toggleCompare() {
        if isComparing {
            isComparing = false
        } else if comparePeer != nil {
            isComparing = true
        }
    }

    private func pickCompareLeft() {
        guard isComparing, let peer = comparePeer, peer.isNext else { return }
        deck.pickCompareLeft()
        showHUD(String(localized: "Kept 1, Trashed 2"), icon: "checkmark.circle.fill", tint: .green)
    }

    private func pickCompareRight() {
        guard isComparing, let peer = comparePeer, peer.isNext else { return }
        deck.pickCompareRight()
        showHUD(String(localized: "Kept 2, Trashed 1"), icon: "checkmark.circle.fill", tint: .green)
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        if showShortcuts {
            if press.key == .escape || press.characters == "?" {
                showShortcuts = false
                return .handled
            }
            return .ignored
        }
        if press.characters == "?" {
            showShortcuts.toggle()
            return .handled
        }
        if isComparing, press.modifiers.isEmpty {
            if press.characters == "1" { pickCompareLeft(); return .handled }
            if press.characters == "2" { pickCompareRight(); return .handled }
            if press.key == .escape { isComparing = false; return .handled }
        }
        if settings.matches(press, .trash) {
            trashCurrent()
            return .handled
        }
        if settings.matches(press, .nextImage) {
            keepCurrent()
            return .handled
        }
        if settings.matches(press, .previousImage) {
            if deck.canGoToPrevious { deck.goToPrevious() }
            return .handled
        }
        if settings.matches(press, .undo) {
            undoAction()
            return .handled
        }
        if settings.matches(press, .saveToAlbum), let target = configuredInvoicesAlbum {
            moveCurrent(to: target)
            return .handled
        }
        if press.modifiers == .shift && press.characters.lowercased() == "a" {
            if deck.current != nil, !albums.isEmpty { showAlbumPicker.toggle() }
            return .handled
        }
        if press.modifiers.isEmpty {
            switch press.characters.lowercased() {
            case "k": keepCurrent(); return .handled
            case "z": toggleZoom(); return .handled
            case "i": if deck.current != nil { showInfo.toggle() }; return .handled
            case "f": settings.showFilmstrip.toggle(); return .handled
            case "c": toggleCompare(); return .handled
            default: break
            }
        }
        return .ignored
    }

    // MARK: Zoom

    private func toggleZoom() {
        guard deck.current != nil else { return }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
            if isZoomed {
                resetZoom()
            } else {
                isZoomed = true
                panOffset = .zero
                dragDelta = .zero
            }
        }
    }

    private func resetZoom() {
        isZoomed = false
        panOffset = .zero
        dragDelta = .zero
    }

    private func panGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in dragDelta = value.translation }
            .onEnded { value in
                panOffset = clampedOffset(
                    raw: CGSize(width: panOffset.width + value.translation.width,
                                height: panOffset.height + value.translation.height),
                    in: size
                )
                dragDelta = .zero
            }
    }

    private func clampedOffset(in size: CGSize) -> CGSize {
        clampedOffset(
            raw: CGSize(width: panOffset.width + dragDelta.width,
                        height: panOffset.height + dragDelta.height),
            in: size
        )
    }

    private func clampedOffset(raw: CGSize, in size: CGSize) -> CGSize {
        guard isZoomed else { return .zero }
        let maxX = size.width * 0.75
        let maxY = size.height * 0.75
        return CGSize(width: min(max(raw.width, -maxX), maxX),
                      height: min(max(raw.height, -maxY), maxY))
    }

    private func showHUD(_ label: String, icon: String, tint: Color) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.15)) {
            hudFeedback = (UUID(), label, icon, tint)
        }
    }
}
