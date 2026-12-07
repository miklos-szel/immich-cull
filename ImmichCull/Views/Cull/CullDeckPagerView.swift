import SwiftUI

/// Interactive swipe pager isolated into its own view so 60–120Hz `dragOffset`
/// updates never re-evaluate the deck's footer, stats, caption, or legend.
struct CullDeckPagerView: View {
    let session: CullSession
    let client: ImmichClient
    let isVideoPaused: Bool
    @Binding var isCommitting: Bool

    @Environment(SettingsStore.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var dragOffset: CGSize = .zero
    /// Action being committed. While set, the drag state is frozen so the
    /// release animation cannot flip the action marker mid-flight, and new
    /// drags/undo are ignored until the handoff completes.
    @State private var committingAction: SwipeAction?
    @State private var isTopCardZoomed = false
    @State private var trashHapticTick = 0
    @State private var actionHapticTick = 0
    @State private var thresholdHapticTick = 0
    @State private var crossedThreshold = false

    private static let threshold = 80.0
    private static let pageGap = 4.0
    private static let edgeResistance = 0.35

    var body: some View {
        GeometryReader { proxy in
            let page = proxy.size.width + Self.pageGap
            ZStack {
                // Keyed by asset ID so a card keeps its identity — and its
                // already-loaded image — when the queue advances underneath it.
                ForEach(deckCards) { card in
                    AssetCardView(
                        asset: card.asset,
                        client: client,
                        isTopCard: card.slot == 0,
                        state: session.state(for: card.asset),
                        isVideoPaused: isVideoPaused,
                        onZoomChanged: { zoomed in
                            if card.slot == 0 { isTopCardZoomed = zoomed }
                        },
                        onUnavailable: {
                            Task { await session.verifyAndDropIfMissing(card.asset) }
                        }
                    )
                    .offset(x: offsetX(for: card.slot, page: page),
                            y: card.slot == 0 ? verticalOffset : 0)
                    .accessibilityHidden(card.slot != 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) {
                TrashMarkerView(
                    action: markerAction,
                    state: session.current.map(session.state(for:)) ?? AssetCullState(),
                    progress: markerProgress
                )
                .padding(.top, 16)
            }
            .contentShape(.rect)
            .gesture(dragGesture(page: page), including: isTopCardZoomed ? .none : .all)
            .accessibilityAction(named: Text("Trash")) { perform(.trash) }
            .accessibilityAction(named: Text("Next Image")) { perform(.nextImage) }
            .accessibilityAction(named: Text(favoriteAccessibilityTitle)) { perform(.favorite) }
            .accessibilityAction(named: Text(albumAccessibilityTitle)) {
                if session.hasDestinationAlbum { perform(.saveToAlbum) }
            }
            .accessibilityAction(named: Text("Previous Image")) {
                if session.canGoToPreviousImage { perform(.previousImage) }
            }
            .accessibilityAction(named: Text("Undo")) {
                if session.canUndo { perform(.undo) }
            }
        }
        .clipped()
        .padding(.horizontal)
        .padding(.top, 8)
        .sensoryFeedback(.warning, trigger: trashHapticTick)
        .sensoryFeedback(.impact(weight: .light), trigger: actionHapticTick)
        .sensoryFeedback(.selection, trigger: thresholdHapticTick)
        .onChange(of: session.current?.id) { _, _ in
            isTopCardZoomed = false
        }
    }

    // MARK: Deck contents

    /// One card per visible page: -1 left neighbour, 0 current, +1 right neighbour.
    private struct DeckCard: Identifiable {
        let asset: ImmichAsset
        let slot: Int
        var id: String { asset.id }
    }

    private var deckCards: [DeckCard] {
        var cards: [DeckCard] = []
        var seen: Set<String> = []
        if let left = leftNeighbourAsset, seen.insert(left.id).inserted {
            cards.append(DeckCard(asset: left, slot: -1))
        }
        if let current = session.current, seen.insert(current.id).inserted {
            cards.append(DeckCard(asset: current, slot: 0))
        }
        if let right = rightNeighbourAsset, seen.insert(right.id).inserted {
            cards.append(DeckCard(asset: right, slot: 1))
        }
        return cards
    }

    /// The asset revealed when dragging right (sliding slot -1 in from the left).
    private var leftNeighbourAsset: ImmichAsset? {
        neighbourAsset(for: settings.action(for: .right))
    }

    /// The asset revealed when dragging left (sliding slot +1 in from the right).
    private var rightNeighbourAsset: ImmichAsset? {
        neighbourAsset(for: settings.action(for: .left))
    }

    private func neighbourAsset(for action: SwipeAction) -> ImmichAsset? {
        switch action {
        case .undo: session.canUndo ? session.previousAsset : nil
        case .previousImage: session.priorReviewedAsset
        case .disabled: nil
        case .trash, .nextImage, .saveToAlbum, .favorite: session.upNext
        }
    }

    private var isVerticalDrag: Bool {
        committingAction == nil && abs(dragOffset.height) > abs(dragOffset.width)
    }

    private func offsetX(for slot: Int, page: Double) -> Double {
        Double(slot) * page + pagedOffset
    }

    /// Horizontal offset with rubber-banding when there is no page to reveal,
    /// locked to 0 during vertical drags so upward swipes don't pull neighbours.
    private var pagedOffset: Double {
        if isVerticalDrag { return 0 }
        let x = dragOffset.width
        if x < 0 && rightNeighbourAsset == nil { return x * Self.edgeResistance }
        if x > 0 && leftNeighbourAsset == nil { return x * Self.edgeResistance }
        return x
    }

    /// Vertical drags lift the current card only; horizontal drags page.
    private var verticalOffset: Double {
        isVerticalDrag ? dragOffset.height : 0
    }

    private var activeDirection: SwipeDirection? {
        guard committingAction == nil else { return nil }
        guard max(abs(dragOffset.width), abs(dragOffset.height)) > 12 else { return nil }
        if abs(dragOffset.height) > abs(dragOffset.width) {
            return dragOffset.height < 0 ? .up : .down
        }
        return dragOffset.width < 0 ? .left : .right
    }

    private var pendingAction: SwipeAction? {
        guard let activeDirection else { return nil }
        let action = settings.action(for: activeDirection)
        switch action {
        case .disabled: return nil
        case .undo: return session.canUndo ? action : nil
        case .previousImage: return session.canGoToPreviousImage ? action : nil
        default: return action
        }
    }

    private var markerAction: SwipeAction? {
        committingAction ?? pendingAction
    }

    private var markerProgress: Double {
        if committingAction != nil { return 1 }
        guard pendingAction != nil else { return 0 }
        return min(max(abs(dragOffset.width), abs(dragOffset.height)) / Self.threshold, 1)
    }

    private var favoriteAccessibilityTitle: String {
        guard let current = session.current, session.state(for: current).isFavorite else {
            return String(localized: "Favorite")
        }
        return String(localized: "Unfavorite")
    }

    private var albumAccessibilityTitle: String {
        guard let current = session.current, session.state(for: current).isInDestinationAlbum else {
            return String(localized: "Add to Album")
        }
        return String(localized: "Remove from Album")
    }

    // MARK: Gesture

    private func dragGesture(page: Double) -> some Gesture {
        DragGesture()
            .onChanged { value in
                guard committingAction == nil else { return }
                dragOffset = value.translation
                let distance = max(abs(value.translation.width), abs(value.translation.height))
                let nowCrossed = distance >= Self.threshold && pendingAction != nil
                if nowCrossed && !crossedThreshold {
                    thresholdHapticTick += 1
                }
                crossedThreshold = nowCrossed
            }
            .onEnded { value in
                crossedThreshold = false
                guard committingAction == nil else { return }
                handleDragEnd(value.translation, page: page)
            }
    }

    private func handleDragEnd(_ translation: CGSize, page: Double) {
        guard let direction = Self.direction(of: translation) else {
            snapBack()
            return
        }
        let action = settings.action(for: direction)
        guard action != .disabled else {
            snapBack()
            return
        }
        // Guard non-advancing / unavailable actions before committing animation
        // so the card doesn't slide away only to snap violently back.
        if action == .undo && !session.canUndo {
            snapBack()
            return
        }
        if action == .previousImage && !session.canGoToPreviousImage {
            snapBack()
            return
        }
        if action == .saveToAlbum && !session.hasDestinationAlbum {
            snapBack()
            session.saveCurrentToAlbum()
            return
        }

        guard !reduceMotion else {
            dragOffset = .zero
            perform(action)
            return
        }
        committingAction = action
        isCommitting = true

        // Horizontal swipes slide along the dragged direction; vertical swipes
        // slide forward unless the action is backward (undo / previousImage).
        let targetX: Double
        switch direction {
        case .left: targetX = -page
        case .right: targetX = page
        case .up, .down:
            let backward = (action == .undo || action == .previousImage)
            targetX = backward ? page : -page
        }

        withAnimation(.snappy(duration: 0.28)) {
            dragOffset = CGSize(width: targetX, height: 0)
        } completion: {
            perform(action)
            dragOffset = .zero
            committingAction = nil
            isCommitting = false
        }
    }

    private func perform(_ action: SwipeAction) {
        switch action {
        case .trash:
            session.trashCurrent()
            trashHapticTick += 1
        case .nextImage:
            session.skipCurrent()
            actionHapticTick += 1
        case .saveToAlbum:
            session.saveCurrentToAlbum()
            actionHapticTick += 1
        case .favorite:
            session.favoriteCurrent()
            actionHapticTick += 1
        case .previousImage:
            session.goToPreviousImage()
            actionHapticTick += 1
        case .undo:
            session.undo()
            actionHapticTick += 1
        case .disabled:
            break
        }
    }

    private static func direction(of translation: CGSize) -> SwipeDirection? {
        if abs(translation.height) > abs(translation.width) {
            if translation.height < -threshold { return .up }
            if translation.height > threshold { return .down }
        } else {
            if translation.width < -threshold { return .left }
            if translation.width > threshold { return .right }
        }
        return nil
    }

    private func snapBack() {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
            dragOffset = .zero
        }
    }
}
