import Foundation
import Vision
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Vision's reading of one photo, paired with its on-device quality metrics so
/// Similar Photos can both cluster shots accurately and pick the sharpest,
/// highest-quality keeper. `@unchecked Sendable` because Vision observations
/// are immutable once produced.
struct ImageAnalysis: @unchecked Sendable {
    let featurePrint: VNFeaturePrintObservation?
    let quality: PhotoQualityMetrics

    static let empty = ImageAnalysis(featurePrint: nil, quality: .empty)

    func distance(to other: ImageAnalysis) -> Float? {
        guard let featurePrint, let otherPrint = other.featurePrint else { return nil }
        var distance: Float = 0
        do {
            try featurePrint.computeDistance(&distance, to: otherPrint)
            return distance
        } catch {
            return nil
        }
    }
}

/// Runs Vision feature-print + aesthetics + face quality + Laplacian sharpness
/// on a photo's thumbnail, entirely on this device.
enum SimilarityAnalyzer {
    static func analyze(_ asset: ImmichAsset, client: ImmichClient) async -> ImageAnalysis {
        let url = client.thumbnailURL(assetID: asset.id, size: "thumbnail")
        guard let image = try? await ImageLoader.shared.image(at: url, apiKey: client.apiKey),
              let cgImage = PhotoQualityAnalyzer.cgImage(from: image) else {
            return ImageAnalysis(
                featurePrint: nil,
                quality: PhotoQualityMetrics(
                    peakSharpness: nil, meanSharpness: nil,
                    darkFraction: nil, brightFraction: nil, lumaStdDev: nil,
                    aestheticsScore: nil, isUtility: nil, faceQuality: nil,
                    pixelWidth: asset.exifInfo?.exifImageWidth,
                    pixelHeight: asset.exifInfo?.exifImageHeight,
                    hasMediaError: false
                )
            )
        }
        return analyze(cgImage, exif: asset.exifInfo)
    }

    static func analyze(_ image: CGImage, exif: AssetExif? = nil) -> ImageAnalysis {
        let pixelStats = PhotoQualityAnalyzer.computePixelStats(image)

        let printRequest = VNGenerateImageFeaturePrintRequest()
        // Pinned: the distance thresholds in `SimilarityStrictness` are on this
        // revision's scale, and revision 1's is an order of magnitude larger.
        printRequest.revision = VNGenerateImageFeaturePrintRequestRevision2
        let faceRequest = VNDetectFaceCaptureQualityRequest()
        var requests: [VNRequest] = [printRequest, faceRequest]
        var aestheticsRequest: VNRequest?
        if #available(iOS 18, macOS 15, *) {
            let request = VNCalculateImageAestheticsScoresRequest()
            requests.append(request)
            aestheticsRequest = request
        }
        try? VNImageRequestHandler(cgImage: image).perform(requests)

        var score: Float?
        var isUtility: Bool?
        if #available(iOS 18, macOS 15, *),
           let request = aestheticsRequest as? VNCalculateImageAestheticsScoresRequest,
           let obs = request.results?.first {
            score = obs.overallScore
            isUtility = obs.isUtility
        }

        var faceQuality: Float?
        if let faces = faceRequest.results, !faces.isEmpty {
            let qualities = faces.compactMap(\.faceCaptureQuality)
            if !qualities.isEmpty {
                faceQuality = qualities.reduce(0, +) / Float(qualities.count)
            }
        }

        let quality = PhotoQualityMetrics(
            peakSharpness: pixelStats?.peakSharpness,
            meanSharpness: pixelStats?.meanSharpness,
            darkFraction: pixelStats?.darkFraction,
            brightFraction: pixelStats?.brightFraction,
            lumaStdDev: pixelStats?.lumaStdDev,
            aestheticsScore: score,
            isUtility: isUtility,
            faceQuality: faceQuality,
            pixelWidth: exif?.exifImageWidth,
            pixelHeight: exif?.exifImageHeight,
            hasMediaError: false
        )
        return ImageAnalysis(featurePrint: printRequest.results?.first, quality: quality)
    }
}
