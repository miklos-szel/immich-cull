import SwiftUI

/// Overlay badge that fades in while a drag would trigger an action (Trash,
/// Favorite/Unfavorite, Add/Remove from Album, Undo). Overlaid on the deck so
/// it never affects layout.
struct TrashMarkerView: View {
    let action: SwipeAction?
    var state: AssetCullState = .init()
    let progress: Double

    var body: some View {
        if let badge {
            Label(badge.title, systemImage: badge.systemImage)
                .font(.headline)
                .bold()
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(badge.tint.opacity(0.92), in: .capsule)
                .opacity(progress)
                .animation(.easeOut(duration: 0.15), value: progress)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var badge: (title: String, systemImage: String, tint: Color)? {
        switch action {
        case .trash:
            (String(localized: "Trash"), "trash.fill", .red)
        case .favorite:
            state.isFavorite
                ? (String(localized: "Unfavorite"), "heart.slash.fill", .pink)
                : (String(localized: "Favorite"), "heart.fill", .pink)
        case .saveToAlbum:
            state.isInDestinationAlbum
                ? (String(localized: "Remove from Album"), "rectangle.stack.badge.minus", .blue)
                : (String(localized: "Add to Album"), "rectangle.stack.badge.plus", .blue)
        case .undo:
            (String(localized: "Undo"), "arrow.uturn.backward", .orange)
        default:
            nil
        }
    }
}
