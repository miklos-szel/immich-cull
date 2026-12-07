import SwiftUI

/// Single-card, keyboard-first culling view for Bad Photos, mirroring `CullDeckMacView`:
/// 2.5× full-res zoom with pan (`Z`), 2-up compare (`C`), toggleable filmstrip (`F`),
/// quality & EXIF info popover (`I`), shortcut cheat sheet (`?`), HUD feedback, and
/// `Trash` / `Keep` / `Back` / `Undo` actions.
struct BadPhotosDeckMacView: View {
    let deck: BadPhotosDeckSession
    let session: BadPhotosSession
    let onClose: () -> Void

    @Environment(SettingsStore.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @FocusState private var focused: Bool
    @State private var showInfo = false
    @State private var showShortcuts = false
    @State private var isComparing = false
    @State private var isZoomed = false
    @State private var panOffset: CGSize = .zero
    @State private var dragDelta: CGSize = .zero
    @State private var hudFeedback: (id: UUID, label: String, icon: String, tint: Color)?

    private var comparePeer: (candidate: BadPhotoCandidate, isNext: Bool)? {
        if let next = deck.upNext { return (next, true) }
        if let prev = deck.priorReviewed { return (prev, false) }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if isComparing, let current = deck.current, let peer = comparePeer, let client = settings.client {
                compareView(left: current, right: peer.candidate, rightIsNext: peer.isNext, client: client)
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
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(phases: .down) { handleKey($0) }
        .focusedSceneValue(\.trashCommand, TrashCommand(
            title: String(localized: "Mark for Deletion"),
            isEnabled: deck.current != nil,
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
                        url: isZoomed ? client.originalURL(assetID: current.asset.id)
                                      : client.thumbnailURL(assetID: current.asset.id),
                        apiKey: settings.apiKey,
                        contentMode: .fit,
                        placeholderURL: isZoomed ? client.thumbnailURL(assetID: current.asset.id)
                                                 : client.thumbnailURL(assetID: current.asset.id, size: "thumbnail"),
                        fallbackURL: client.originalURL(assetID: current.asset.id)
                    )
                    .id("\(current.asset.id)|\(isZoomed)")
                    .scaleEffect(isZoomed ? 2.5 : 1)
                    .offset(clampedOffset(in: geo.size))
                    .padding(16)
                    .clipped()
                    .contentShape(.rect)
                    .gesture(panGesture(in: geo.size), including: isZoomed ? .all : .none)
                    .onTapGesture(count: 2) { toggleZoom() }
                    .onTapGesture(count: 1) { focused = true }
                    .overlay(alignment: .topLeading) {
                        issueBadges(for: current)
                            .padding(20)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if isZoomed {
                            Text("2.5× Full-Res · Z or double-click to reset")
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(.thinMaterial, in: .capsule)
                                .padding(16)
                                .allowsHitTesting(false)
                        }
                    }
                    .accessibilityLabel(current.asset.originalFileName)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contextMenu {
                Button("Mark for Deletion", systemImage: "trash", role: .destructive) { trashCurrent() }
                    .disabled(deck.current == nil)
                Button("Keep (Reviewed)", systemImage: "checkmark.circle") { keepCurrent() }
                    .disabled(deck.current == nil)
                Button("Previous", systemImage: "chevron.backward") { deck.goToPrevious() }
                    .disabled(!deck.canGoToPrevious)
                Button("Undo", systemImage: "arrow.uturn.backward") { undoAction() }
                    .disabled(!deck.canUndo)
                if let current = deck.current {
                    Divider()
                    Button("Photo Info & Metrics", systemImage: "info.circle") { showInfo = true }
                    Button(isZoomed ? "Reset Zoom" : "Zoom In",
                           systemImage: isZoomed ? "minus.magnifyingglass" : "plus.magnifyingglass") {
                        toggleZoom()
                    }
                    if let webURL = settings.serverURL?.appending(path: "photos/\(current.asset.id)") {
                        Button("Open in Immich Web", systemImage: "safari") { openURL(webURL) }
                    }
                }
            }
        }
    }

    private func issueBadges(for candidate: BadPhotoCandidate) -> some View {
        HStack(spacing: 6) {
            ForEach(candidate.issues) { issue in
                Label(issue.label, systemImage: issue.systemImage)
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(issue.badgeColor.opacity(0.9), in: .capsule)
                    .foregroundStyle(.white)
            }
        }
    }

    // MARK: 2-Up Compare

    private func compareView(left: BadPhotoCandidate, right: BadPhotoCandidate, rightIsNext: Bool, client: ImmichClient) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 1) {
                comparePane(candidate: left, label: String(localized: "1 · Current"), client: client) {
                    if rightIsNext { pickCompareLeft() }
                }
                Divider()
                comparePane(candidate: right,
                            label: rightIsNext ? String(localized: "2 · Up Next") : String(localized: "2 · Previous"),
                            client: client) {
                    if rightIsNext { pickCompareRight() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 16) {
                if rightIsNext {
                    Button { pickCompareLeft() } label: {
                        Label("Keep 1, Trash 2 (1)", systemImage: "1.circle")
                    }
                    .buttonStyle(.bordered)
                    Button { pickCompareRight() } label: {
                        Label("Keep 2, Trash 1 (2)", systemImage: "2.circle")
                    }
                    .buttonStyle(.bordered)
                }
                Button("Exit Compare (Esc)") { isComparing = false }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
    }

    private func comparePane(candidate: BadPhotoCandidate, label: String, client: ImmichClient,
                             onPick: @escaping () -> Void) -> some View {
        GeometryReader { geo in
            ZStack {
                Color(nsColor: .windowBackgroundColor)
                RemoteImageMacView(
                    url: isZoomed ? client.originalURL(assetID: candidate.asset.id)
                                  : client.thumbnailURL(assetID: candidate.asset.id),
                    apiKey: settings.apiKey,
                    contentMode: .fit,
                    placeholderURL: client.thumbnailURL(assetID: candidate.asset.id, size: "thumbnail"),
                    fallbackURL: client.originalURL(assetID: candidate.asset.id)
                )
                .id("\(candidate.asset.id)|\(isZoomed)")
                .scaleEffect(isZoomed ? 2.5 : 1)
                .offset(clampedOffset(in: geo.size))
                .padding(12)
                .clipped()
                .contentShape(.rect)
                .gesture(panGesture(in: geo.size), including: isZoomed ? .all : .none)
                .onTapGesture(count: 2) { toggleZoom() }
            }
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(label)
                        .font(.caption.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.thinMaterial, in: .capsule)
                    issueBadges(for: candidate)
                }
                .padding(12)
            }
        }
    }

    // MARK: Filmstrip

    private func filmstrip(client: ImmichClient) -> some View {
        let recent = deck.recentReviewed
        let upcoming = Array(deck.queue.prefix(26))
        return ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(recent) { candidate in
                        filmstripThumb(candidate: candidate, client: client, isCurrent: false, isReviewed: true)
                            .id("recent-\(candidate.id)")
                    }
                    if !recent.isEmpty && !upcoming.isEmpty {
                        Divider()
                            .frame(height: 36)
                            .padding(.horizontal, 2)
                    }
                    ForEach(upcoming) { candidate in
                        let isCurrent = candidate.id == deck.current?.id
                        filmstripThumb(candidate: candidate, client: client, isCurrent: isCurrent, isReviewed: false)
                            .id(candidate.id)
                            .onTapGesture {
                                if !isCurrent { deck.jump(to: candidate) }
                            }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .frame(height: 60)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
            .onChange(of: deck.current?.id) { _, id in
                guard let id else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                    reader.scrollTo(id, anchor: .center)
                }
            }
            .onAppear {
                if let id = deck.current?.id {
                    reader.scrollTo(id, anchor: .center)
                }
            }
        }
    }

