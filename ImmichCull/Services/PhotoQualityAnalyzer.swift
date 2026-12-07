import CoreGraphics
import Foundation
import Vision
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Cross-platform on-device photo quality scorer combining spatial-tile
/// Laplacian sharpness, grayscale exposure statistics, EXIF resolution, Vision
/// aesthetics / utility (macOS 15+ / iOS 18+), and face capture quality.
enum PhotoQualityAnalyzer {
    /// Downloads the thumbnail (falling back to the original on 404) and scores
    /// its quality. Never flags a cancelled task as a media error.
    static func analyze(_ asset: ImmichAsset, client: ImmichClient,
                        includeFaceQuality: Bool = false) async -> PhotoQualityMetrics {
        let width = asset.exifInfo?.exifImageWidth
        let height = asset.exifInfo?.exifImageHeight

        if asset.exifInfo?.fileSizeInByte == 0 {
            return PhotoQualityMetrics(
                peakSharpness: nil, meanSharpness: nil,
                darkFraction: nil, brightFraction: nil, lumaStdDev: nil,
                aestheticsScore: nil, isUtility: nil, faceQuality: nil,
                pixelWidth: width, pixelHeight: height, hasMediaError: true
            )
        }

        let thumbURL = client.thumbnailURL(assetID: asset.id, size: "thumbnail")
        let loaded = await fetchImageOrError(primary: thumbURL,
                                             fallback: client.originalURL(assetID: asset.id),
                                             apiKey: client.apiKey)
        if Task.isCancelled { return .empty }

        switch loaded {
        case .image(let platformImage):
            guard let cg = cgImage(from: platformImage) else {
                return PhotoQualityMetrics(
                    peakSharpness: nil, meanSharpness: nil,
                    darkFraction: nil, brightFraction: nil, lumaStdDev: nil,
                    aestheticsScore: nil, isUtility: nil, faceQuality: nil,
                    pixelWidth: width, pixelHeight: height, hasMediaError: true
                )
            }
            return analyze(cgImage: cg, exif: asset.exifInfo, includeFaceQuality: includeFaceQuality)
        case .mediaError:
            return PhotoQualityMetrics(
                peakSharpness: nil, meanSharpness: nil,
                darkFraction: nil, brightFraction: nil, lumaStdDev: nil,
                aestheticsScore: nil, isUtility: nil, faceQuality: nil,
                pixelWidth: width, pixelHeight: height, hasMediaError: true
            )
        case .transientFailure:
            // A transient network hiccup is not evidence that the photo is corrupt.
            return PhotoQualityMetrics(
                peakSharpness: nil, meanSharpness: nil,
                darkFraction: nil, brightFraction: nil, lumaStdDev: nil,
                aestheticsScore: nil, isUtility: nil, faceQuality: nil,
                pixelWidth: width, pixelHeight: height, hasMediaError: false
            )
        }
    }

    /// Pure on-device analysis of a decoded `CGImage` plus optional EXIF metadata.
    /// Unit-testable without network access.
    static func analyze(cgImage: CGImage, exif: AssetExif? = nil,
                        includeFaceQuality: Bool = false,
                        runVision: Bool = true) -> PhotoQualityMetrics {
        let stats = computePixelStats(cgImage)

        var aestheticsScore: Float?
        var isUtility: Bool?
        var faceQuality: Float?

        if runVision {
            var requests: [VNRequest] = []
            var aestheticsRequest: VNRequest?
            var faceRequest: VNDetectFaceCaptureQualityRequest?

            if #available(iOS 18, macOS 15, *) {
                let req = VNCalculateImageAestheticsScoresRequest()
                requests.append(req)
                aestheticsRequest = req
            }
            if includeFaceQuality {
                let req = VNDetectFaceCaptureQualityRequest()
                requests.append(req)
                faceRequest = req
            }
            if !requests.isEmpty {
                try? VNImageRequestHandler(cgImage: cgImage).perform(requests)
                if #available(iOS 18, macOS 15, *),
                   let req = aestheticsRequest as? VNCalculateImageAestheticsScoresRequest,
                   let obs = req.results?.first {
                    aestheticsScore = obs.overallScore
                    isUtility = obs.isUtility
                }
                if let req = faceRequest, let faces = req.results, !faces.isEmpty {
                    let qualities = faces.compactMap(\.faceCaptureQuality)
                    if !qualities.isEmpty {
                        faceQuality = qualities.reduce(0, +) / Float(qualities.count)
                    }
                }
            }
        }

