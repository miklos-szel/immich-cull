import Foundation

/// The pure half of similar-photo grouping: no network, no Vision, so every
/// rule can be unit-tested deterministically with synthetic times and distances.
enum SimilarPhotoGrouper {
    /// Runs of photos, in capture order, each taken within `maxGap` of the one
    /// before it. Bounded in total time span and count so wide windows (e.g.
    /// 5–30 min) don't chain an entire day into one giant burst. Single photos
    /// are dropped; photos without a capture time are left out.
    static func bursts(_ assets: [ImmichAsset], maxGap: TimeInterval,
                       maxSpan: TimeInterval? = nil, maxBurstSize: Int = 60) -> [[ImmichAsset]] {
        let spanLimit = maxSpan ?? max(maxGap * 6, 120)
        let dated = assets
            .compactMap { asset in asset.takenAt.map { (asset, $0) } }
            .sorted { $0.1 < $1.1 }
        var result: [[ImmichAsset]] = []
        var current: [ImmichAsset] = []
        var firstDate: Date?
        var previousDate: Date?

        for (asset, date) in dated {
            let fitsGap = previousDate.map { date.timeIntervalSince($0) <= maxGap } ?? false
            let fitsSpan = firstDate.map { date.timeIntervalSince($0) <= spanLimit } ?? false
            if fitsGap && fitsSpan && current.count < maxBurstSize {
                current.append(asset)
            } else {
                if current.count > 1 { result.append(current) }
                current = [asset]
                firstDate = date
            }
            previousDate = date
        }
        if current.count > 1 { result.append(current) }
        return result
    }

    /// Complete-linkage clustering within a burst: two shots share a group only
    /// when every member of the group is within `threshold` of the new shot.
    ///
    /// Compared to consecutive-pair splitting, this:
    /// - Prevents chaining drift (`A ≈ B ≈ C` where `A ≠ C` won't merge `A` and `C`).
    /// - Catches interleaved retakes (`[A, X, A']` cleanly groups `[A, A']`).
    /// - Handles unknown (`nil`) distances conservatively (only pairs with an
    ///   adjacent shot taken within 2 seconds instead of chaining unrelated shots).
    static func cluster(_ burst: [ImmichAsset], threshold: Float,
                        distance: (ImmichAsset, ImmichAsset) -> Float?) -> [[ImmichAsset]] {
        guard burst.count > 1 else { return [] }
        var clusters: [[ImmichAsset]] = []

        for asset in burst {
            var bestIndex: Int?
            var bestMaxDistance: Float = .infinity

            for (index, members) in clusters.enumerated() {
                var worst: Float = 0
                var compatible = true
                for member in members {
                    if let d = distance(member, asset) {
                        if d > threshold {
                            compatible = false
                            break
                        }
                        worst = max(worst, d)
                    } else if let a = member.takenAt, let b = asset.takenAt,
                              abs(b.timeIntervalSince(a)) <= 2.0 {
                        // Unanalysable thumbnail taken within 2 s of an existing member.
                        worst = max(worst, threshold * 0.9)
                    } else {
                        compatible = false
                        break
                    }
                }
                if compatible && worst < bestMaxDistance {
                    bestMaxDistance = worst
                    bestIndex = index
                }
            }

            if let bestIndex {
                clusters[bestIndex].append(asset)
            } else {
                clusters.append([asset])
            }
        }

        return clusters.filter { $0.count > 1 }
    }

    /// What to pre-mark as kept:
    /// 1. Favourites if the user already starred any photo in the group.
    /// 2. Otherwise the shot with the best composite `PhotoQualityMetrics.keeperScore`
    ///    (Vision aesthetics + tile sharpness + face quality − utility penalty + resolution).
    /// 3. Falls back to the highest-resolution or first photo when no metrics exist.
    static func suggestedKeepers(in group: [ImmichAsset],
                                 qualities: [String: PhotoQualityMetrics]) -> Set<String> {
        let favorites = group.filter { $0.isFavorite == true }.map(\.id)
        if !favorites.isEmpty { return Set(favorites) }

        let scored = group.compactMap { asset -> (String, Double)? in
            guard let metrics = qualities[asset.id],
                  metrics != .empty else { return nil }
            return (asset.id, metrics.keeperScore)
        }
        if let best = scored.max(by: { $0.1 < $1.1 }) {
            return [best.0]
        }

        if let highestRes = group.max(by: {
            let lhs = ($0.exifInfo?.exifImageWidth ?? 0) * ($0.exifInfo?.exifImageHeight ?? 0)
            let rhs = ($1.exifInfo?.exifImageWidth ?? 0) * ($1.exifInfo?.exifImageHeight ?? 0)
            return lhs < rhs
        }), ((highestRes.exifInfo?.exifImageWidth ?? 0) * (highestRes.exifInfo?.exifImageHeight ?? 0)) > 0 {
            return [highestRes.id]
        }

        return Set(group.prefix(1).map(\.id))
    }
}