    private func filmstripThumb(candidate: BadPhotoCandidate, client: ImmichClient,
                                isCurrent: Bool, isReviewed: Bool) -> some View {
        Rectangle()
            .fill(Color(nsColor: .quaternarySystemFill))
            .frame(width: 48, height: 48)
            .overlay {
                RemoteImageMacView(
                    url: client.thumbnailURL(assetID: candidate.asset.id, size: "thumbnail"),
                    apiKey: settings.apiKey,
                    contentMode: .fill,
                    showSpinner: false,
                    releaseOnDisappear: true
                )
            }
            .clipShape(.rect(cornerRadius: 5))
            .opacity(isReviewed ? 0.55 : 1)
            .overlay(alignment: .topLeading) {
                if let first = candidate.issues.first {
                    Circle()
                        .fill(first.badgeColor)
                        .frame(width: 8, height: 8)
                        .padding(3)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(isCurrent ? Color.accentColor : Color.clear, lineWidth: 2.5)
            }
            .accessibilityLabel(candidate.asset.originalFileName)
    }

    // MARK: Footer

    private var footer: some View {
        VStack(spacing: 8) {
            if settings.showCardInfo, let current = deck.current {
                VStack(spacing: 1) {
                    Text(current.asset.originalFileName)
                        .font(.subheadline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let meta = cardMetaSummary(for: current) {
                        Text(meta)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 12) {
                deckButton(
                    title: String(localized: "Trash"),
                    systemImage: "trash",
                    shortcut: settings.shortcut(for: .trash).displayString,
                    tint: .red,
                    enabled: deck.current != nil,
                    help: String(localized: "Mark for deletion"),
                    action: trashCurrent
                )
                deckButton(
                    title: String(localized: "Keep"),
                    systemImage: "checkmark.circle",
                    shortcut: settings.shortcut(for: .nextImage).displayString,
                    tint: .green,
                    enabled: deck.current != nil,
                    help: String(localized: "Keep photo and mark reviewed (also K)"),
                    action: keepCurrent
                )
                deckButton(
                    title: String(localized: "Back"),
                    systemImage: "chevron.backward",
                    shortcut: settings.shortcut(for: .previousImage).displayString,
                    tint: .secondary,
                    enabled: deck.canGoToPrevious,
                    help: String(localized: "Previous photo"),
                    action: deck.goToPrevious
                )
                deckButton(
                    title: String(localized: "Undo"),
                    systemImage: "arrow.uturn.backward",
                    shortcut: settings.shortcut(for: .undo).displayString,
                    tint: .orange,
                    enabled: deck.canUndo,
                    help: String(localized: "Undo last action"),
                    action: undoAction
                )
            }

            HStack {
                Text(filterStatusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 8) {
                    if let current = deck.current, let client = settings.client {
                        Button(isComparing ? "Exit Compare" : "Compare",
                               systemImage: isComparing ? "rectangle.split.2x1.fill" : "rectangle.split.2x1") {
                            toggleCompare()
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .disabled(!isComparing && comparePeer == nil)
                        .help("Side-by-side compare with next flagged shot (C)")

                        Button(isZoomed ? "Reset Zoom" : "Zoom",
                               systemImage: isZoomed ? "minus.magnifyingglass" : "plus.magnifyingglass") {
                            toggleZoom()
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Toggle 2.5× Full-Res Zoom (Z)")

                        Button(settings.showFilmstrip ? "Hide Filmstrip" : "Show Filmstrip",
                               systemImage: settings.showFilmstrip ? "film.fill" : "film") {
                            settings.showFilmstrip.toggle()
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Toggle Filmstrip (F)")

                        Button("Info", systemImage: "info.circle") {
                            showInfo.toggle()
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Flagged Issues & Quality Metrics (I)")
                        .popover(isPresented: $showInfo, arrowEdge: .top) {
                            BadPhotoInfoPopoverView(candidate: current, client: client)
                        }
                    }

                    Button("Shortcuts", systemImage: "questionmark.circle") {
                        showShortcuts.toggle()
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Keyboard Shortcuts (?)")

                    Button {
                        onClose()
                    } label: {
                        Label("Grid", systemImage: "square.grid.2x2")
                    }
                    .keyboardShortcut(settings.shortcut(for: .openGrid))
                }
            }
            .overlay {
                HStack(spacing: 10) {
                    Text("\(min(deck.reviewedCount + 1, max(deck.totalCount, 1))) of \(deck.totalCount)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                    miniCounters
                }
            }
        }
        .padding(12)
    }

    private func deckButton(title: String, systemImage: String, shortcut: String,
                            tint: Color, enabled: Bool, help: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.title3)
                    .frame(height: 22)
                Text(title)
                    .font(.caption)
                    .lineLimit(1)
                Text(shortcut)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: .rect(cornerRadius: 4))
            }
            .padding(.vertical, 4)
            .frame(width: 84)
            .contentShape(.rect)
        }
        .buttonStyle(.bordered)
        .tint(tint)
        .disabled(!enabled)
        .help(help)
    }

    @ViewBuilder
    private var miniCounters: some View {
        if deck.trashedCount > 0 || deck.keptCount > 0 {
            HStack(spacing: 8) {
                if deck.trashedCount > 0 {
                    Label("\(deck.trashedCount)", systemImage: "trash.fill")
                        .foregroundStyle(.red)
                }
                if deck.keptCount > 0 {
                    Label("\(deck.keptCount)", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            }
            .font(.caption.monospacedDigit())
            .labelStyle(.titleAndIcon)
        }
    }

    private var filterStatusText: String {
        if let issue = session.issueFilter {
            return "\(session.sensitivity.label) · \(issue.label)"
        }
        return session.sensitivity.label
    }

    private func cardMetaSummary(for candidate: BadPhotoCandidate) -> String? {
        var parts: [String] = []
        if let date = candidate.asset.formattedCameraDateTime { parts.append(date) }
        let m = candidate.metrics
        if let w = m.pixelWidth, let h = m.pixelHeight { parts.append("\(w)×\(h)") }
        if let s = m.peakSharpness { parts.append(String(format: "Sharpness %.0f", s)) }
        if let q = m.aestheticsScore { parts.append(String(format: "Quality %.2f", q)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Actions & Keyboard

    private func trashCurrent() {
        guard deck.current != nil else { return }
        deck.trashCurrent()
        showHUD(String(localized: "Marked for Trash"), icon: "trash.fill", tint: .red)
    }

    private func keepCurrent() {
        guard deck.current != nil else { return }
        deck.keepCurrent()
    }

    private func undoAction() {
        guard deck.canUndo else { return }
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
