import Foundation

/// Pure, sendable image quality measurements produced by `PhotoQualityAnalyzer`.
/// Shared by both **Bad Photos** (issue flagging & severity sorting) and
/// **Similar Photos** (composite keeper ranking).
struct PhotoQualityMetrics: Sendable, Equatable, Hashable {
    /// Highest 4-neighbour Laplacian variance across a 3×3 spatial grid.
    /// Using the sharpest region avoids falsely flagging sharp portraits with
    /// blurred bokeh backgrounds as blurry.
    let peakSharpness: Double?
    /// Average Laplacian variance across the 3×3 grid.
    let meanSharpness: Double?
    /// Fraction of pixels near black (luma < 18).
    let darkFraction: Double?
    /// Fraction of pixels near white (luma > 240).
    let brightFraction: Double?
    /// Standard deviation of grayscale luminance (very low = blank/flat frame).
    let lumaStdDev: Double?
    /// Vision aesthetics score (-1...1, macOS 15+ / iOS 18+).
    let aestheticsScore: Float?
    /// Apple Vision utility flag (accidental/clutter/non-keeper shots, macOS 15+ / iOS 18+).
    let isUtility: Bool?
    /// Mean face capture quality (0...1) when faces are detected, nil if no faces.
    let faceQuality: Float?
    /// Original pixel dimensions from EXIF metadata (never thumbnail size).
    let pixelWidth: Int?
    let pixelHeight: Int?
    /// True if the file is 0 bytes or both thumbnail and original failed to load/decode.
    let hasMediaError: Bool

    static let empty = PhotoQualityMetrics(
        peakSharpness: nil, meanSharpness: nil,
        darkFraction: nil, brightFraction: nil, lumaStdDev: nil,
        aestheticsScore: nil, isUtility: nil, faceQuality: nil,
        pixelWidth: nil, pixelHeight: nil, hasMediaError: false
    )

    var megapixels: Double? {
        guard let w = pixelWidth, let h = pixelHeight, w > 0, h > 0 else { return nil }
        return Double(w * h) / 1_000_000.0
    }

    var longEdge: Int? {
        guard let w = pixelWidth, let h = pixelHeight, w > 0, h > 0 else { return nil }
        return max(w, h)
    }

    var isUnderexposed: Bool {
        guard let darkFraction else { return false }
        return darkFraction >= PhotoQualitySensitivity.balanced.maxClippedFraction
    }

    var isOverexposed: Bool {
        guard let brightFraction else { return false }
        return brightFraction >= PhotoQualitySensitivity.balanced.maxClippedFraction
    }

    /// Evaluates which issues apply at `sensitivity` — pure & deterministic so
    /// switching sensitivity in the UI re-filters instantly without rescanning.
    func issues(at sensitivity: PhotoQualitySensitivity) -> [BadPhotoIssue] {
        var result: [BadPhotoIssue] = []

        if hasMediaError {
            result.append(.mediaError)
        }

        if let peakSharpness, peakSharpness < sensitivity.minPeakSharpness {
            result.append(.blurry)
        }

        if let mp = megapixels, let edge = longEdge,
           mp < sensitivity.minMegapixels || edge < sensitivity.minLongEdge {
            result.append(.lowResolution)
        }

        let lowAesthetics = aestheticsScore.map { $0 < sensitivity.minAestheticsScore } ?? false
        let flaggedUtility = sensitivity.flagUtilityImages && (isUtility == true)
        if lowAesthetics || flaggedUtility {
            result.append(.lowQuality)
        }

        let clippedDark = (darkFraction ?? 0) >= sensitivity.maxClippedFraction
        let clippedBright = (brightFraction ?? 0) >= sensitivity.maxClippedFraction
        let flatFrame = lumaStdDev.map { $0 < sensitivity.minLumaStdDev } ?? false
        if clippedDark || clippedBright || flatFrame {
            result.append(.exposure)
        }

        return result
    }

    /// Higher means worse — used to rank the worst photos first in Bad Photos.
    func severityScore(at sensitivity: PhotoQualitySensitivity) -> Double {
        var score = 0.0
        if hasMediaError { score += 5.0 }
        if let peakSharpness, peakSharpness < sensitivity.minPeakSharpness {
            let deficit = (sensitivity.minPeakSharpness - peakSharpness) / max(sensitivity.minPeakSharpness, 1)
            score += 1.5 + deficit * 2.0
        }
        if let mp = megapixels, let edge = longEdge,
           mp < sensitivity.minMegapixels || edge < sensitivity.minLongEdge {
            let mpDeficit = max(0, (sensitivity.minMegapixels - mp) / max(sensitivity.minMegapixels, 0.1))
            let edgeDeficit = max(0, Double(sensitivity.minLongEdge - edge) / Double(max(sensitivity.minLongEdge, 1)))
            score += 1.0 + max(mpDeficit, edgeDeficit) * 1.5
        }
        if let aestheticsScore, aestheticsScore < sensitivity.minAestheticsScore {
            score += 1.2 + Double(sensitivity.minAestheticsScore - aestheticsScore) * 2.0
        }
        if sensitivity.flagUtilityImages && isUtility == true {
            score += 1.0
        }
        if let darkFraction, darkFraction >= sensitivity.maxClippedFraction {
            score += 1.5 + (darkFraction - sensitivity.maxClippedFraction) * 5.0
        }
        if let brightFraction, brightFraction >= sensitivity.maxClippedFraction {
            score += 1.5 + (brightFraction - sensitivity.maxClippedFraction) * 5.0
        }
        if let lumaStdDev, lumaStdDev < sensitivity.minLumaStdDev {
            score += 1.2 + (sensitivity.minLumaStdDev - lumaStdDev) / max(sensitivity.minLumaStdDev, 1)
        }
        return score
    }

    /// Composite keeper quality score (higher = better) used by Similar Photos
    /// to pick the best shot in a burst. Combines Vision aesthetics, sharpness,
    /// face capture quality, utility penalty, and resolution tie-breaker.
    var keeperScore: Double {
        guard !hasMediaError else { return -100 }
        var score = 0.0
        if let aestheticsScore {
            score += Double(aestheticsScore) * 3.0
        }
        if isUtility == true {
            score -= 1.2
        }
        if let peakSharpness {
            // Log-compressed sharpness so extreme high-frequency noise doesn't
            // drown out aesthetics/faces while clearly punishing blurry shots.
            score += log1p(max(peakSharpness, 0)) * 0.45
        }
        if let faceQuality {
            score += Double(faceQuality) * 2.5
        }
        if let mp = megapixels {
            score += min(mp, 24.0) * 0.02
        }
        return score
    }
}
