import SwiftUI

/// The single-card culling view. Keyboard-first: every action has a configurable
/// shortcut handled here; the footer buttons are the mouse fallback and display
/// each shortcut. Supports Z / double-click 100% zoom, I for EXIF info, and
/// live toggle button labels with a subtle action confirmation HUD.
struct CullDeckMacView: View {
    let session: CullSession
    var isPaused = false

    @Environment(SettingsStore.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @FocusState private var focused: Bool
    @State private var showOverview = false
    @State private var showInfo = false
    @State private var video = VideoPlaybackController()
    @State private var isZoomed = false
    @State private var panOffset: CGSize = .zero
    @State private var dragDelta: CGSize = .zero
    @State private var hudFeedback: (id: UUID, label: String, icon: String, tint: Color)?

    var body: some View {
        VStack(spacing: 0) {
            card
            Divider()
            footer
        }
        .overlay(alignment: .top) {
            if let message = session.errorMessage {
                errorBanner(message)
            } else if let hud = hudFeedback {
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
        .animation(reduceMotion ? nil : .default, value: session.errorMessage)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(phases: .down) { handleKey($0) }
        .focusedSceneValue(\.trashCommand, TrashCommand(
            title: String(localized: "Move to Trash"),
            isEnabled: isEnabled(.trash),
            perform: { dispatch(.trash) }))
        // Advancing off a video stops and releases it so it doesn't keep buffering.
        .onChange(of: session.current?.id) { _, _ in
            if session.current?.type != .video {
                video.stop()
            } else {
                video.pause()
            }
            resetZoom()
        }
        .onChange(of: isPaused) { _, paused in
            if paused { video.pause() } else { focused = true }
        }
        .onChange(of: showOverview) { _, shown in
            if shown { video.pause() } else { focused = true }
        }
        .onChange(of: showInfo) { _, shown in
            if !shown { focused = true }
        }
        .onDisappear { video.stop() }
        .sheet(isPresented: $showOverview) {
            CullOverviewMacView(session: session) { showOverview = false }
                .frame(minWidth: 700, minHeight: 520)
        }
    }

    // MARK: Card

    @ViewBuilder
    private var card: some View {
        let client = settings.client
        GeometryReader { geo in
            ZStack {
                Color(nsColor: .windowBackgroundColor)
                if let current = session.current, let client {
                    if current.type == .video {
                        VideoCardMacView(controller: video,
                                         url: client.videoPlaybackURL(assetID: current.id),
                                         apiKey: settings.apiKey)
                            .padding(16)
                            .overlay(alignment: .topLeading) { stateBadges(for: current) }
                    } else {
                        RemoteImageMacView(
                            url: client.thumbnailURL(assetID: current.id),
                            apiKey: settings.apiKey,
                            contentMode: .fit,
                            fallbackURL: client.originalURL(assetID: current.id),
                            onUnavailable: {
                                Task { await session.verifyAndDropIfMissing(current) }
                            })
                        .id(current.id)
                        .scaleEffect(isZoomed ? 2.5 : 1)
                        .offset(clampedOffset(in: geo.size))
                        .padding(16)
                        .clipped()
                        .contentShape(.rect)
                        .gesture(panGesture(in: geo.size), including: isZoomed ? .all : .none)
                        .onTapGesture(count: 2) { toggleZoom() }
                        .onTapGesture(count: 1) { focused = true }
                        .overlay(alignment: .topLeading) { stateBadges(for: current) }
                        .overlay(alignment: .bottomTrailing) {
                            if isZoomed {
                                Text("2.5× · Click Z or double-click to reset")
                                    .font(.caption)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(.thinMaterial, in: .capsule)
                                    .padding(16)
                                    .allowsHitTesting(false)
                            }
                        }
                        .accessibilityLabel(current.originalFileName)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contextMenu {
                // Same actions as the footer, for the photo on screen.
                ForEach(MacAction.deckActions) { action in
                    Button(buttonTitle(for: action), systemImage: buttonIcon(for: action)) { dispatch(action) }
                        .disabled(!isEnabled(action))
                    if action == .favorite { Divider() }
                }
                if let current = session.current {
                    Divider()
                    Button("Photo Info", systemImage: "info.circle") { showInfo = true }
                    if current.type == .image {
                        Button(isZoomed ? "Reset Zoom" : "Zoom In", systemImage: isZoomed ? "minus.magnifyingglass" : "plus.magnifyingglass") {
                            toggleZoom()
                        }
                    }
                    if let webURL = settings.serverURL?.appending(path: "photos/\(current.id)") {
                        Button("Open in Immich Web", systemImage: "safari") { openURL(webURL) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func stateBadges(for asset: ImmichAsset) -> some View {
        let state = session.state(for: asset)
        if !state.isEmpty {
            AssetStateBadgesView(state: state)
                .padding(20)
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(message)
                .font(.callout)
                .lineLimit(2)
            Button("Dismiss", systemImage: "xmark") {
                session.errorMessage = nil
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.red.opacity(0.92), in: .rect(cornerRadius: 12))
        .shadow(radius: 4)
        .padding(.top, 10)
        .padding(.horizontal, 20)
        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
    }

    // MARK: Footer

    private var footer: some View {
        VStack(spacing: 8) {
            if settings.showCardInfo, let current = session.current {
                VStack(spacing: 1) {
                    Text(current.originalFileName)
                        .font(.subheadline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let date = current.formattedCameraDateTime {
                        Text(date)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 12) {
                ForEach(MacAction.deckActions) { action in
                    actionButton(action)
                }
            }

            HStack {
                mediaFilterMenu
                Spacer()
                HStack(spacing: 8) {
                    if let current = session.current, let client = settings.client {
                        if current.type == .image {
                            Button(isZoomed ? "Reset Zoom" : "Zoom", systemImage: isZoomed ? "minus.magnifyingglass" : "plus.magnifyingglass") {
                                toggleZoom()
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Toggle Zoom (Z)")
                        }
                        Button("Info", systemImage: "info.circle") {
                            showInfo.toggle()
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Photo Info (I)")
                        .popover(isPresented: $showInfo, arrowEdge: .top) {
                            AssetInfoMacView(asset: current, client: client)
                        }
                    }
                    Button {
                        showOverview = true
                    } label: {
                        Label("Grid", systemImage: "square.grid.2x2")
                    }
                    .keyboardShortcut(settings.shortcut(for: .openGrid))
                }
            }
            .overlay {
                // Overlaid so asymmetric left/right controls never shift the
                // counter off-center relative to the action buttons above.
                Text("\(min(session.reviewedCount + 1, session.totalCount)) of \(session.totalCount)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
    }

    private func actionButton(_ action: MacAction) -> some View {
        Button {
            dispatch(action)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: buttonIcon(for: action))
                    .font(.title3)
                    .frame(height: 22)
                Text(buttonShortLabel(for: action))
                    .font(.caption)
                    .lineLimit(1)
                Text(settings.shortcut(for: action).displayString)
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
        .tint(action.tint)
        .disabled(!isEnabled(action))
        .help(buttonTitle(for: action))
    }

    private var currentState: AssetCullState {
        session.current.map(session.state(for:)) ?? AssetCullState()
    }

    private func buttonIcon(for action: MacAction) -> String {
        switch action {
        case .favorite: currentState.isFavorite ? "heart.fill" : "heart"
        case .saveToAlbum: currentState.isInDestinationAlbum ? "rectangle.stack.fill" : "rectangle.stack.badge.plus"
        default: action.systemImage
        }
    }

    private func buttonShortLabel(for action: MacAction) -> String {
        switch action {
        case .favorite: currentState.isFavorite ? String(localized: "Unfav") : action.shortLabel
        case .saveToAlbum: currentState.isInDestinationAlbum ? String(localized: "Remove") : action.shortLabel
        default: action.shortLabel
        }
    }

    private func buttonTitle(for action: MacAction) -> String {
        switch action {
        case .favorite: currentState.isFavorite ? String(localized: "Unfavorite") : String(localized: "Favorite")
        case .saveToAlbum: currentState.isInDestinationAlbum ? String(localized: "Remove from Album") : String(localized: "Add to Album")
        default: action.label
        }
    }

    private var mediaFilterMenu: some View {
        Menu {
            ForEach(MediaTypeFilter.allCases) { option in
                Button {
                    session.setMediaFilter(option)
                } label: {
                    if session.mediaFilter == option {
                        Label(option.label, systemImage: "checkmark")
                    } else {
                        Text(option.label)
                    }
                }
            }
            Divider()
            // Applies to this run at once and, like the Settings switch it
            // mirrors, is remembered for the next.
            Toggle("Offer Already-Culled Photos", isOn: Binding(
                get: { session.offersCulled },
                set: { offered in
                    Task {
                        await session.setOffersCulled(offered)
                        // What the run actually applied: a failed fetch leaves
                        // it off, and the setting shouldn't claim otherwise.
                        settings.reOfferChecked = session.offersCulled
                    }
                }))
                .disabled(session.isLoadingCulled)
        } label: {
            Label(filterMenuTitle, systemImage: session.mediaFilter.systemImage)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private var filterMenuTitle: String {
        session.offersCulled
            ? String(localized: "\(session.mediaFilter.label), incl. culled")
            : session.mediaFilter.label
    }

    // MARK: Zoom

    private func toggleZoom() {
        guard session.current?.type == .image else { return }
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

    // MARK: Dispatch

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        // A configured deck-action binding wins first — even a bare Space the
        // user has bound to an action, which would otherwise be swallowed below.
        for action in MacAction.deckActions where settings.matches(press, action) {
            guard isEnabled(action) else { return .handled }
            dispatch(action)
            return .handled
        }
        // Unbound utility keys: Z toggles zoom, I toggles EXIF info.
        if press.modifiers.isEmpty {
            let char = press.characters.lowercased()
            if char == "z", session.current?.type == .image {
                toggleZoom()
                return .handled
            }
            if char == "i", session.current != nil {
                showInfo.toggle()
                return .handled
            }
            // Otherwise bare Space plays/pauses the current video (its default), and
            // is ignored on photos so it stays free for other uses.
            if press.key == .space {
                guard session.current?.type == .video else { return .ignored }
                video.toggle()
                return .handled
            }
        }
        return .ignored
    }

    private func isEnabled(_ action: MacAction) -> Bool {
        switch action {
        case .undo: session.canUndo
        case .previousImage: session.canGoToPreviousImage
        case .saveToAlbum: session.hasDestinationAlbum && session.current != nil
        case .trash, .nextImage, .favorite: session.current != nil
        default: true
        }
    }

    private func dispatch(_ action: MacAction) {
        let stateBefore = currentState
        switch action {
        case .trash:
            session.trashCurrent()
            showHUD(String(localized: "Trashed"), icon: "trash.fill", tint: .red)
        case .nextImage:
            session.skipCurrent()
        case .saveToAlbum:
            session.saveCurrentToAlbum()
            if session.hasDestinationAlbum {
                showHUD(stateBefore.isInDestinationAlbum ? String(localized: "Removed from Album") : String(localized: "Added to Album"),
                        icon: stateBefore.isInDestinationAlbum ? "rectangle.stack.badge.minus" : "rectangle.stack.fill",
                        tint: .blue)
            }
        case .favorite:
            session.favoriteCurrent()
            showHUD(stateBefore.isFavorite ? String(localized: "Unfavorited") : String(localized: "Favorited"),
                    icon: stateBefore.isFavorite ? "heart.slash" : "heart.fill",
                    tint: .pink)
        case .previousImage:
            session.goToPreviousImage()
        case .undo:
            session.undo()
            showHUD(String(localized: "Undone"), icon: "arrow.uturn.backward", tint: .orange)
        default:
            break
        }
    }

    private func showHUD(_ label: String, icon: String, tint: Color) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.15)) {
            hudFeedback = (UUID(), label, icon, tint)
        }
    }
}
