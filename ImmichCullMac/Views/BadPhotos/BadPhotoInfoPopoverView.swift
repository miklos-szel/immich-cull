import SwiftUI

/// Popover shown by pressing `I` or clicking Info in the Bad Photos deck,
/// displaying flagged issues, quality metrics, EXIF details, and albums.
struct BadPhotoInfoPopoverView: View {
    let candidate: BadPhotoCandidate
    let client: ImmichClient

    @State private var albums: [ImmichAlbum]?

    var body: some View {
        let m = candidate.metrics
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Flagged Issues")
                    .font(.headline)

                VStack(alignment: .leading, spacing: 6) {
                    ForEach(candidate.issues) { issue in
                        Label(issue.label, systemImage: issue.systemImage)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(issue.badgeColor)
                    }
                }

                Divider()

                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                    metricRow(String(localized: "File"), candidate.asset.originalFileName)
                    if let date = candidate.asset.formattedCameraDateTime {
                        metricRow(String(localized: "Taken"), date)
                    }
                    if let w = m.pixelWidth, let h = m.pixelHeight {
                        let mp = String(format: "%.1f MP", Double(w * h) / 1_000_000)
                        metricRow(String(localized: "Size"), "\(w) × \(h) (\(mp))")
                    }
                    if let bytes = candidate.asset.exifInfo?.fileSizeInByte {
                        metricRow(String(localized: "File Size"), bytes.formatted(.byteCount(style: .file)))
                    }
                    if let sharp = m.peakSharpness {
                        metricRow(String(localized: "Sharpness"), String(format: "%.0f (peak)", sharp))
                    }
                    if let aesthetics = m.aestheticsScore {
                        metricRow(String(localized: "Quality"), String(format: "%.2f", aesthetics))
                    }
                    if m.isUtility == true {
                        metricRow(String(localized: "Type"), String(localized: "Utility / non-keeper"))
                    }
                    if let dark = m.darkFraction, let bright = m.brightFraction {
                        metricRow(String(localized: "Exposure"), String(format: "%.0f%% dark · %.0f%% bright", dark * 100, bright * 100))
                    }
                }
                .font(.callout)

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Text("Albums")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    if let albums {
                        if albums.isEmpty {
                            Text("Not in any album")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(albums) { album in
                                Label(album.displayName, systemImage: "rectangle.stack")
                                    .font(.callout)
                                    .lineLimit(1)
                            }
                        }
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .padding(16)
        }
        .frame(width: 280)
        .frame(maxHeight: 420)
        .task(id: candidate.asset.id) {
            albums = nil
            albums = (try? await client.albums(containing: candidate.asset.id))?.alphabetized ?? []
        }
    }

    private func metricRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            Text(value)
                .textSelection(.enabled)
                .lineLimit(2)
        }
    }
}
