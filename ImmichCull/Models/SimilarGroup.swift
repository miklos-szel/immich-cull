import Foundation

/// Photos that are near-copies of each other, from which the user picks what
/// to keep. Built from capture-time bursts split by look (`SimilarPhotoGrouper`)
/// or from Immich's own duplicate detection.
struct SimilarGroup: Identifiable, Hashable, Sendable {
    let id: String
    /// In capture order for bursts; server order for duplicates.
    let assets: [ImmichAsset]
    /// Pre-marked as keepers. Never empty: with no usable suggestion the first
    /// photo is kept, so a group is never preselected for trashing in full.
    let suggestedKeepIDs: Set<String>

    init(id: String, assets: [ImmichAsset], suggestedKeepIDs: Set<String>) {
        self.id = id
        self.assets = assets
        let valid = suggestedKeepIDs.intersection(assets.map(\.id))
        self.suggestedKeepIDs = valid.isEmpty ? Set(assets.prefix(1).map(\.id)) : valid
    }

    init(duplicate: DuplicateGroup) {
        let assets = duplicate.assets.filter { !($0.isTrashed ?? false) }
        self.init(id: duplicate.duplicateId, assets: assets,
                  suggestedKeepIDs: Set(duplicate.suggestedKeepAssetIds ?? []))
    }

    var takenAt: Date? { assets.first?.takenAt }
}
