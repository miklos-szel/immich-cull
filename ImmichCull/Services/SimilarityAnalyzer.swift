import Foundation
import Vision
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Vision's reading of one photo. `@unchecked Sendable` because Vision's
/// observations aren't annotated; they are immutable once produced.
struct ImageAnalysis: @unchecked Sendable {
    let featurePrint: VNFeaturePrintObservation?
    /// Vision's overall aesthetics score (-1…1), on iOS 18 / macOS 15 and later.
    let score: Float?

    static let empty = ImageAnalysis(featurePrint: nil, score: nil)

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

/// Runs Vision on a photo's small thumbnail, on this device. Nothing leaves
/// it: the thumbnail comes through the memory-only `ImageLoader`.
enum SimilarityAnalyzer {
    static func analyze(_ asset: ImmichAsset, client: ImmichClient) async -> ImageAnalysis {
        let url = client.thumbnailURL(assetID: asset.id, size: "thumbnail")
        guard let image = try? await ImageLoader.shared.image(at: url, apiKey: client.apiKey),
              let cgImage = cgImage(from: image) else { return .empty }
        return analyze(cgImage)
    }

    static func analyze(_ image: CGImage) -> ImageAnalysis {
        let printRequest = VNGenerateImageFeaturePrintRequest()
        // Pinned: the distance thresholds in `SimilarityStrictness` are on this
        // revision's scale, and revision 1's is an order of magnitude larger.
        printRequest.revision = VNGenerateImageFeaturePrintRequestRevision2
        var requests: [VNRequest] = [printRequest]
        var aestheticsRequest: VNRequest?
        if #available(iOS 18, macOS 15, *) {
            let request = VNCalculateImageAestheticsScoresRequest()
            requests.append(request)
            aestheticsRequest = request
        }
        try? VNImageRequestHandler(cgImage: image).perform(requests)

        var score: Float?
        if #available(iOS 18, macOS 15, *),
           let request = aestheticsRequest as? VNCalculateImageAestheticsScoresRequest {
            score = request.results?.first?.overallScore
        }
        return ImageAnalysis(featurePrint: printRequest.results?.first, score: score)
    }

    private static func cgImage(from image: PlatformImage) -> CGImage? {
        #if canImport(UIKit)
        image.cgImage
        #else
        image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #endif
    }
}
