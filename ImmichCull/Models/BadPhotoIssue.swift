import Foundation

/// A concrete reason a photo was flagged by the Bad Photos tool.
enum BadPhotoIssue: String, CaseIterable, Identifiable, Hashable, Sendable {
    case blurry
    case lowResolution
    case lowQuality
    case exposure
    case mediaError

    var id: String { rawValue }

    var label: String {
        switch self {
        case .blurry: String(localized: "Blurry")
        case .lowResolution: String(localized: "Low Res")
        case .lowQuality: String(localized: "Low Quality")
        case .exposure: String(localized: "Exposure")
        case .mediaError: String(localized: "Error")
        }
    }

    var systemImage: String {
        switch self {
        case .blurry: "aqi.medium"
        case .lowResolution: "arrow.down.left.and.arrow.up.right"
        case .lowQuality: "sparkles.rectangle.stack"
        case .exposure: "sun.min"
        case .mediaError: "exclamationmark.triangle"
        }
    }
}
