import Foundation

/// Photos that are near-copies of each other, from which the user picks what
/// to keep. Built from capture-time bursts split by look (`SimilarPhotoGrouper`)
/// or from Immich's own duplicate detection.
struct SimilarGroup: Identifiable, Hashable, Sendable {
    let id: String
    /// Suggested keeper(s) first, followed by the remaining photos in their
    /// original capture/server order.
    let assets: [ImmichAsset]
    /// Pre-marked as keepers. Never empty: with no usable suggestion the first
    /// photo is kept, so a group is never preselected for trashing in full.
    let suggestedKeepIDs: Set<String>

    init(id: String, assets: [ImmichAsset], suggestedKeepIDs: Set<String>) {
        self.id = id
        let valid = suggestedKeepIDs.intersection(assets.map(\.id))
        let resolvedKeepIDs = valid.isEmpty ? Set(assets.prefix(1).map(\.id)) : valid
        self.suggestedKeepIDs = resolvedKeepIDs
        self.assets = assets.filter { resolvedKeepIDs.contains($0.id) }
                    + assets.filter { !resolvedKeepIDs.contains($0.id) }
    }

    init(duplicate: DuplicateGroup) {
        let assets = duplicate.assets.filter { !($0.isTrashed ?? false) }
        self.init(id: duplicate.duplicateId, assets: assets,
                  suggestedKeepIDs: Set(duplicate.suggestedKeepAssetIds ?? []))
    }

    var takenAt: Date? { assets.first?.takenAt }
}
