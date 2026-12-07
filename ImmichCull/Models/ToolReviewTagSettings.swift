import Foundation

/// Review-tag configuration for a cleanup tool (Similar Photos, Duplicates, or
/// Bad Photos), decoupled from the culling deck's `culled` tag so reviewing in
/// one tool doesn't hide photos from the others.
struct ToolReviewTagSettings: Sendable, Equatable {
    /// The tag value written to photos the user kept after review.
    let reviewTagName: String
    /// When true, items/groups whose photos are already reviewed are offered anyway.
    let offerReviewed: Bool
}
