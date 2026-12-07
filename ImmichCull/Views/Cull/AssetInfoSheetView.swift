import SwiftUI

/// Inspects metadata, EXIF, and album memberships for the current photo/video.
struct AssetInfoSheetView: View {
    let asset: ImmichAsset
    let client: ImmichClient

    @Environment(\.dismiss) private var dismiss
    @State private var albums: [ImmichAlbum]?

    var body: some View {
        NavigationStack {
            List {
                Section("File") {
                    LabeledContent("Name", value: asset.originalFileName)
                    if let date = asset.formattedCameraDateTime {
                        LabeledContent("Taken", value: date)
                    }
                    if let dimensions = asset.exifInfo?.dimensionsText {
                        LabeledContent("Dimensions", value: dimensions)
                    }
                    if let size = asset.exifInfo?.fileSizeInByte {
                        LabeledContent("Size", value: size.formatted(.byteCount(style: .file)))
                    }
                    if let mime = asset.originalMimeType {
                        LabeledContent("Format", value: mime)
                    }
                }

                if let exif = asset.exifInfo,
                   exif.cameraSummary != nil || exif.lensModel != nil || exif.exposureSummary != nil || exif.locationSummary != nil {
                    Section("Camera & Location") {
                        if let camera = exif.cameraSummary {
                            LabeledContent("Camera", value: camera)
                        }
                        if let lens = exif.lensModel, !lens.isEmpty {
                            LabeledContent("Lens", value: lens)
                        }
                        if let exposure = exif.exposureSummary {
                            LabeledContent("Exposure", value: exposure)
                        }
                        if let location = exif.locationSummary {
                            LabeledContent("Location", value: location)
                        }
                    }
                }

                Section("Albums") {
                    if let albums {
                        if albums.isEmpty {
                            Text("Not in any album")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(albums) { album in
                                Label(album.displayName, systemImage: "rectangle.stack")
                            }
                        }
                    } else {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Loading albums…")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: dismiss.callAsFunction)
                }
            }
            .task(id: asset.id) {
                albums = (try? await client.albums(containing: asset.id))?.alphabetized ?? []
            }
        }
    }
}
