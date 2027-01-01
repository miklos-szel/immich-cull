import SwiftUI

/// Candidate card in the iOS Similar Photos / Duplicates compare view.
/// Kept and marked photos stay at full clarity (no dimming) — state is shown
/// via border color and a bottom-center badge.
struct SimilarCandidateCardIOSView: View {
    let asset: ImmichAsset
    let isKept: Bool
    let isSuggested: Bool
    let albumNames: [String]?
    let client: ImmichClient
    let width: CGFloat
    let onToggle: () -> Void

    private var statusColor: Color { isKept ? .green : .red }

    var body: some View {
        Button(action: onToggle) {
            VStack(alignment: .leading, spacing: 8) {
                RemoteImageView(
                    url: client.thumbnailURL(assetID: asset.id, size: "preview"),
                    apiKey: client.apiKey,
                    contentMode: .fit
                )
                .frame(width: width, height: width * 1.15)
                .background(.background)
                .clipShape(.rect(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(statusColor, lineWidth: isKept ? 3 : 3.5)
                }
                .overlay(alignment: .topLeading) {
                    if isSuggested {
                        Label("Best", systemImage: "star.fill")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.yellow, in: .capsule)
                            .foregroundStyle(.black)
                            .padding(8)
                    }
                }
                .overlay(alignment: .bottom) {
                    Label(isKept ? "Keep" : "Trash",
                          systemImage: isKept ? "checkmark.circle.fill" : "trash.fill")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(statusColor, in: .capsule)
                        .foregroundStyle(.white)
                        .padding(.bottom, 8)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(asset.originalFileName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(metadataLine)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let albumNames {
                        Text(albumNames.isEmpty ? String(localized: "No album") : albumNames.joined(separator: ", "))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("Checking albums…")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(width: width, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(asset.originalFileName), \(isKept ? "keep" : "trash")")
    }

    private var metadataLine: String {
        var parts: [String] = []
        if let w = asset.exifInfo?.exifImageWidth, let h = asset.exifInfo?.exifImageHeight {
            parts.append("\(w)×\(h)")
        }
        if let bytes = asset.exifInfo?.fileSizeInByte {
            parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        }
        return parts.isEmpty ? String(localized: "Unknown size") : parts.joined(separator: " · ")
    }
}
