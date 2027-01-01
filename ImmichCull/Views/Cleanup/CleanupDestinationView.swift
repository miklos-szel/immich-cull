import SwiftUI

/// Resolves a tool route to its modern screen, reusing the retained `ToolSessions`.
struct CleanupDestinationView: View {
    @Environment(SettingsStore.self) private var settings

    let route: CleanupRoute
    let toolSessions: ToolSessions
    let albums: [ImmichAlbum]
    let onTrashed: (Int) -> Void

    var body: some View {
        if let client = settings.client {
            switch route {
            case .similarPhotos:
                SimilarPhotosView(
                    mode: .similarShots,
                    session: toolSessions.session(for: .similarShots, client: client, initialOrder: settings.order),
                    albums: albums,
                    onTrashed: onTrashed
                )
            case .duplicates:
                SimilarPhotosView(
                    mode: .duplicates,
                    session: toolSessions.session(for: .duplicates, client: client, initialOrder: settings.order),
                    albums: albums,
                    onTrashed: onTrashed
                )
            case .badPhotos:
                BadPhotosView(
                    session: toolSessions.badPhotosSession(client: client, initialOrder: settings.order),
                    albums: albums,
                    onTrashed: onTrashed
                )
            case .bills:
                BillsView(
                    session: toolSessions.billsSession(client: client, initialOrder: settings.order),
                    albums: albums,
                    onTrashed: onTrashed
                )
            }
        } else {
            ContentUnavailableView("Not connected", systemImage: "wifi.exclamationmark")
        }
    }
}
