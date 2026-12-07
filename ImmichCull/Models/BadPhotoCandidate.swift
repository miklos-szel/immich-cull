import Foundation

/// One photo flagged by the Bad Photos tool, together with its quality readings
/// and the specific reasons it matched the current sensitivity.
struct BadPhotoCandidate: Identifiable, Hashable, Sendable {
    let asset: ImmichAsset
    let metrics: PhotoQualityMetrics
    let issues: [BadPhotoIssue]
    let severity: Double

    var id: String { asset.id }
}
