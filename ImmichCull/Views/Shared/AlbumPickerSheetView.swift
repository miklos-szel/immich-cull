import SwiftUI

/// Searchable album picker sheet for iOS, showing recently used albums first
/// when search is empty, followed by all albums in the user's chosen sort order.
struct AlbumPickerSheetView: View {
    let title: String
    let albums: [ImmichAlbum]
    let recentAlbumIDs: [String]
    let onSelect: (ImmichAlbum) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var recentAlbums: [ImmichAlbum] {
        guard trimmedQuery.isEmpty else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: albums.map { ($0.id, $0) })
        return recentAlbumIDs.compactMap { byID[$0] }
    }

    private var filteredAlbums: [ImmichAlbum] {
        guard !trimmedQuery.isEmpty else { return albums }
        return albums.filter { $0.displayName.localizedCaseInsensitiveContains(trimmedQuery) }
    }

    var body: some View {
        NavigationStack {
            List {
                if !recentAlbums.isEmpty {
                    Section("Recent") {
                        ForEach(recentAlbums) { album in
                            albumRow(album, systemImage: "clock")
                        }
                    }
                }
                Section(recentAlbums.isEmpty ? "" : "All Albums") {
                    ForEach(filteredAlbums) { album in
                        albumRow(album, systemImage: "rectangle.stack")
                    }
                }
            }
            .overlay {
                if filteredAlbums.isEmpty {
                    ContentUnavailableView(
                        albums.isEmpty ? "No Albums" : "No Matching Albums",
                        systemImage: "rectangle.stack",
                        description: Text(albums.isEmpty
                                          ? "No albums exist on this server."
                                          : "No albums match “\(trimmedQuery)”.")
                    )
                }
            }
            .searchable(text: $query, prompt: "Search albums")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: dismiss.callAsFunction)
                }
            }
        }
    }

    private func albumRow(_ album: ImmichAlbum, systemImage: String) -> some View {
        Button {
            dismiss()
            onSelect(album)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(album.displayName)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("^[\(album.assetCount) item](inflect: true)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
    }
}
