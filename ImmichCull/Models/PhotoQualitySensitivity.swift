import Foundation

/// Threshold presets for flagging photos in the Bad Photos tool.
enum PhotoQualitySensitivity: String, CaseIterable, Identifiable, Sendable {
    case strict
    case balanced
    case aggressive

    var id: String { rawValue }

    var label: String {
        switch self {
        case .strict: String(localized: "Strict")
        case .balanced: String(localized: "Balanced")
        case .aggressive: String(localized: "Aggressive")
        }
    }

    var summary: String {
        switch self {
        case .strict: String(localized: "Only clearly ruined shots")
        case .balanced: String(localized: "Blurry, tiny, dark/blown, or poor shots")
        case .aggressive: String(localized: "Stricter sharpness, resolution, and quality bar")
        }
    }

    /// Peak 3×3 tile Laplacian variance below this is flagged as blurry.
    var minPeakSharpness: Double {
        switch self {
        case .strict: 45
        case .balanced: 85
        case .aggressive: 145
        }
    }

    /// Megapixel count below this (when EXIF dimensions exist) is flagged as low resolution.
    var minMegapixels: Double {
        switch self {
        case .strict: 0.35
        case .balanced: 0.85
        case .aggressive: 2.0
        }
    }

    /// Long edge below this (pixels) is also flagged as low resolution.
    var minLongEdge: Int {
        switch self {
        case .strict: 640
        case .balanced: 1024
        case .aggressive: 1600
        }
    }

    /// Vision `overallScore` (-1...1) below this is flagged as low quality.
    var minAestheticsScore: Float {
        switch self {
        case .strict: -0.45
        case .balanced: -0.20
        case .aggressive: 0.0
        }
    }

    /// Whether Vision's `isUtility` classification flags the photo on its own.
    var flagUtilityImages: Bool {
        switch self {
        case .strict: false
        case .balanced, .aggressive: true
        }
    }

    /// Fraction of pixels near black or near white above which exposure is flagged.
    var maxClippedFraction: Double {
        switch self {
        case .strict: 0.90
        case .balanced: 0.82
        case .aggressive: 0.72
        }
    }

    /// Grayscale luma standard deviation below this indicates a near-flat/blank frame.
    var minLumaStdDev: Double {
        switch self {
        case .strict: 8
        case .balanced: 12
        case .aggressive: 18
        }
    }
}
