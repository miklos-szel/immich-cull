import CoreGraphics
import XCTest

/// Verifies `PhotoQualityAnalyzer` pixel stats and `PhotoQualityMetrics` rule
/// evaluation across blur, shallow-DOF bokeh, exposure, resolution, aesthetics,
/// and media errors.
final class PhotoQualityAnalyzerTests: XCTestCase {
    private func makeGrayImage(width: Int = 180, height: Int = 180,
                               pixel: (Int, Int) -> UInt8) -> CGImage {
        var bytes = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                bytes[y * width + x] = pixel(x, y)
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
            bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
    }

    func testSharpCheckerboardBeatsUniformlySmoothImage() {
        let sharp = makeGrayImage { x, y in ((x / 4 + y / 4) % 2 == 0) ? 230 : 25 }
        let blurry = makeGrayImage { x, y in
            // Smooth gentle gradient — no high-frequency edges anywhere.
            UInt8(100 + (x + y) / 10)
        }

        let sharpMetrics = PhotoQualityAnalyzer.analyze(cgImage: sharp, runVision: false)
        let blurryMetrics = PhotoQualityAnalyzer.analyze(cgImage: blurry, runVision: false)

        XCTAssertGreaterThan(sharpMetrics.peakSharpness ?? 0, 500)
        XCTAssertLessThan(blurryMetrics.peakSharpness ?? 999, 10)
        XCTAssertFalse(sharpMetrics.issues(at: .balanced).contains(.blurry))
        XCTAssertTrue(blurryMetrics.issues(at: .balanced).contains(.blurry))
    }

    /// A portrait with a razor-sharp subject in the center tile and smooth
    /// bokeh around it must NOT be falsely flagged as blurry.
    func testShallowDepthOfFieldPortraitIsNotFlaggedAsBlurry() {
        let portrait = makeGrayImage { x, y in
            let inCenter = (x >= 60 && x < 120 && y >= 60 && y < 120)
            if inCenter {
                return ((x / 3 + y / 3) % 2 == 0) ? 220 : 30
            }
            return 128
        }
        let metrics = PhotoQualityAnalyzer.analyze(cgImage: portrait, runVision: false)
        XCTAssertGreaterThan(metrics.peakSharpness ?? 0, 500)
        XCTAssertFalse(metrics.issues(at: .balanced).contains(.blurry))
    }

    func testExposureDetectsNearBlackAndNearWhiteFrames() {
        let black = makeGrayImage { _, _ in 5 }
        let white = makeGrayImage { _, _ in 250 }

        let darkMetrics = PhotoQualityAnalyzer.analyze(cgImage: black, runVision: false)
        let brightMetrics = PhotoQualityAnalyzer.analyze(cgImage: white, runVision: false)

        XCTAssertEqual(darkMetrics.darkFraction ?? 0, 1.0, accuracy: 0.01)
        XCTAssertTrue(darkMetrics.issues(at: .strict).contains(.exposure))
        XCTAssertEqual(brightMetrics.brightFraction ?? 0, 1.0, accuracy: 0.01)
        XCTAssertTrue(brightMetrics.issues(at: .strict).contains(.exposure))
    }

    func testSensitivityPresetsControlResolutionAndAestheticsFlagging() {
        let borderline = PhotoQualityMetrics(
            peakSharpness: 110, meanSharpness: 80,
            darkFraction: 0.05, brightFraction: 0.05, lumaStdDev: 40,
            aestheticsScore: -0.1, isUtility: true, faceQuality: nil,
            pixelWidth: 1200, pixelHeight: 900, hasMediaError: false
        )
        // Strict: passes sharpness (>45), res (1.08 MP > 0.35), aesthetics (>-0.45), ignores utility.
        XCTAssertTrue(borderline.issues(at: .strict).isEmpty)
        // Balanced: flags utility only.
        XCTAssertEqual(borderline.issues(at: .balanced), [.lowQuality])
        // Aggressive: flags blurry (<145), lowResolution (<2.0 MP), and lowQuality (<0.0 / utility).
        XCTAssertEqual(Set(borderline.issues(at: .aggressive)), [.blurry, .lowResolution, .lowQuality])
    }

    func testMediaErrorScoresHighestSeverity() {
        let corrupt = PhotoQualityMetrics(
            peakSharpness: nil, meanSharpness: nil,
            darkFraction: nil, brightFraction: nil, lumaStdDev: nil,
            aestheticsScore: nil, isUtility: nil, faceQuality: nil,
            pixelWidth: nil, pixelHeight: nil, hasMediaError: true
        )
        let mildBlur = PhotoQualityMetrics(
            peakSharpness: 60, meanSharpness: 50,
            darkFraction: 0.1, brightFraction: 0.1, lumaStdDev: 35,
            aestheticsScore: 0.1, isUtility: false, faceQuality: nil,
            pixelWidth: 4000, pixelHeight: 3000, hasMediaError: false
        )
        XCTAssertEqual(corrupt.issues(at: .strict), [.mediaError])
        XCTAssertGreaterThan(corrupt.severityScore(at: .balanced), mildBlur.severityScore(at: .balanced))
    }
}
