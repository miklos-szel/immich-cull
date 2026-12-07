import SwiftUI

struct AlbumSettingsView: View {
    @Environment(SettingsStore.self) private var settings
    @State private var albums: [ImmichAlbum] = []

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Picker("Album", selection: $settings.destinationAlbumID) {
                    Text("None").tag("")
                    if !settings.destinationAlbumID.isEmpty,
                       !albums.contains(where: { $0.id == settings.destinationAlbumID }) {
                        Text(settings.destinationAlbumName.isEmpty ? settings.destinationAlbumID : settings.destinationAlbumName)
                            .tag(settings.destinationAlbumID)
                    }
                    ForEach(albums) { album in
                        Text(album.displayName).tag(album.id)
                    }
                }
                .onChange(of: settings.destinationAlbumID) { _, id in
                    if let match = albums.first(where: { $0.id == id }) {
                        settings.destinationAlbumName = match.displayName
                    } else if id.isEmpty {
                        settings.destinationAlbumName = ""
                    }
                }
            } header: {
                Text("Destination album")
            } footer: {
                Text("The “Add to Album” action files photos and videos into this album.")
            }
        }
        .formStyle(.grouped)
        .task { await loadAlbums() }
    }

    private func loadAlbums() async {
        guard let client = settings.client else { return }
        albums = ((try? await client.albums()) ?? []).alphabetized
    }
}
