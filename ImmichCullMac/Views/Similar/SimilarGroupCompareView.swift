import SwiftUI

/// Side-by-side view of one group. Click (or Space) toggles keep/trash, a
/// number key keeps only that photo, Return applies, ↑/↓ change group.
/// The parent gives it `.id(group.id)`, so each group starts fresh.
struct SimilarGroupCompareView: View {
    let group: SimilarGroup
    let session: SimilarPhotosSession
    let client: ImmichClient
    let apiKey: String
    let isApplying: Bool
    let onApply: () -> Void
    let onKeepAll: () -> Void
    let onMoveGroup: (_ offset: Int) -> Void

    @Environment(SettingsStore.self) private var settings
    @State private var focusedIndex = 0
    @FocusState private var focused: Bool

    private static let sizeRange: ClosedRange<Double> = 160...640
    private static let sizeStep: Double = 40

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { reader in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: settings.similarPreviewSize), spacing: 12)],
                              spacing: 12) {
                        ForEach(Array(group.assets.enumerated()), id: \.element.id) { index, asset in
                            SimilarCandidateCardView(
                                asset: asset,
                                number: index + 1,
                                isKept: session.isKept(asset, in: group),
                                isSuggested: group.suggestedKeepIDs.contains(asset.id),
                                isFocused: focusedIndex == index,
                                albums: session.albumNames[asset.id],
                                imageHeight: settings.similarPreviewSize * 1.2,
                                client: client,
                                apiKey: apiKey)
                            .onTapGesture {
                                guard !isApplying else { return }
                                focusedIndex = index
                                focused = true
                                session.toggleKeep(asset, in: group)
                            }
                        }
                    }
                    .padding(16)
                }
                .onChange(of: focusedIndex) { _, index in
                    // By asset ID, the cards' own identity. An index-based
                    // `.id` here made the next group reuse the previous
                    // group's cards.
                    if group.assets.indices.contains(index) {
                        reader.scrollTo(group.assets[index].id)
                    }
                }
            }
            Divider()
            footer
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .task { await session.loadAlbums(for: group) }
        .onKeyPress(phases: .down) { handleKey($0) }
    }

    private var footer: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                sizeControl
                Spacer()
                Button("Keep All", action: onKeepAll)
                    .disabled(isApplying)
                    .help("Keep every photo in this group (K)")
                Button(action: onApply) {
                    Label(applyTitle, systemImage: trashCount > 0 ? "trash" : "checkmark")
                        .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)
                .tint(trashCount > 0 ? .red : .accentColor)
                .keyboardShortcut(.defaultAction)
                .disabled(isApplying)
            }
            Text("\(settings.shortcut(for: .trash).displayString) trash · Space toggle · 1–9 keep only · K keep all · ⏎ done · ↑↓ group")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    /// Preview size: the slider, plus ⌘− / ⌘= like any zoomable view.
    private var sizeControl: some View {
        @Bindable var settings = settings
        return HStack(spacing: 6) {
            Button("Smaller", systemImage: "photo") { zoom(by: -Self.sizeStep) }
                .labelStyle(.iconOnly)
                .imageScale(.small)
                .keyboardShortcut("-", modifiers: .command)
            Slider(value: $settings.similarPreviewSize, in: Self.sizeRange)
                .frame(width: 96)
                .accessibilityLabel("Preview size")
            Button("Larger", systemImage: "photo") { zoom(by: Self.sizeStep) }
                .labelStyle(.iconOnly)
                .imageScale(.large)
                .keyboardShortcut("=", modifiers: .command)
        }
        .buttonStyle(.borderless)
        .help("Preview size (⌘− / ⌘=)")
    }

    private func zoom(by delta: Double) {
        settings.similarPreviewSize = min(max(settings.similarPreviewSize + delta, Self.sizeRange.lowerBound),
                                          Self.sizeRange.upperBound)
    }

    private var trashCount: Int { session.toTrash(in: group).count }

    private var applyTitle: String {
        switch trashCount {
        case 0: String(localized: "Keep All & Next")
        case group.assets.count: String(localized: "Mark All \(trashCount)")
        default: String(localized: "Mark \(trashCount), Keep \(group.assets.count - trashCount)")
        }
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        guard !isApplying else { return .handled }
        // The deck's Trash key (configurable, checked before the modifier guard
        // in case it's bound with one) marks the highlighted photo and moves on,
        // so a group can be gone through photo by photo like the deck.
        if settings.matches(press, .trash), group.assets.indices.contains(focusedIndex) {
            session.setKept(false, group.assets[focusedIndex], in: group)
            if focusedIndex < group.assets.count - 1 { focusedIndex += 1 }
            return .handled
        }
        guard press.modifiers.subtracting(.numericPad).isEmpty else { return .ignored }
        if press.characters.lowercased() == "k" {
            onKeepAll()
            return .handled
        }
        switch press.key {
        case .leftArrow:
            focusedIndex = max(0, focusedIndex - 1)
            return .handled
        case .rightArrow:
            focusedIndex = min(group.assets.count - 1, focusedIndex + 1)
            return .handled
        case .upArrow:
            onMoveGroup(-1)
            return .handled
        case .downArrow:
            onMoveGroup(1)
            return .handled
        case .space:
            guard group.assets.indices.contains(focusedIndex) else { return .ignored }
            session.toggleKeep(group.assets[focusedIndex], in: group)
            return .handled
        default:
            if let digit = Int(press.characters), (1...9).contains(digit), digit <= group.assets.count {
                focusedIndex = digit - 1
                session.keepOnly(group.assets[digit - 1], in: group)
                return .handled
            }
            return .ignored
        }
    }
}
