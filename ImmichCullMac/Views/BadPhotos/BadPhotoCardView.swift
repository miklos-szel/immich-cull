import SwiftUI

/// One square tile in the Bad Photos review grid: thumbnail, colour-coded
/// issue badges, selection ring, and hover tooltip with exact metrics.
struct BadPhotoCardView: View, Equatable {
    let candidate: BadPhotoCandidate
    let client: ImmichClient?
    let apiKey: String
    let isSelected: Bool
    let isCursor: Bool

    nonisolated static func == (lhs: BadPhotoCardView, rhs: BadPhotoCardView) -> Bool {
        lhs.candidate == rhs.candidate
            && lhs.client?.serverURL == rhs.client?.serverURL
            && lhs.apiKey == rhs.apiKey
            && lhs.isSelected == rhs.isSelected
            && lhs.isCursor == rhs.isCursor
    }

    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .quaternarySystemFill))
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let client {
                    RemoteImageMacView(
                        url: client.thumbnailURL(assetID: candidate.asset.id, size: "thumbnail"),
                        apiKey: apiKey,
                        contentMode: .fill,
                        fallbackURL: client.originalURL(assetID: candidate.asset.id),
                        showSpinner: false,
                        releaseOnDisappear: true
                    )
                }
            }
            .clipShape(.rect(cornerRadius: 8))
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(candidate.issues.prefix(2)) { issue in
                        HStack(spacing: 3) {
                            Image(systemName: issue.systemImage)
                                .font(.caption2)
                            Text(issue.label)
                                .font(.caption2.bold())
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(badgeColor(for: issue).opacity(0.9), in: .capsule)
                        .foregroundStyle(.white)
                    }
                    if candidate.issues.count > 2 {
                        Text("+\(candidate.issues.count - 2)")
                            .font(.caption2.bold())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.black.opacity(0.65), in: .capsule)
                            .foregroundStyle(.white)
                    }
                }
                .padding(5)
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.body)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, isSelected ? Color.accentColor : Color.black.opacity(0.35))
                    .padding(5)
            }
            .overlay(alignment: .bottomLeading) {
                if let detail = compactMetricText {
                    Text(detail)
                        .font(.caption2.monospacedDigit())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.6), in: .rect(cornerRadius: 4))
                        .foregroundStyle(.white)
                        .padding(5)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(isSelected ? Color.accentColor : (isCursor ? Color.secondary : .clear),
                                  lineWidth: isSelected ? 3 : 2)
            }
            .contentShape(.rect)
            .help(tooltipSummary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityDescription)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func badgeColor(for issue: BadPhotoIssue) -> Color {
        switch issue {
        case .mediaError: .red
        case .blurry: .orange
        case .lowResolution: .purple
        case .lowQuality: .indigo
        case .exposure: .brown
        }
    }

    private var compactMetricText: String? {
        let m = candidate.metrics
        if candidate.issues.contains(.lowResolution), let w = m.pixelWidth, let h = m.pixelHeight {
            return "\(w)×\(h)"
        }
        if candidate.issues.contains(.blurry), let s = m.peakSharpness {
            return String(format: "Sharpness %.0f", s)
        }
        if candidate.issues.contains(.exposure) {
            if m.isUnderexposed { return String(localized: "Dark") }
            if m.isOverexposed { return String(localized: "Blown") }
            return String(localized: "Flat")
        }
        if candidate.issues.contains(.lowQuality), let a = m.aestheticsScore {
            return String(format: "Quality %.2f", a)
        }
        return nil
    }

    private var tooltipSummary: String {
        var parts = [candidate.asset.originalFileName]
        parts.append(candidate.issues.map(\.label).joined(separator: ", "))
        let m = candidate.metrics
        if let s = m.peakSharpness { parts.append(String(format: "Sharpness: %.0f", s)) }
        if let w = m.pixelWidth, let h = m.pixelHeight { parts.append("\(w)×\(h)") }
        if let a = m.aestheticsScore { parts.append(String(format: "Quality: %.2f", a)) }
        return parts.joined(separator: " · ")
    }

    private var accessibilityDescription: String {
        let reasons = candidate.issues.map(\.label).joined(separator: ", ")
        return "\(candidate.asset.originalFileName), \(reasons)"
    }
}
