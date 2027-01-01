import SwiftUI

/// Quality metrics and metadata sheet for a single flagged Bad Photo candidate.
struct BadPhotoInfoSheetView: View {
    let candidate: BadPhotoCandidate
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Issues") {
                    ForEach(candidate.issues) { issue in
                        Label(issue.label, systemImage: issue.systemImage)
                    }
                }
                Section("Quality Metrics") {
                    if let peak = candidate.metrics.peakSharpness {
                        LabeledContent("Peak Sharpness", value: peak.formatted(.number.precision(.fractionLength(1))))
                    }
                    if let mean = candidate.metrics.meanSharpness {
                        LabeledContent("Mean Sharpness", value: mean.formatted(.number.precision(.fractionLength(1))))
                    }
                    if let score = candidate.metrics.aestheticsScore {
                        LabeledContent("Aesthetics", value: score.formatted(.number.precision(.fractionLength(2))))
                    }
                    if let utility = candidate.metrics.isUtility {
                        LabeledContent("Utility Image", value: utility ? String(localized: "Yes") : String(localized: "No"))
                    }
                    if let dark = candidate.metrics.darkFraction {
                        LabeledContent("Near-Black Pixels", value: dark.formatted(.percent.precision(.fractionLength(0))))
                    }
                    if let bright = candidate.metrics.brightFraction {
                        LabeledContent("Near-White Pixels", value: bright.formatted(.percent.precision(.fractionLength(0))))
                    }
                    if let stdDev = candidate.metrics.lumaStdDev {
                        LabeledContent("Contrast (Luma σ)", value: stdDev.formatted(.number.precision(.fractionLength(1))))
                    }
                }
                Section("File") {
                    LabeledContent("Name", value: candidate.asset.originalFileName)
                    if let date = candidate.asset.takenAt {
                        LabeledContent("Taken", value: date.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let w = candidate.metrics.pixelWidth, let h = candidate.metrics.pixelHeight {
                        LabeledContent("Resolution", value: "\(w)×\(h)")
                    }
                    if let bytes = candidate.asset.exifInfo?.fileSizeInByte {
                        LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                    }
                }
            }
            .navigationTitle("Photo Quality")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: dismiss.callAsFunction)
                }
            }
        }
    }
}