        return PhotoQualityMetrics(
            peakSharpness: stats?.peakSharpness,
            meanSharpness: stats?.meanSharpness,
            darkFraction: stats?.darkFraction,
            brightFraction: stats?.brightFraction,
            lumaStdDev: stats?.lumaStdDev,
            aestheticsScore: aestheticsScore,
            isUtility: isUtility,
            faceQuality: faceQuality,
            pixelWidth: exif?.exifImageWidth,
            pixelHeight: exif?.exifImageHeight,
            hasMediaError: false
        )
    }

    /// Computes grayscale pixel stats in a single pass:
    /// - 3×3 tile Laplacian variance (`peakSharpness` & `meanSharpness`)
    /// - near-black / near-white clipped fractions (`darkFraction`, `brightFraction`)
    /// - luminance standard deviation (`lumaStdDev`)
    static func computePixelStats(_ cgImage: CGImage) -> PixelStats? {
        let maxSide = 240.0
        let scale = min(1.0, maxSide / Double(max(cgImage.width, cgImage.height)))
        let width = max(3, Int(Double(cgImage.width) * scale))
        let height = max(3, Int(Double(cgImage.height) * scale))

        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .low
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        // Exposure & luminance contrast over all pixels.
        var darkCount = 0
        var brightCount = 0
        var lumaSum = 0.0
        var lumaSqSum = 0.0
        for p in pixels {
            if p < 18 { darkCount += 1 }
            if p > 240 { brightCount += 1 }
            let v = Double(p)
            lumaSum += v
            lumaSqSum += v * v
        }
        let totalPixels = Double(pixels.count)
        let lumaMean = lumaSum / totalPixels
        let lumaVariance = max(0, lumaSqSum / totalPixels - lumaMean * lumaMean)

        // Spatial 3×3 tile Laplacian variance so a sharp subject against a
        // soft bokeh background still registers high peak sharpness.
        let gridCols = width >= 18 ? 3 : 1
        let gridRows = height >= 18 ? 3 : 1
        let tileCount = gridCols * gridRows
        var tileSum = [Double](repeating: 0, count: tileCount)
        var tileSqSum = [Double](repeating: 0, count: tileCount)
        var tileN = [Int](repeating: 0, count: tileCount)

        for y in 1..<(height - 1) {
            let tileRow = min(gridRows - 1, (y * gridRows) / height)
            let rowOffset = y * width
            for x in 1..<(width - 1) {
                let tileCol = min(gridCols - 1, (x * gridCols) / width)
                let tileIdx = tileRow * gridCols + tileCol
                let idx = rowOffset + x
                let lap = 4 * Int(pixels[idx])
                    - Int(pixels[idx - 1]) - Int(pixels[idx + 1])
                    - Int(pixels[idx - width]) - Int(pixels[idx + width])
                let v = Double(lap)
                tileSum[tileIdx] += v
                tileSqSum[tileIdx] += v * v
                tileN[tileIdx] += 1
            }
        }

        var variances: [Double] = []
        variances.reserveCapacity(tileCount)
        for i in 0..<tileCount where tileN[i] > 0 {
            let n = Double(tileN[i])
            let mean = tileSum[i] / n
            variances.append(max(0, tileSqSum[i] / n - mean * mean))
        }
        guard !variances.isEmpty else { return nil }
        let peak = variances.max() ?? 0
        let mean = variances.reduce(0, +) / Double(variances.count)

        return PixelStats(
            peakSharpness: peak,
            meanSharpness: mean,
            darkFraction: Double(darkCount) / totalPixels,
            brightFraction: Double(brightCount) / totalPixels,
            lumaStdDev: sqrt(lumaVariance)
        )
    }

    struct PixelStats: Sendable, Equatable {
        let peakSharpness: Double
        let meanSharpness: Double
        let darkFraction: Double
        let brightFraction: Double
        let lumaStdDev: Double
    }

    static func cgImage(from image: PlatformImage) -> CGImage? {
        #if canImport(UIKit)
        image.cgImage
        #else
        image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #endif
    }

    private enum FetchOutcome {
        case image(PlatformImage)
        case mediaError
        case transientFailure
    }

    private static func fetchImageOrError(primary: URL, fallback: URL, apiKey: String) async -> FetchOutcome {
        do {
            let img = try await ImageLoader.shared.image(at: primary, apiKey: apiKey)
            return .image(img)
        } catch is CancellationError {
            return .transientFailure
        } catch ImmichError.notFound, ImmichError.badResponse {
            // Try the original before calling it a media error.
            do {
                let img = try await ImageLoader.shared.image(at: fallback, apiKey: apiKey)
                return .image(img)
            } catch is CancellationError {
                return .transientFailure
            } catch ImmichError.notFound, ImmichError.badResponse {
                return .mediaError
            } catch {
                return .transientFailure
            }
        } catch {
            return .transientFailure
        }
    }
}
