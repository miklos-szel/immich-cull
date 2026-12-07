import SwiftUI

/// Compact EXIF, file metadata, and album-membership inspector for macOS (`I`).
struct AssetInfoMacView: View {
    let asset: ImmichAsset
    let client: ImmichClient

    @State private var albums: [ImmichAlbum]?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Photo Info")
                .font(.headline)

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                row("File", asset.originalFileName)
                if let date = asset.formattedCameraDateTime {
                    row("Taken", date)
                }
                if let dimensions = asset.exifInfo?.dimensionsText {
                    row("Dimensions", dimensions)
                }
                if let size = asset.exifInfo?.fileSizeInByte {
                    row("Size", size.formatted(.byteCount(style: .file)))
                }
                if let mime = asset.originalMimeType {
                    row("Format", mime)
                }
                if let camera = asset.exifInfo?.cameraSummary {
                    row("Camera", camera)
                }
                if let lens = asset.exifInfo?.lensModel, !lens.isEmpty {
                    row("Lens", lens)
                }
                if let exposure = asset.exifInfo?.exposureSummary {
                    row("Exposure", exposure)
                }
                if let location = asset.exifInfo?.locationSummary {
                    row("Location", location)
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
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Loading albums…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 300)
        .task(id: asset.id) {
            albums = nil
            albums = (try? await client.albums(containing: asset.id))?.alphabetized ?? []
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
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
