import SwiftUI

/// Compact live counters for the current culling session.
struct SessionStatsView: View {
    let session: CullSession

    var body: some View {
        let counters = session.counters
        HStack(spacing: 16) {
            counter(counters.trashed, systemImage: "trash.fill", tint: .red)
            counter(counters.skipped, systemImage: "chevron.forward.circle.fill", tint: .gray)
            counter(counters.savedToAlbum, systemImage: "rectangle.stack.badge.plus", tint: .blue)
            if counters.favorited > 0 {
                counter(counters.favorited, systemImage: "heart.fill", tint: .pink)
            }
        }
        .font(.footnote)
        .monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(counters.trashed) trashed, \(counters.skipped) reviewed, \(counters.savedToAlbum) added to album, \(counters.favorited) favorited")
    }

    private func counter(_ count: Int, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
                .imageScale(.small)
            Text(count, format: .number)
                .foregroundStyle(.secondary)
        }
    }
}
