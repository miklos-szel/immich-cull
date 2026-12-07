import SwiftUI

/// A grid overview of what's left in the deck. Clicking a photo jumps the deck
/// to it (preceding photos move to the end — nothing is skipped for good).
struct CullOverviewMacView: View {
    let session: CullSession
    let onClose: () -> Void

    @Environment(SettingsStore.self) private var settings
    @State private var orderedAssets: [ImmichAsset] = []

    private func refreshOrder() {
        orderedAssets = session.queue.sorted {
            (session.loadOrder[$0.id] ?? .max, $0.id) < (session.loadOrder[$1.id] ?? .max, $1.id)
        }
    }

    var body: some View {
        let client = settings.client
        VStack(spacing: 0) {
            HStack {
                Text("^[\(session.queue.count) item](inflect: true) remaining").font(.headline)
                Spacer()
                Button("Close", action: onClose).keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: settings.thumbnailSize), spacing: 6)], spacing: 6) {
                    ForEach(orderedAssets) { asset in
                        Button {
                            session.jump(toID: asset.id)
                            onClose()
                        } label: {
                            GridCellView(
                                asset: asset,
                                client: client,
                                apiKey: settings.apiKey,
                                state: session.state(for: asset),
                                isSelected: asset.id == session.current?.id,
                                isCursor: false,
                                showSelectionIndicator: false)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
            }
        }
        .onAppear(perform: refreshOrder)
        .onChange(of: session.queue.count) { _, _ in refreshOrder() }
    }
}
