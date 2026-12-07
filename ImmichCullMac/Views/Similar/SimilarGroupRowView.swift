import SwiftUI

/// A group in the sidebar list: a thumbnail, how many photos, how many are
/// currently marked for the trash.
struct SimilarGroupRowView: View {
    let group: SimilarGroup
    let trashCount: Int
    /// Same size, same albums: eligible for the bulk cleanup.
    var isExact = false
    let client: ImmichClient
    let apiKey: String

    var body: some View {
        HStack(spacing: 10) {
            RemoteImageMacView(url: client.thumbnailURL(assetID: thumbnailID, size: "thumbnail"),
                               apiKey: apiKey, contentMode: .fill, showSpinner: false)
                .frame(width: 44, height: 44)
                .clipShape(.rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text("\(group.assets.count) photos")
                        .font(.body)
                    if isExact {
                        Text("Exact")
                            .font(.caption2.bold())
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.tint.opacity(0.15), in: .capsule)
                            .foregroundStyle(.tint)
                            .help("Same file size and same albums")
                    }
                }
                if let date = group.takenAt {
                    Text(date.formatted(Self.dateStyle))
                        .font(.caption)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if trashCount > 0 {
                Label("\(trashCount)", systemImage: "trash")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.red)
                    .labelStyle(.titleAndIcon)
            }
        }
        .padding(.vertical, 2)
    }

    /// Wall-clock capture time (see `SimilarCandidateCardView`), kept short
    /// enough for one line in the narrow list.
    private static let dateStyle = Date.FormatStyle(timeZone: TimeZone(identifier: "UTC") ?? .current)
        .month(.abbreviated).day().hour().minute()

    private var thumbnailID: String {
        group.assets.first { group.suggestedKeepIDs.contains($0.id) }?.id ?? group.assets[0].id
    }
}
