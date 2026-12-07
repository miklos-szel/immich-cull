import SwiftUI

/// Spotlight-style album picker popover (`⇧A`) for filing the current deck
/// photo into any album without leaving the deck or changing Settings.
struct QuickAlbumPickerMacView: View {
    let albums: [ImmichAlbum]
    let recentAlbumIDs: [String]
    let onSelect: (ImmichAlbum) -> Void
    let onDismiss: () -> Void

    @State private var query = ""
    @State private var highlightedIndex = 0
    @FocusState private var searchFocused: Bool

    private var orderedAlbums: [ImmichAlbum] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return albums.filter { $0.displayName.localizedCaseInsensitiveContains(trimmed) }
        }
        let byID = Dictionary(uniqueKeysWithValues: albums.map { ($0.id, $0) })
        let recent = recentAlbumIDs.compactMap { byID[$0] }
        let recentSet = Set(recent.map(\.id))
        let rest = albums.filter { !recentSet.contains($0.id) }
        return recent + rest
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Add to album…", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit { selectHighlighted() }
                if !query.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)

            Divider()

            let items = orderedAlbums
            if items.isEmpty {
                Text(albums.isEmpty ? "No albums on this server." : "No matching albums.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, album in
                                let isHighlighted = index == highlightedIndex
                                let isRecent = query.isEmpty && recentAlbumIDs.contains(album.id)
                                Button {
                                    onSelect(album)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: isRecent ? "clock" : "rectangle.stack")
                                            .foregroundStyle(isHighlighted ? .white : .secondary)
                                        Text(album.displayName)
                                            .lineLimit(1)
                                        Spacer()
                                        Text("\(album.assetCount)")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(isHighlighted ? .white.opacity(0.8) : .secondary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(isHighlighted ? Color.accentColor : Color.clear,
                                                in: .rect(cornerRadius: 6))
                                    .foregroundStyle(isHighlighted ? .white : .primary)
                                    .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                                .id(album.id)
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 260)
                    .onChange(of: highlightedIndex) { _, idx in
                        if items.indices.contains(idx) {
                            reader.scrollTo(items[idx].id)
                        }
                    }
                }
            }
        }
        .frame(width: 290)
        .onAppear { searchFocused = true }
        .onChange(of: query) { _, _ in highlightedIndex = 0 }
        .onKeyPress(.downArrow) {
            let count = orderedAlbums.count
            if count > 0 { highlightedIndex = min(highlightedIndex + 1, count - 1) }
            return .handled
        }
        .onKeyPress(.upArrow) {
            if highlightedIndex > 0 { highlightedIndex -= 1 }
            return .handled
        }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
    }

    private func selectHighlighted() {
        let items = orderedAlbums
        guard items.indices.contains(highlightedIndex) else { return }
        onSelect(items[highlightedIndex])
    }
}
