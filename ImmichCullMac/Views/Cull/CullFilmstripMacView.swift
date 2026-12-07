import SwiftUI

/// Compact horizontal filmstrip tucked above the deck footer (`F` to toggle).
/// Shows up to 8 recently reviewed non-deleted photos on the left, the current
/// shot highlighted in the middle, and up to 25 upcoming queue items on the
/// right — letting the user see burst context at a glance and click to jump.
struct CullFilmstripMacView: View {
    let session: CullSession
    let client: ImmichClient
    let apiKey: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var recent: [ImmichAsset] { session.recentReviewedAssets }
    private var upcoming: [ImmichAsset] { Array(session.queue.prefix(26)) }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(recent) { asset in
                        thumb(for: asset, isCurrent: false, isReviewed: true)
                            .id("recent-\(asset.id)")
                    }
                    if !recent.isEmpty && !upcoming.isEmpty {
                        Divider()
                            .frame(height: 36)
                            .padding(.horizontal, 2)
                    }
                    ForEach(upcoming) { asset in
                        let isCurrent = asset.id == session.current?.id
                        thumb(for: asset, isCurrent: isCurrent, isReviewed: false)
                            .id(asset.id)
                            .onTapGesture {
                                if !isCurrent {
                                    session.jump(to: asset)
                                }
                            }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .frame(height: 60)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
            .onChange(of: session.current?.id) { _, id in
                guard let id else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                    reader.scrollTo(id, anchor: .center)
                }
            }
            .onAppear {
                if let id = session.current?.id {
                    reader.scrollTo(id, anchor: .center)
                }
            }
        }
    }

    private func thumb(for asset: ImmichAsset, isCurrent: Bool, isReviewed: Bool) -> some View {
        let state = session.state(for: asset)
        return Rectangle()
            .fill(Color(nsColor: .quaternarySystemFill))
            .frame(width: 48, height: 48)
            .overlay {
                RemoteImageMacView(
                    url: client.thumbnailURL(assetID: asset.id, size: "thumbnail"),
                    apiKey: apiKey,
                    contentMode: .fill,
                    showSpinner: false,
                    releaseOnDisappear: true
                )
            }
            .clipShape(.rect(cornerRadius: 5))
            .opacity(isReviewed ? 0.55 : 1)
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 2) {
                    if state.isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.pink)
                    }
                    if state.isInDestinationAlbum {
                        Image(systemName: "rectangle.stack.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.blue)
                    }
                    if asset.type == .video {
                        Image(systemName: "play.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.white)
                    }
                }
                .padding(3)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(isCurrent ? Color.accentColor : Color.clear, lineWidth: 2.5)
            }
            .accessibilityLabel(asset.originalFileName)
    }
}
