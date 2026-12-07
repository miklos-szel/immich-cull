import Foundation

/// How alike two neighbouring shots must look to be grouped. Thresholds are
/// Vision feature-print distances (revision 2), calibrated on sample images:
/// the same scene re-framed measures about 0.45–0.65, the same scene in very
/// different light about 0.8, and unrelated scenes 0.9 and up.
enum SimilarityStrictness: String, CaseIterable, Identifiable, Sendable {
    case strict
    case normal
    case loose

    var id: String { rawValue }

    var threshold: Float {
        switch self {
        case .strict: 0.55
        case .normal: 0.7
        case .loose: 0.85
        }
    }

    var label: String {
        switch self {
        case .strict: String(localized: "Nearly Identical")
        case .normal: String(localized: "Similar")
        case .loose: String(localized: "Loosely Similar")
        }
    }
}
