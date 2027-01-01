import SwiftUI

struct AlbumSettingsView: View {
    @Environment(SettingsStore.self) private var settings
    @State private var albums: [ImmichAlbum] = []

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                albumPicker(
                    title: "Album",
                    albumID: $settings.destinationAlbumID,
                    albumName: $settings.destinationAlbumName
                )
            } header: {
                Text("Destination album")
            } footer: {
                Text("The “Add to Album” action files photos and videos into this album.")
            }

            Section {
                albumPicker(
                    title: "Screenshots album",
                    albumID: $settings.screenshotsAlbumID,
                    albumName: $settings.screenshotsAlbumName
                )
                albumPicker(
                    title: "Invoices album",
                    albumID: $settings.invoicesAlbumID,
                    albumName: $settings.invoicesAlbumName
                )
            } header: {
                Text("Tool albums")
            } footer: {
                Text("Moving screenshots or bills & invoices files them into these albums with one click.")
            }
        }
        .formStyle(.grouped)
        .task { await loadAlbums() }
    }

    private var sortedAlbums: [ImmichAlbum] {
        albums.sorted(by: settings.albumSortOrder)
    }

    private func albumPicker(title: LocalizedStringKey,
                             albumID: Binding<String>,
                             albumName: Binding<String>) -> some View {
        Picker(title, selection: albumID) {
            Text("None").tag("")
            if !albumID.wrappedValue.isEmpty,
               !sortedAlbums.contains(where: { $0.id == albumID.wrappedValue }) {
                Text(albumName.wrappedValue.isEmpty ? albumID.wrappedValue : albumName.wrappedValue)
                    .tag(albumID.wrappedValue)
            }
            ForEach(sortedAlbums) { album in
                Text(album.displayName).tag(album.id)
            }
        }
        .onChange(of: albumID.wrappedValue) { _, id in
            if let match = albums.first(where: { $0.id == id }) {
                albumName.wrappedValue = match.displayName
            } else if id.isEmpty {
                albumName.wrappedValue = ""
            }
        }
    }

    private func loadAlbums() async {
        guard let client = settings.client else { return }
        albums = (try? await client.albums()) ?? []
    }
}
