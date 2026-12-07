import SwiftUI

/// Trash-bin toolbar button with a red badge showing how many items are in the Immich trash.
struct TrashBinToolbarButton: View {
    let count: Int
    /// Distinct per screen: the cull deck presents over Home, so both buttons are
    /// in the hierarchy at once and UI tests need to tell them apart.
    var identifier: String = "trashBinButton"
    let action: () -> Void

    /// Minimum HIG tap target so the glyph stays centered and the badge never
    /// crowds or clips against neighbours.
    private static let box: CGFloat = 44

    var body: some View {
        Button(action: action) {
            Image(systemName: "trash")
                .frame(width: Self.box, height: Self.box)
                .overlay(alignment: .topTrailing) {
                    if count > 0 {
                        Text(count > 999 ? "999+" : count.formatted(.number))
                            .font(.caption2.bold())
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(.red, in: .capsule)
                            .dynamicTypeSize(...DynamicTypeSize.large)
                    }
                }
        }
        .accessibilityLabel(accessibilityText)
        .accessibilityIdentifier(identifier)
    }

    private var accessibilityText: String {
        switch count {
        case 0: String(localized: "Trash bin")
        case 1: String(localized: "Trash bin, 1 item")
        default: String(localized: "Trash bin, \(count) items")
        }
    }
}
