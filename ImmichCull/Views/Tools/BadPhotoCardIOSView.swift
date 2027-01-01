import SwiftUI

/// Selectable thumbnail card for the iOS Bad Photos grid, displaying issue badges.
struct BadPhotoCardIOSView: View {
    let candidate: BadPhotoCandidate
    let isSelected: Bool
    let client: ImmichClient
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            thumbnail
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("gridCell")
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var thumbnail: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                RemoteImageView(
                    url: client.thumbnailURL(assetID: candidate.id, size: "thumbnail"),
                    apiKey: client.apiKey,
                    contentMode: .fill
                )
            }
            .clipShape(.rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.accentColor, lineWidth: isSelected ? 3 : 0)
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, isSelected ? Color.accentColor : .black.opacity(0.35))
                    .shadow(radius: 2)
                    .padding(6)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 3) {
                    ForEach(candidate.issues.prefix(2)) { issue in
                        Image(systemName: issue.systemImage)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(badgeColor(for: issue).opacity(0.9), in: .circle)
                    }
                }
                .padding(5)
                .accessibilityHidden(true)
            }
    }

    private var accessibilityText: String {
        let issues = candidate.issues.map(\.label).joined(separator: ", ")
        return "\(candidate.asset.originalFileName), \(issues)"
    }

    private func badgeColor(for issue: BadPhotoIssue) -> Color {
        switch issue {
        case .mediaError: .red
        case .blurry: .orange
        case .exposure: .yellow
        case .lowResolution: .purple
        case .lowQuality: .pink
        }
    }
}
