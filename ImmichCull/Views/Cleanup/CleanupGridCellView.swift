import SwiftUI

/// One selectable thumbnail in a cleanup grid; selected means "will be trashed".
struct CleanupGridCellView: View {
    let asset: ImmichAsset
    let isSelected: Bool
    let caption: String?
    /// Defaults to empty so the cleanup grids, which have no session to ask,
    /// need no changes.
    var state: AssetCullState = .init()
    var selectionTint: Color = .red
    let client: ImmichClient
    /// Left empty by grids that use `dragSelection`: that modifier claims the
    /// touch for its paint gesture and handles the tap itself, so wiring the
    /// button up too would toggle twice for one tap and cancel itself out.
    var toggle: () -> Void = {}

    var body: some View {
        Button(action: toggle) {
            VStack(spacing: 2) {
                thumbnail
                if let caption {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        // Lets UI tests find cells without depending on the container type.
        .accessibilityIdentifier("gridCell")
        .accessibilityLabel(accessibilityDescription)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var accessibilityDescription: String {
        var parts = [asset.originalFileName]
        if asset.type == .video { parts.append(String(localized: "Video")) }
        else if asset.isLivePhoto { parts.append(String(localized: "Live Photo")) }
        if state.isChecked { parts.append(String(localized: "Culled")) }
        if state.isFavorite { parts.append(String(localized: "Favorite")) }
        if state.isInDestinationAlbum { parts.append(String(localized: "In destination album")) }
        if let caption { parts.append(caption) }
        return parts.joined(separator: ", ")
    }

    private var thumbnail: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                RemoteImageView(
                    url: client.thumbnailURL(assetID: asset.id, size: "thumbnail"),
                    apiKey: client.apiKey,
                    contentMode: .fill
                )
            }
            .clipShape(.rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(selectionTint, lineWidth: isSelected ? 3 : 0)
            }
            // Leading, because the selection indicator owns the trailing corner.
            .overlay(alignment: .topLeading) {
                AssetStateBadgesView(state: state, compact: true)
                    .padding(4)
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, isSelected ? selectionTint : .black.opacity(0.35))
                    .shadow(radius: 2)
                    .padding(6)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .bottomLeading) {
                MediaKindBadgeView(asset: asset, compact: true)
            }
    }
}
