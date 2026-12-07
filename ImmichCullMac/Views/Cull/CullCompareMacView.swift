import SwiftUI

/// 2-up side-by-side compare inside the culling deck (`C` to toggle).
/// Shows the current card alongside the next queued photo (or the previous
/// reviewed photo at the end of the queue), with synchronized 2.5× full-res
/// zoom & drag-pan so eye focus and sharpness can be compared directly.
struct CullCompareMacView: View {
    let left: ImmichAsset
    let right: ImmichAsset
    let rightIsNext: Bool
    let session: CullSession
    let client: ImmichClient
    let apiKey: String
    @Binding var isZoomed: Bool
    @Binding var panOffset: CGSize
    @Binding var dragDelta: CGSize
    let onPickLeft: () -> Void
    let onPickRight: () -> Void
    let onToggleZoom: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let paneSize = CGSize(width: max(1, (geo.size.width - 1) / 2), height: geo.size.height)
                HStack(spacing: 1) {
                    pane(for: left, tag: "1", label: String(localized: "Current"), paneSize: paneSize)
                    Divider()
                    pane(for: right, tag: "2",
                         label: rightIsNext ? String(localized: "Next") : String(localized: "Previous"),
                         paneSize: paneSize)
                }
            }
            HStack(spacing: 12) {
                Label("Compare Mode", systemImage: "rectangle.split.2x1")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                if rightIsNext {
                    Button("Keep 1, Trash 2 (1)", action: onPickLeft)
                        .controlSize(.small)
                    Button("Keep 2, Trash 1 (2)", action: onPickRight)
                        .controlSize(.small)
                }
                Spacer()
                Text(isZoomed ? "Synced 2.5× zoom · Drag to pan · Z reset" : "Z or double-click for synced 2.5× zoom · C exit")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Exit Compare", action: onClose)
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.bar)
        }
    }

    private func pane(for asset: ImmichAsset, tag: String, label: String, paneSize: CGSize) -> some View {
        let state = session.state(for: asset)
        return ZStack {
            Color(nsColor: .windowBackgroundColor)
            RemoteImageMacView(
                url: isZoomed ? client.originalURL(assetID: asset.id) : client.thumbnailURL(assetID: asset.id),
                apiKey: apiKey,
                contentMode: .fit,
                placeholderURL: isZoomed ? client.thumbnailURL(assetID: asset.id)
                                         : client.thumbnailURL(assetID: asset.id, size: "thumbnail"),
                fallbackURL: client.originalURL(assetID: asset.id)
            )
            .id("\(asset.id)|\(isZoomed)")
            .scaleEffect(isZoomed ? 2.5 : 1)
            .offset(clampedOffset(in: paneSize))
            .padding(12)
            .clipped()
            .contentShape(.rect)
            .gesture(panGesture(in: paneSize), including: isZoomed ? .all : .none)
            .onTapGesture(count: 2) { onToggleZoom() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            HStack(spacing: 6) {
                Text(tag)
                    .font(.caption.bold().monospacedDigit())
                    .frame(minWidth: 20, minHeight: 20)
                    .background(.thinMaterial, in: .circle)
                Text(label)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.thinMaterial, in: .capsule)
                if !state.isEmpty {
                    AssetStateBadgesView(state: state, compact: true)
                }
            }
            .padding(12)
        }
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 1) {
                Text(asset.originalFileName)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let time = asset.formattedCameraTime {
                    Text(time)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.thinMaterial, in: .rect(cornerRadius: 6))
            .padding(12)
        }
    }

    private func panGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in dragDelta = value.translation }
            .onEnded { value in
                panOffset = clampedOffset(
                    raw: CGSize(width: panOffset.width + value.translation.width,
                                height: panOffset.height + value.translation.height),
                    in: size
                )
                dragDelta = .zero
            }
    }

    private func clampedOffset(in size: CGSize) -> CGSize {
        clampedOffset(
            raw: CGSize(width: panOffset.width + dragDelta.width,
                        height: panOffset.height + dragDelta.height),
            in: size
        )
    }

    private func clampedOffset(raw: CGSize, in size: CGSize) -> CGSize {
        guard isZoomed else { return .zero }
        let maxX = size.width * 0.75
        let maxY = size.height * 0.75
        return CGSize(width: min(max(raw.width, -maxX), maxX),
                      height: min(max(raw.height, -maxY), maxY))
    }
}
