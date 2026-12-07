import SwiftUI

/// One photo or video card in the deck. Supports pinch-to-zoom and double-tap
/// zoom (2.5×) on photos so focus and expressions can be checked without
/// leaving the deck.
struct AssetCardView: View {
    let asset: ImmichAsset
    let client: ImmichClient
    let isTopCard: Bool
    var state: AssetCullState = .init()
    var isVideoPaused = false
    /// Reported to the deck pager so horizontal/vertical swipes pause while
    /// zoomed in and panning around a photo.
    var onZoomChanged: (Bool) -> Void = { _ in }
    /// Called when the server has neither a preview nor the original.
    var onUnavailable: (() -> Void)?

    /// A Live Photo stays a still until tapped, then plays its paired movie —
    /// unlike a plain video, which plays as soon as it's the top card.
    @State private var isPlayingLive = false
    @State private var zoomScale: CGFloat = 1
    @State private var gestureScale: CGFloat = 1
    @State private var panOffset: CGSize = .zero
    @State private var dragDelta: CGSize = .zero

    private var effectiveScale: CGFloat {
        min(max(zoomScale * gestureScale, 1), 5)
    }

    private var isZoomed: Bool {
        effectiveScale > 1.02
    }

    var body: some View {
        // The still is always drawn; for a top-card video the player is laid over
        // it. An AVPlayerLayer is transparent until it has frames, so the poster
        // shows through until playback starts — no spinner flash on the swap.
        GeometryReader { geo in
            RemoteImageView(
                url: client.thumbnailURL(assetID: asset.id),
                apiKey: client.apiKey,
                // Only stills can fall back to the original; a video's original is a
                // movie file, not something UIImage decodes.
                fallbackURL: asset.type == .image ? client.originalURL(assetID: asset.id) : nil,
                onUnavailable: onUnavailable
            )
            .scaleEffect(effectiveScale)
            .offset(clampedOffset(in: geo.size))
            .overlay {
                if isTopCard, let videoURL = playableVideoURL {
                    VideoCardView(
                        url: videoURL,
                        apiKey: client.apiKey,
                        isPaused: isVideoPaused,
                        showsControls: asset.type == .video
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .simultaneousGesture(magnifyGesture, including: (isTopCard && asset.type == .image) ? .all : .none)
            .gesture(panGesture(in: geo.size), including: (isTopCard && zoomScale > 1.02) ? .all : .none)
            .onTapGesture(count: 2) {
                guard isTopCard, asset.type == .image else { return }
                withAnimation(.snappy(duration: 0.22)) {
                    if zoomScale > 1.02 {
                        resetZoom()
                    } else {
                        zoomScale = 2.5
                        panOffset = .zero
                    }
                }
            }
            .onTapGesture(count: 1) { toggleLivePlayback() }
        }
        .onChange(of: isTopCard) { _, isTop in
            if !isTop {
                isPlayingLive = false
                resetZoom()
            }
        }
        .onChange(of: isZoomed) { _, zoomed in
            if isTopCard { onZoomChanged(zoomed) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Letterboxing follows the theme — white in light mode, dark in dark —
        // so the card blends into the screen instead of sitting in a black box.
        .background(.background)
        .clipShape(.rect(cornerRadius: 16))
        // Labelled before the overlay is attached, so the badges stay a
        // separate accessibility element instead of being folded into the
        // card's own label — which also keeps them queryable from UI tests.
        .accessibilityLabel(asset.originalFileName)
        .accessibilityHint(asset.isLivePhoto ? String(localized: "Double-tap to play or pause Live Photo") : "")
        // Top *leading*: the action marker owns the top centre of the deck.
        .overlay(alignment: .topLeading) {
            AssetStateBadgesView(state: state)
                .padding(12)
        }
        .overlay(alignment: .bottomLeading) {
            MediaKindBadgeView(asset: asset)
        }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                gestureScale = value.magnification
            }
            .onEnded { value in
                let target = min(max(zoomScale * value.magnification, 1), 5)
                gestureScale = 1
                withAnimation(.snappy(duration: 0.2)) {
                    if target <= 1.05 {
                        resetZoom()
                    } else {
                        zoomScale = target
                    }
                }
            }
    }

    private func panGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                dragDelta = value.translation
            }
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
        guard effectiveScale > 1.01 else { return .zero }
        let maxX = size.width * (effectiveScale - 1) / 2
        let maxY = size.height * (effectiveScale - 1) / 2
        return CGSize(
            width: min(max(raw.width, -maxX), maxX),
            height: min(max(raw.height, -maxY), maxY)
        )
    }

    private func resetZoom() {
        zoomScale = 1
        gestureScale = 1
        panOffset = .zero
        dragDelta = .zero
        onZoomChanged(false)
    }

    /// The movie to lay over the still: a plain video's own stream, or a tapped
    /// Live Photo's paired motion. `nil` means show the still alone.
    private var playableVideoURL: URL? {
        if asset.type == .video {
            return client.videoPlaybackURL(assetID: asset.id)
        }
        if asset.isLivePhoto, isPlayingLive, let motionID = asset.livePhotoVideoId {
            return client.videoPlaybackURL(assetID: motionID)
        }
        return nil
    }

    private func toggleLivePlayback() {
        guard isTopCard, asset.isLivePhoto, !isZoomed else { return }
        isPlayingLive.toggle()
    }
}
