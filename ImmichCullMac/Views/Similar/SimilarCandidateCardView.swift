import SwiftUI

/// One photo in a compare view: large preview, keep/trash state, and whether
/// it's the suggested keeper. Clicking toggles it (handled by the parent).
struct SimilarCandidateCardView: View {
    let asset: ImmichAsset
    let number: Int
    let isKept: Bool
    let isSuggested: Bool
    let isFocused: Bool
    /// Names of the albums it's in; nil while unknown.
    let albums: [String]?
    /// Height of the image area; scales with the picker's size slider.
    let imageHeight: CGFloat
    let client: ImmichClient
    let apiKey: String

    @Environment(SettingsStore.self) private var settings
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RemoteImageMacView(url: client.thumbnailURL(assetID: asset.id),
                               apiKey: apiKey,
                               contentMode: .fit,
                               placeholderURL: client.thumbnailURL(assetID: asset.id, size: "thumbnail"),
                               fallbackURL: client.originalURL(assetID: asset.id))
                .frame(maxWidth: .infinity)
                .frame(height: imageHeight)
                .overlay(alignment: .bottom) {
                    if !isKept {
                        Image(systemName: "trash.circle.fill")
                            .font(.system(size: 28))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .red)
                            .shadow(radius: 4)
                            .padding(.bottom, 8)
                    }
                }
                .overlay(alignment: .topLeading) {
                    Text("\(number)")
                        .font(.caption.bold().monospacedDigit())
                        .frame(minWidth: 20, minHeight: 20)
                        .background(.thinMaterial, in: .circle)
                        .padding(6)
                }
                .overlay(alignment: .topTrailing) {
                    if isSuggested {
                        Label("Suggested", systemImage: "sparkles")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(.thinMaterial, in: .capsule)
                            .padding(6)
                    }
                }

            HStack(spacing: 6) {
                Label(isKept ? "Keep" : "Trash",
                      systemImage: isKept ? "checkmark.circle.fill" : "trash.fill")
                    .font(.callout.bold())
                    .foregroundStyle(isKept ? .green : .red)
                Spacer()
                if let dims = asset.exifInfo?.dimensionsText {
                    Text(dims)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let size = asset.exifInfo?.fileSizeInByte {
                    Text(size.formatted(.byteCount(style: .file)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let time = asset.formattedCameraTime {
                    Text(time)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Text(asset.originalFileName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            albumLine
        }
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(borderColor, lineWidth: (!isKept || isFocused) ? 3 : 1.5)
        }
        .overlay {
            if isFocused && !isKept {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.accentColor.opacity(0.75), lineWidth: 2)
                    .padding(-3)
            }
        }
        .contentShape(.rect)
        .contextMenu {
            if let webURL = settings.serverURL?.appending(path: "photos/\(asset.id)") {
                Button("Open in Immich Web", systemImage: "safari") {
                    openURL(webURL)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
        .accessibilityAddTraits(.isButton)
    }

    private var borderColor: Color {
        if !isKept { return .red }
        return isFocused ? .accentColor : .green.opacity(0.5)
    }

    private var accessibilitySummary: String {
        var parts = [
            String(localized: "Photo \(number)"),
            asset.originalFileName,
            isKept ? String(localized: "keep") : String(localized: "trash"),
        ]
        if isSuggested { parts.append(String(localized: "suggested keeper")) }
        if let dims = asset.exifInfo?.dimensionsText { parts.append(dims) }
        if let size = asset.exifInfo?.fileSizeInByte { parts.append(size.formatted(.byteCount(style: .file))) }
        if let time = asset.formattedCameraTime { parts.append(time) }
        if let albums {
            parts.append(albums.isEmpty ? String(localized: "not in any album") : albums.joined(separator: ", "))
        }
        return parts.joined(separator: ", ")
    }

    /// Which albums hold this copy — what usually decides which duplicate to
    /// keep. Left blank (not "no album") until the lookup answers. Reserves 2
    /// lines so cards in a row share a uniform height.
    @ViewBuilder
    private var albumLine: some View {
        if let albums {
            Label {
                Text(albums.isEmpty ? String(localized: "Not in any album") : albums.joined(separator: ", "))
                    .lineLimit(2, reservesSpace: true)
            } icon: {
                Image(systemName: albums.isEmpty ? "rectangle.stack.badge.minus" : "rectangle.stack")
            }
            .font(.caption)
            .foregroundStyle(albums.isEmpty ? .tertiary : .secondary)
            .help(albums.isEmpty ? "" : albums.joined(separator: "\n"))
        } else {
            Label {
                Text("Albums…\n ")
                    .lineLimit(2, reservesSpace: true)
            } icon: {
                Image(systemName: "rectangle.stack")
            }
            .font(.caption)
            .foregroundStyle(.tertiary)
            .redacted(reason: .placeholder)
        }
    }
}
