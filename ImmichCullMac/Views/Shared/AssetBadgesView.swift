import SwiftUI

/// Small status capsule for the state a session already knows about an asset:
/// culled, favorited, or in the destination album.
///
/// Uses a lightweight translucent dark capsule in scrolling grids (`compact`)
/// instead of `.thinMaterial` — mounting dozens of `NSVisualEffectView`
/// backdrop-blur layers inside a macOS `ScrollView` stalls WindowServer and
/// beachballs the UI. The single-card deck keeps `.thinMaterial`.
struct AssetStateBadgesView: View {
    let state: AssetCullState
    var compact = false

    var body: some View {
        if !state.isEmpty {
            HStack(spacing: 4) {
                if state.isChecked {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                }
                if state.isFavorite {
                    Image(systemName: "heart.fill")
                        .foregroundStyle(.pink)
                }
                if state.isInDestinationAlbum {
                    Image(systemName: "checkmark.rectangle.stack.fill")
                        .foregroundStyle(.blue)
                }
            }
            .font(compact ? .caption2 : .caption)
            .padding(.horizontal, compact ? 5 : 8)
            .padding(.vertical, compact ? 2 : 4)
            .background {
                if compact {
                    Capsule().fill(.black.opacity(0.62))
                } else {
                    Capsule().fill(.thinMaterial)
                }
            }
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
        }
    }

    private var accessibilityLabel: String {
        var parts: [String] = []
        if state.isChecked { parts.append(String(localized: "Culled")) }
        if state.isFavorite { parts.append(String(localized: "Favorite")) }
        if state.isInDestinationAlbum { parts.append(String(localized: "In destination album")) }
        return parts.joined(separator: ", ")
    }
}

/// A corner badge marking a video or Live Photo, unified with the iOS pill style.
struct MediaKindBadgeView: View {
    let asset: ImmichAsset

    var body: some View {
        if asset.type == .video {
            Image(systemName: "video.fill")
                .font(.caption2)
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .background(.black.opacity(0.45), in: .capsule)
                .allowsHitTesting(false)
                .accessibilityLabel("Video")
        } else if asset.isLivePhoto {
            Image(systemName: "livephoto")
                .font(.caption2)
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 3)
                .background(.black.opacity(0.45), in: .capsule)
                .allowsHitTesting(false)
                .accessibilityLabel("Live Photo")
        }
    }
}
