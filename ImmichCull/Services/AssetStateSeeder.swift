import Foundation

/// Works out what is already true of a set of assets — favourited, in the
/// destination album, already culled — so the deck and every browse grid show
/// the same badges from the same rules.
///
/// Before this existed each screen seeded its own, and they disagreed: the
/// browse grids never looked up album membership, so a photo showed "in album"
/// in the deck and not in the grid it was launched from.
enum AssetStateSeeder {
    /// Every asset carrying any of the "already culled" tags, matched by full
    /// tag `value`. `alsoTagID` is folded in unconditionally: an asset this app
    /// marked must count as culled even if its tag isn't in the list.
    static func checkedIDs(client: ImmichClient, tagValues: [String],
                           alsoTagID: String? = nil,
                           albumIDs: [String]? = nil,
                           isNotInAlbum: Bool? = nil) async throws -> Set<String> {
        let all = try await client.tags()
        var tagIDs = Set(all.filter { tagValues.contains($0.value) }.map(\.id))
        if let alsoTagID { tagIDs.insert(alsoTagID) }
        return try await client.assetIDs(withAnyTagID: Array(tagIDs), albumIDs: albumIDs,
                                         isNotInAlbum: isNotInAlbum)
    }

    /// Members of `albumID`, uncapped: a cap here silently reports the rest of
    /// a large album as "not in the album", which then makes the toggling
    /// swipe *add* what is already there.
    static func albumMemberIDs(client: ImmichClient, albumID: String) async throws -> Set<String> {
        guard !albumID.isEmpty else { return [] }
        return try await client.fetchAssetIDs(albumIDs: [albumID], tagIDs: nil)
    }

    static func states(for assets: [ImmichAsset], checkedIDs: Set<String>,
                       albumMemberIDs: Set<String>) -> [String: AssetCullState] {
        assets.reduce(into: [:]) { states, asset in
            states[asset.id] = AssetCullState(
                isFavorite: asset.isFavorite ?? false,
                isInDestinationAlbum: albumMemberIDs.contains(asset.id),
                isChecked: checkedIDs.contains(asset.id)
            )
        }
    }

    /// The whole lookup for a browse grid. Each half degrades to "none" on
    /// failure: a badge missing information is better than no grid. `culledKnown`
    /// is false when the culled lookup failed, so the grid can say so instead of
    /// presenting culled photos as unculled.
    @MainActor
    static func seed(_ assets: [ImmichAsset], client: ImmichClient,
                     settings: SettingsStore, selection: AlbumSelection? = nil) async
        -> (states: [String: AssetCullState], culledKnown: Bool) {
        async let checked = try? checkedIDs(
            client: client,
            tagValues: settings.checkedTagNames + [settings.markTagName],
            albumIDs: selection?.albumIDs,
            isNotInAlbum: selection?.isNotInAlbum == true ? true : nil
        )
        async let members = try? albumMemberIDs(client: client, albumID: settings.destinationAlbumID)
        let checkedIDs = await checked
        return (states(for: assets, checkedIDs: checkedIDs ?? [], albumMemberIDs: await members ?? []),
                checkedIDs != nil)
    }
}
