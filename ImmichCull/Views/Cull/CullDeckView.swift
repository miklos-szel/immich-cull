import SwiftUI

/// The swipeable card deck plus footer controls. Swipe directions map to
/// actions via Settings (defaults: up = trash, left = next image, down = add
/// to album, right = previous image).
///
/// The interactive pager (`CullDeckPagerView`) owns its own drag state so
/// 60–120Hz gesture ticks never re-evaluate the footer below.
struct CullDeckView: View {
    let session: CullSession
    let client: ImmichClient
    var isVideoPaused = false
    var onAddToAlbum: (() -> Void)? = nil

    @Environment(SettingsStore.self) private var settings
    @State private var isCommitting = false

    var body: some View {
        VStack(spacing: 0) {
            CullDeckPagerView(
                session: session,
                client: client,
                isVideoPaused: isVideoPaused,
                isCommitting: $isCommitting
            )
            footer
        }
    }

    private var footer: some View {
        VStack(spacing: 6) {
            if settings.showCardInfo, let current = session.current {
                CardCaptionView(asset: current)
            }
            SessionStatsView(session: session)
            HStack {
                HStack(spacing: 14) {
                    Button("Undo", systemImage: "arrow.uturn.backward", action: session.undo)
                        .disabled(!session.canUndo || isCommitting)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    if let onAddToAlbum {
                        Button("Add to Album", systemImage: "rectangle.stack.badge.plus", action: onAddToAlbum)
                            .labelStyle(.iconOnly)
                            .disabled(session.current == nil || isCommitting)
                    }
                }
                Spacer()
                GestureLegendView()
            }
            .overlay {
                // Overlaid so asymmetric left/right controls never push the
                // counter off-center.
                let suffix = session.isLoadingMoreAssets || session.pagingFailed ? "+" : ""
                Text("\(min(session.reviewedCount + 1, session.totalCount)) of \(session.totalCount)\(suffix)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal)
        }
        .padding(.vertical, 8)
    }
}
