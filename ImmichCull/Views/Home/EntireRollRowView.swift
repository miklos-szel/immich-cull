import SwiftUI

/// The "cull everything" option shown at the top of the album list.
struct EntireRollRowView: View {
    /// Opens the full-screen grid for the whole library.
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .frame(width: 56, height: 56)
                    .background(.quaternary, in: .rect(cornerRadius: 8))
                    .accessibilityHidden(true)
                VStack(alignment: .leading) {
                    Text("Entire Library")
                        .foregroundStyle(.primary)
                    Text("All photos and videos")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .foregroundStyle(.tertiary)
                    .font(.footnote.weight(.semibold))
                    .accessibilityHidden(true)
            }
        }
    }
}
