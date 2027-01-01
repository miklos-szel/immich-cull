import SwiftUI

/// Side-by-side comparison screen for one Similar Photos / Duplicates group.
/// Advances through remaining groups on Apply & Next or Keep All.
struct SimilarGroupCompareIOSView: View {
    let initialGroupID: String
    @Bindable var session: SimilarPhotosSession
    let client: ImmichClient
    let onMarkedToast: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var currentGroupID: String

    init(initialGroupID: String, session: SimilarPhotosSession, client: ImmichClient,
         onMarkedToast: @escaping (String) -> Void) {
        self.initialGroupID = initialGroupID
        self.session = session
        self.client = client
        self.onMarkedToast = onMarkedToast
        _currentGroupID = State(initialValue: initialGroupID)
    }

    private var currentIndex: Int? {
        session.groups.firstIndex { $0.id == currentGroupID }
    }

    private var currentGroup: SimilarGroup? {
        currentIndex.map { session.groups[$0] }
    }

    var body: some View {
        Group {
            if let group = currentGroup {
                VStack(spacing: 0) {
                    groupHeader(group)
                    GeometryReader { proxy in
                        let cardWidth = min(max(proxy.size.width * 0.68, 220), 340)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 14) {
                                ForEach(group.assets) { asset in
                                    SimilarCandidateCardIOSView(
                                        asset: asset,
                                        isKept: session.isKept(asset, in: group),
                                        isSuggested: group.suggestedKeepIDs.contains(asset.id),
                                        albumNames: session.albumNames[asset.id],
                                        client: client,
                                        width: cardWidth
                                    ) {
                                        session.toggleKeep(asset, in: group)
                                    }
                                }
                            }
                            .padding(.horizontal)
                            .padding(.vertical, 12)
                        }
                    }
                    actionBar(group)
                }
                .id(group.id)
                .task(id: group.id) {
                    await session.loadAlbums(for: group)
                }
            } else {
                ContentUnavailableView {
                    Label("All Groups Decided", systemImage: "checkmark.seal")
                } actions: {
                    Button("Back to List", action: dismiss.callAsFunction)
                }
            }
        }
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let idx = currentIndex {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Previous Group", systemImage: "chevron.left") {
                        step(from: idx, by: -1)
                    }
                    .disabled(idx == 0)
                    Button("Next Group", systemImage: "chevron.right") {
                        step(from: idx, by: 1)
                    }
                    .disabled(idx >= session.groups.count - 1)
                }
            }
        }
    }

    private var navigationTitle: String {
        guard let idx = currentIndex else { return String(localized: "Compare") }
        return "\(idx + 1) of \(session.groups.count)"
    }

    private func groupHeader(_ group: SimilarGroup) -> some View {
        HStack {
            if let date = group.takenAt {
                Text(date.formatted(date: .abbreviated, time: .shortened))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            let trashCount = session.toTrash(in: group).count
            Text(trashCount == 0
                 ? String(localized: "Keeping all \(group.assets.count)")
                 : String(inflected: "Marking ^[\(trashCount) photo](inflect: true) for trash"))
                .font(.caption.weight(.medium))
                .foregroundStyle(trashCount == 0 ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
        }
        .padding(.horizontal)
        .padding(.top, 8)
    }

    private func actionBar(_ group: SimilarGroup) -> some View {
        let trashCount = session.toTrash(in: group).count
        return HStack(spacing: 12) {
            Button("Keep All") {
                keepAll(group)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)

            Button {
                apply(group)
            } label: {
                Text(trashCount == 0 ? "Next Group" : "Mark \(trashCount) & Next")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(trashCount == 0 ? .accentColor : .red)
            .controlSize(.large)
        }
        .padding()
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func step(from index: Int, by offset: Int) {
        let target = index + offset
        guard session.groups.indices.contains(target) else { return }
        currentGroupID = session.groups[target].id
    }

    private func keepAll(_ group: SimilarGroup) {
        let idx = currentIndex ?? 0
        session.keepAll(of: group)
        onMarkedToast(String(localized: "Kept all photos in group"))
        advanceAfterRemoval(at: idx)
    }

    private func apply(_ group: SimilarGroup) {
        let idx = currentIndex ?? 0
        let marked = session.mark(group)
        if !marked.isEmpty {
            onMarkedToast(String(inflected: "Marked ^[\(marked.count) photo](inflect: true) for deletion"))
        }
        advanceAfterRemoval(at: idx)
    }

    private func advanceAfterRemoval(at index: Int) {
        if session.groups.isEmpty {
            dismiss()
        } else {
            currentGroupID = session.groups[min(index, session.groups.count - 1)].id
        }
    }
}
