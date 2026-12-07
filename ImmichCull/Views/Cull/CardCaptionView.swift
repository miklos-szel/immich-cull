import SwiftUI

/// Filename and camera capture date under the current card.
struct CardCaptionView: View {
    let asset: ImmichAsset

    var body: some View {
        VStack(spacing: 2) {
            Text(asset.originalFileName)
                .font(.subheadline)
                .lineLimit(1)
                .truncationMode(.middle)
            if let formatted = asset.formattedCameraDateTime {
                Text(formatted)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }
}
