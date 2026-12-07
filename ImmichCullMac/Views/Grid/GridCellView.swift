import SwiftUI

/// One square thumbnail in the browse grid, with selection ring and badges.
///
/// The square is defined by the background rectangle (which takes the column
/// width); the image is an *overlay* so its `.fill` scaling can't push the cell
/// wider than its column — that overflow made neighbouring thumbnails overlap.
struct GridCellView: View, Equatable {
    let asset: ImmichAsset
    let client: ImmichClient?
    let apiKey: String
    let state: AssetCullState
    let isSelected: Bool
    let isCursor: Bool
    /// False in jump-only grids (like `CullOverviewMacView`) so cells don't
    /// display misleading multi-select circles.
    var showSelectionIndicator = true

    nonisolated static func == (lhs: GridCellView, rhs: GridCellView) -> Bool {
        lhs.asset.id == rhs.asset.id
            && lhs.asset.type == rhs.asset.type
            && lhs.asset.isLivePhoto == rhs.asset.isLivePhoto
            && lhs.asset.originalFileName == rhs.asset.originalFileName
            && lhs.client?.serverURL == rhs.client?.serverURL
            && lhs.apiKey == rhs.apiKey
            && lhs.state == rhs.state
            && lhs.isSelected == rhs.isSelected
            && lhs.isCursor == rhs.isCursor
            && lhs.showSelectionIndicator == rhs.showSelectionIndicator
    }

    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .quaternarySystemFill))
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let client {
                    RemoteImageMacView(
                        url: client.thumbnailURL(assetID: asset.id, size: "thumbnail"),
                        apiKey: apiKey,
                        contentMode: .fill,
                        // Only stills can fall back to the original; a video's
                        // original is a movie file that NSImage can't decode.
                        fallbackURL: asset.type == .image ? client.originalURL(assetID: asset.id) : nil,
                        showSpinner: false,
                        releaseOnDisappear: true)
                }
            }
            .clipShape(.rect(cornerRadius: 8))
            .overlay(alignment: .topLeading) {
                AssetStateBadgesView(state: state, compact: true).padding(4)
            }
            .overlay(alignment: .bottomLeading) {
                MediaKindBadgeView(asset: asset).padding(4)
            }
            .overlay(alignment: .topTrailing) {
                if showSelectionIndicator {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.body)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, isSelected ? Color.accentColor : Color.black.opacity(0.35))
                        .padding(4)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(isSelected ? Color.accentColor : (isCursor ? Color.secondary : .clear),
                                  lineWidth: isSelected ? 3 : 2)
            }
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityDescription)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var accessibilityDescription: String {
        var parts = [asset.originalFileName]
        if asset.type == .video { parts.append(String(localized: "Video")) }
        else if asset.isLivePhoto { parts.append(String(localized: "Live Photo")) }
        if state.isChecked { parts.append(String(localized: "Culled")) }
        if state.isFavorite { parts.append(String(localized: "Favorite")) }
        if state.isInDestinationAlbum { parts.append(String(localized: "In destination album")) }
        return parts.joined(separator: ", ")
    }
}
