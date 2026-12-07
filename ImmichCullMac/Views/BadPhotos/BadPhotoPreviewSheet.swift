import SwiftUI

/// Large inspection sheet for reviewing flagged photos in Bad Photos one by one
/// with exact quality metrics, album membership, and keyboard actions (`←`/`→`,
/// `K` keep/reviewed, configured Trash key, `Z` zoom, `Esc` done).
struct BadPhotoPreviewSheet: View {
    let candidates: [BadPhotoCandidate]
    @Binding var currentID: String?
    let client: ImmichClient
    let apiKey: String
    let onKeep: (ImmichAsset) -> Void
    let onMarkTrash: (ImmichAsset) -> Void

    @Environment(SettingsStore.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var isZoomed = false
    @State private var albums: [ImmichAlbum]?

    private var currentIndex: Int? {
        guard let currentID else { return candidates.isEmpty ? nil : 0 }
        return candidates.firstIndex { $0.id == currentID } ?? (candidates.isEmpty ? nil : 0)
    }

    private var current: BadPhotoCandidate? {
        guard let idx = currentIndex, candidates.indices.contains(idx) else { return nil }
        return candidates[idx]
    }

    var body: some View {
        VStack(spacing: 0) {
            if let candidate = current, let idx = currentIndex {
                HStack(spacing: 0) {
                    ZStack {
                        Color(nsColor: .windowBackgroundColor)
                        RemoteImageMacView(
                            url: isZoomed ? client.originalURL(assetID: candidate.asset.id)
                                          : client.thumbnailURL(assetID: candidate.asset.id),
                            apiKey: apiKey,
                            contentMode: .fit,
                            placeholderURL: client.thumbnailURL(assetID: candidate.asset.id, size: "thumbnail"),
                            fallbackURL: client.originalURL(assetID: candidate.asset.id)
                        )
                        .id("\(candidate.asset.id)|\(isZoomed)")
                        .scaleEffect(isZoomed ? 2.5 : 1)
                        .padding(16)
                        .clipped()
                        .onTapGesture(count: 2) { isZoomed.toggle() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    Divider()

                    inspectorPanel(for: candidate, index: idx)
                        .frame(width: 260)
                }

                Divider()
                footerBar(for: candidate, index: idx)
            } else {
                ContentUnavailableView("No more flagged photos", systemImage: "checkmark.circle",
                                       description: Text("You've reviewed every item in this list."))
                HStack {
                    Spacer()
                    Button("Done", action: dismiss.callAsFunction)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
                .padding()
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onChange(of: currentID) { _, _ in isZoomed = false }
        .onKeyPress(phases: .down) { handleKey($0) }
    }

    private func inspectorPanel(for candidate: BadPhotoCandidate, index: Int) -> some View {
        let m = candidate.metrics
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Flagged Issues")
                    .font(.headline)

                VStack(alignment: .leading, spacing: 6) {
                    ForEach(candidate.issues) { issue in
                        Label(issue.label, systemImage: issue.systemImage)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(issue == .mediaError ? .red : .orange)
                    }
                }

                Divider()

                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                    metricRow("File", candidate.asset.originalFileName)
                    if let date = candidate.asset.formattedCameraDateTime {
                        metricRow("Taken", date)
                    }
                    if let w = m.pixelWidth, let h = m.pixelHeight {
                        let mp = String(format: "%.1f MP", Double(w * h) / 1_000_000)
                        metricRow("Size", "\(w) × \(h) (\(mp))")
                    }
                    if let bytes = candidate.asset.exifInfo?.fileSizeInByte {
                        metricRow("File Size", bytes.formatted(.byteCount(style: .file)))
                    }
                    if let sharp = m.peakSharpness {
                        metricRow("Sharpness", String(format: "%.0f (peak)", sharp))
                    }
                    if let aesthetics = m.aestheticsScore {
                        metricRow("Quality", String(format: "%.2f", aesthetics))
                    }
                    if m.isUtility == true {
                        metricRow("Type", String(localized: "Utility / non-keeper"))
                    }
                    if let dark = m.darkFraction, let bright = m.brightFraction {
                        metricRow("Exposure", String(format: "%.0f%% dark · %.0f%% bright", dark * 100, bright * 100))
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
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .padding(16)
        }
        .task(id: candidate.asset.id) {
            albums = nil
            albums = (try? await client.albums(containing: candidate.asset.id))?.alphabetized ?? []
        }
    }

    private func metricRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            Text(value)
                .textSelection(.enabled)
                .lineLimit(2)
        }
    }

    private func footerBar(for candidate: BadPhotoCandidate, index: Int) -> some View {
        HStack(spacing: 12) {
            Button("Previous", systemImage: "chevron.left") { step(by: -1) }
                .disabled(index <= 0)
            Text("\(index + 1) of \(candidates.count)")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            Button("Next", systemImage: "chevron.right") { step(by: 1) }
                .disabled(index >= candidates.count - 1)

            Spacer()

            Button(isZoomed ? "Reset Zoom" : "Zoom",
                   systemImage: isZoomed ? "minus.magnifyingglass" : "plus.magnifyingglass") {
                isZoomed.toggle()
            }
            .help("Toggle 2.5× full-resolution zoom (Z)")

            Button {
                keepAndAdvance(candidate, at: index)
            } label: {
                Label("Keep (Reviewed)", systemImage: "checkmark.circle")
            }
            .help("Keep this photo and don't offer it again (K)")

            Button(role: .destructive) {
                trashAndAdvance(candidate, at: index)
            } label: {
                Label("Mark for Deletion", systemImage: "trash")
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .help("Mark for deletion (\(settings.shortcut(for: .trash).displayString))")

            Button("Done", action: dismiss.callAsFunction)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func step(by delta: Int) {
        guard let idx = currentIndex else { return }
        let next = min(max(idx + delta, 0), candidates.count - 1)
        currentID = candidates[next].id
    }

    private func nextIDAfterRemoving(index: Int) -> String? {
        if index + 1 < candidates.count { return candidates[index + 1].id }
        if index - 1 >= 0 { return candidates[index - 1].id }
        return nil
    }

    private func keepAndAdvance(_ candidate: BadPhotoCandidate, at index: Int) {
        let next = nextIDAfterRemoving(index: index)
        onKeep(candidate.asset)
        currentID = next
    }

    private func trashAndAdvance(_ candidate: BadPhotoCandidate, at index: Int) {
        let next = nextIDAfterRemoving(index: index)
        onMarkTrash(candidate.asset)
        currentID = next
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        guard let candidate = current, let idx = currentIndex else { return .ignored }
        if settings.matches(press, .trash) {
            trashAndAdvance(candidate, at: idx)
            return .handled
        }
        guard press.modifiers.isEmpty else { return .ignored }
        switch press.key {
        case .leftArrow:
            step(by: -1); return .handled
        case .rightArrow:
            step(by: 1); return .handled
        default:
            let ch = press.characters.lowercased()
            if ch == "k" {
                keepAndAdvance(candidate, at: idx)
                return .handled
            }
            if ch == "z" {
                isZoomed.toggle()
                return .handled
            }
            return .ignored
        }
    }
}
