import Foundation

/// The pure half of similar-photo grouping: no network, no Vision, so the
/// rules can be unit-tested with made-up distances.
enum SimilarPhotoGrouper {
    /// Runs of photos, in capture order, each taken within `maxGap` of the one
    /// before it. Single photos are not runs. Photos without a capture time are
    /// left out — there is nothing to place them by.
    static func bursts(_ assets: [ImmichAsset], maxGap: TimeInterval) -> [[ImmichAsset]] {
        let dated = assets
            .compactMap { asset in asset.takenAt.map { (asset, $0) } }
            .sorted { $0.1 < $1.1 }
        var result: [[ImmichAsset]] = []
        var current: [ImmichAsset] = []
        var previous: Date?
        for (asset, date) in dated {
            if let previous, date.timeIntervalSince(previous) <= maxGap {
                current.append(asset)
            } else {
                if current.count > 1 { result.append(current) }
                current = [asset]
            }
            previous = date
        }
        if current.count > 1 { result.append(current) }
        return result
    }

    /// Splits a burst wherever neighbouring shots look different, so turning
    /// from a portrait to the view behind it in five seconds gives two groups.
    ///
    /// An unknown distance (a thumbnail that couldn't be analysed) keeps the
    /// neighbours together: being seconds apart is already evidence, and the
    /// user decides what to trash anyway.
    static func split(_ burst: [ImmichAsset], threshold: Float,
                      distance: (ImmichAsset, ImmichAsset) -> Float?) -> [[ImmichAsset]] {
        guard let first = burst.first else { return [] }
        var result: [[ImmichAsset]] = []
        var current = [first]
        for (previous, next) in zip(burst, burst.dropFirst()) {
            if let d = distance(previous, next), d > threshold {
                if current.count > 1 { result.append(current) }
                current = [next]
            } else {
                current.append(next)
            }
        }
        if current.count > 1 { result.append(current) }
        return result
    }

    /// What to pre-mark as kept: favourites if the user already chose, else
    /// the best aesthetics score where the OS provides one, else the first.
    static func suggestedKeepers(in group: [ImmichAsset], scores: [String: Float]) -> Set<String> {
        let favorites = group.filter { $0.isFavorite == true }.map(\.id)
        if !favorites.isEmpty { return Set(favorites) }
        let scored = group.compactMap { asset in scores[asset.id].map { (asset.id, $0) } }
        if let best = scored.max(by: { $0.1 < $1.1 }) { return [best.0] }
        return Set(group.prefix(1).map(\.id))
    }
}
