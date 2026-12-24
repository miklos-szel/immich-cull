import Foundation

/// Stateless client for the Immich REST API. All endpoints authenticate with the `x-api-key` header.
struct ImmichClient: Sendable {
    let serverURL: URL
    let apiKey: String
    private let session: URLSession

    /// Server search pages are fetched at this fixed size. It must not vary
    /// between pages: Immich turns `page` into an offset of `(page - 1) * size`,
    /// so shrinking the last request's size re-reads or skips items.
    static let pageSize = 250

    /// Shared ephemeral session for production clients: avoids creating (and
    /// leaking) a fresh `URLSession` per `ImmichClient`, preserves HTTP/2
    /// keep-alive connections, and keeps private metadata out of disk caches.
    private static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }()

    /// `configuration` exists for unit tests, which install a stub `URLProtocol`.
    init(serverURL: URL, apiKey: String, configuration: URLSessionConfiguration? = nil) {
        self.serverURL = serverURL
        self.apiKey = apiKey

        if let configuration {
            configuration.timeoutIntervalForRequest = 30
            session = URLSession(configuration: configuration)
        } else {
            session = Self.sharedSession
        }
    }

    // MARK: Endpoints

    /// Unauthenticated liveness probe; also used by discovery.
    static func ping(serverURL: URL, timeout: TimeInterval = 2) async -> Bool {
        var request = URLRequest(url: serverURL.appending(path: "api/server/ping"))
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await sharedSession.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let pong = try? JSONDecoder().decode(PingResponse.self, from: data) else {
            return false
        }
        return pong.res == "pong"
    }

    func currentUser() async throws -> ImmichUser {
        try await get("users/me")
    }

    func albums() async throws -> [ImmichAlbum] {
        try await get("albums")
    }

    /// The albums that contain one asset.
    func albums(containing assetID: String) async throws -> [ImmichAlbum] {
        let url = apiURL("albums").appending(queryItems: [URLQueryItem(name: "assetId", value: assetID)])
        return try await decode(send("GET", url: url, body: nil as BulkIDs?))
    }

    func tags() async throws -> [ImmichTag] {
        try await get("tags")
    }

    func searchAssets(page: Int, size: Int, order: String, albumIDs: [String]?, tagIDs: [String]?,
                      trashedAfter: String? = nil, withDeleted: Bool? = nil,
                      type: String? = nil, isNotInAlbum: Bool? = nil,
                      visibility: String? = nil, withExif: Bool = true) async throws -> SearchResult {
        let body = SearchRequest(albumIds: albumIDs, isNotInAlbum: isNotInAlbum, order: order,
                                 page: page, size: size, tagIds: tagIDs,
                                 trashedAfter: trashedAfter, type: type, visibility: visibility,
                                 withDeleted: withDeleted, withExif: withExif)
        return try await decode(send("POST", "search/metadata", body: body))
    }

    /// Everything currently in the Immich trash, as the user thinks of it: a
    /// Live Photo is one item, not a still plus its hidden motion movie.
    ///
    /// The motion part is dropped client-side rather than with
    /// `visibility: "timeline"`, which would also hide archived assets that
    /// were trashed — leaving them impossible to restore from the bin.
    func trashedAssets(limit: Int = 1000) async throws -> [ImmichAsset] {
        let assets = try await pagedSearch(limit: limit) { page in
            try await searchAssets(page: page, size: Self.pageSize, order: "desc", albumIDs: nil, tagIDs: nil,
                                   trashedAfter: "1970-01-01T00:00:00.000Z", withDeleted: true)
        }
        let motionParts = Set(assets.compactMap(\.livePhotoVideoId))
        return assets.filter { ($0.isTrashed ?? true) && !motionParts.contains($0.id) }
    }

    /// Pages through metadata search until exhausted or `limit` assets that
    /// satisfy `include` have been collected.
    ///
    /// `include` counts toward the limit, which is the point of it: filtering
    /// *after* a capped fetch means a library whose first `limit` assets are
    /// all excluded (e.g. already culled) never yields anything past them.
    func fetchAssets(albumIDs: [String]?, tagIDs: [String]?, order: String, limit: Int,
                     type: String? = nil, isNotInAlbum: Bool? = nil,
                     visibility: String? = nil, withExif: Bool = true,
                     include: @Sendable (ImmichAsset) -> Bool = { _ in true }) async throws -> [ImmichAsset] {
        try await pagedSearch(limit: limit, include: include) { page in
            try await searchAssets(page: page, size: Self.pageSize, order: order, albumIDs: albumIDs,
                                   tagIDs: tagIDs, type: type, isNotInAlbum: isNotInAlbum,
                                   visibility: visibility, withExif: withExif)
        }
    }

    /// IDs of every asset carrying any of the given tags (by full `value`, so a
    /// nested `Trips/culled` is not confused with a root `culled`). Used to
    /// badge photos that were already culled; unknown tags are skipped.
    func assetIDs(withAnyTagValue values: [String]) async throws -> Set<String> {
        guard !values.isEmpty else { return [] }
        let tagIDs = try await tags().filter { values.contains($0.value) }.map(\.id)
        return try await assetIDs(withAnyTagID: tagIDs)
    }

    /// Union of the assets carrying each tag. One request per tag, in parallel:
    /// Immich's AND/OR semantics for several `tagIds` aren't worth guessing at.
    /// Decodes only asset IDs to avoid allocating tens of thousands of full
    /// `ImmichAsset` structs when seeding badges on large libraries.
    func assetIDs(withAnyTagID tagIDs: [String], albumIDs: [String]? = nil,
                  isNotInAlbum: Bool? = nil) async throws -> Set<String> {
        guard !tagIDs.isEmpty else { return [] }
        return try await withThrowingTaskGroup(of: Set<String>.self) { group in
            for tagID in tagIDs {
                group.addTask {
                    try await fetchAssetIDs(albumIDs: albumIDs, tagIDs: [tagID], isNotInAlbum: isNotInAlbum)
                }
            }
            var result: Set<String> = []
            for try await ids in group { result.formUnion(ids) }
            return result
        }
    }

    /// Lightweight ID-only paged search for badge seeding (culled tags &
    /// destination album membership), skipping full `ImmichAsset` decoding.
    func fetchAssetIDs(albumIDs: [String]?, tagIDs: [String]?,
                       isNotInAlbum: Bool? = nil) async throws -> Set<String> {
        var ids: Set<String> = []
        var page = 1
        while true {
            try Task.checkCancellation()
            let body = SearchRequest(albumIds: albumIDs, isNotInAlbum: isNotInAlbum, order: "desc",
                                     page: page, size: Self.pageSize, tagIds: tagIDs,
                                     trashedAfter: nil, type: nil, visibility: nil,
                                     withDeleted: nil, withExif: false)
            let result: IDOnlySearchResult = try await decode(send("POST", "search/metadata", body: body))
            for item in result.assets.items { ids.insert(item.id) }
            guard let next = result.assets.nextPage, let nextPage = Int(next), nextPage > page else { break }
            page = nextPage
            await Task.yield()
        }
        return ids
    }

    /// Shared paging loop: fixed page size, follow `nextPage`, deduplicate
    /// across offset-shifted pages, and trim to `limit`.
    private func pagedSearch(limit: Int, include: (ImmichAsset) -> Bool = { _ in true },
                             page fetch: (Int) async throws -> SearchResult) async throws -> [ImmichAsset] {
        var assets: [ImmichAsset] = []
        var seen: Set<String> = []
        var page = 1
        while assets.count < limit {
            try Task.checkCancellation()
            let result = try await fetch(page)
            for item in result.assets.items where seen.insert(item.id).inserted && include(item) {
                assets.append(item)
                if assets.count >= limit { break }
            }
            guard assets.count < limit,
                  let next = result.assets.nextPage, let nextPage = Int(next),
                  nextPage > page else { break }
            page = nextPage
        }
        return assets
    }

    func duplicates() async throws -> [DuplicateGroup] {
        try await get("duplicates")
    }

    func trashStatistics() async throws -> AssetStats {
        let url = apiURL("assets/statistics").appending(queryItems: [URLQueryItem(name: "isTrashed", value: "true")])
        return try await decode(send("GET", url: url, body: nil as BulkIDs?))
    }

    /// CLIP-ranked smart search; returns up to `limit` best matches.
    func smartSearchAssets(query: String, limit: Int) async throws -> [ImmichAsset] {
        try await pagedSearch(limit: limit) { page in
            let body = SmartSearchRequest(query: query, page: page, size: 100)
            return try await decode(send("POST", "search/smart", body: body))
        }
    }

    /// Moves assets to the trash (recoverable); `force` would delete permanently.
    func trashAssets(ids: [String]) async throws {
        _ = try await send("DELETE", "assets", body: TrashRequest(ids: ids, force: false))
    }

    /// Permanently deletes assets (bypasses the trash / removes from it).
    func permanentlyDeleteAssets(ids: [String]) async throws {
        _ = try await send("DELETE", "assets", body: TrashRequest(ids: ids, force: true))
    }

    func restoreAssets(ids: [String]) async throws {
        _ = try await send("POST", "trash/restore/assets", body: BulkIDs(ids: ids))
    }

    func setFavorite(ids: [String], isFavorite: Bool) async throws {
        _ = try await send("PUT", "assets", body: FavoriteRequest(ids: ids, isFavorite: isFavorite))
    }

    /// Adds photos to an album. Photos already in it come back as `unchanged`.
    func addAssets(toAlbum albumID: String, ids: [String]) async throws -> AlbumChange {
        try await changeAlbum(albumID, method: "PUT", ids: ids, alreadyDone: "duplicate")
    }

    /// Removes photos from an album. Photos not in it come back as `unchanged`.
    func removeAssets(fromAlbum albumID: String, ids: [String]) async throws -> AlbumChange {
        try await changeAlbum(albumID, method: "DELETE", ids: ids, alreadyDone: "not_found")
    }

    /// Files photos into an album and takes them out of `sourceIDs`. Only
    /// photos the target album holds leave their sources, so one it refused
    /// can't end up in no album at all.
    func moveAssets(ids: [String], toAlbum albumID: String, fromAlbums sourceIDs: [String]) async throws -> AlbumChange {
        var result = try await addAssets(toAlbum: albumID, ids: ids)
        for source in sourceIDs where source != albumID {
            let toRemove = ids.filter(result.applied.contains)
            guard !toRemove.isEmpty else { break }
            let removal = try await removeAssets(fromAlbum: source, ids: toRemove)
            result.changed.subtract(removal.failed.keys)
            result.unchanged.subtract(removal.failed.keys)
            result.failed.merge(removal.failed) { first, _ in first }
        }
        return result
    }

    private func changeAlbum(_ albumID: String, method: String, ids: [String],
                             alreadyDone: String) async throws -> AlbumChange {
        let results: [BulkIDResult] = try await decode(
            send(method, "albums/\(albumID)/assets", body: BulkIDs(ids: ids)))
        var change = AlbumChange()
        for result in results {
            if result.success {
                change.changed.insert(result.id)
            } else if result.error == alreadyDone {
                change.unchanged.insert(result.id)
            } else {
                change.failed[result.id] = result.error ?? "unknown"
            }
        }
        // A photo the server didn't answer for must not count as done.
        for id in ids where !change.applied.contains(id) && change.failed[id] == nil {
            change.failed[id] = "unknown"
        }
        return change
    }

    /// Creates the tag if needed and returns it. `value` is the tag's full path
    /// ("Trips/culled"); upserting a nested path can return its parents too, so
    /// the exact match is picked rather than the first element.
    func upsertTag(value: String) async throws -> ImmichTag {
        let tags: [ImmichTag] = try await decode(send("PUT", "tags", body: TagUpsertRequest(tags: [value])))
        guard let tag = tags.first(where: { $0.value == value }) ?? tags.last else { throw ImmichError.badResponse }
        return tag
    }

    func tagAssets(tagID: String, assetIDs: [String]) async throws {
        _ = try await send("PUT", "tags/assets", body: TagAssetsRequest(assetIds: assetIDs, tagIds: [tagID]))
    }

    func untagAssets(tagID: String, assetIDs: [String]) async throws {
        _ = try await send("DELETE", "tags/\(tagID)/assets", body: BulkIDs(ids: assetIDs))
    }

    // MARK: Media URLs

    func thumbnailURL(assetID: String, size: String = "preview") -> URL {
        apiURL("assets/\(assetID)/thumbnail").appending(queryItems: [URLQueryItem(name: "size", value: size)])
    }

    /// Whether the server still has this asset. A permanently deleted asset
    /// answers 400 or 404 here, while one that merely lacks a generated preview
    /// answers 200 — which is the only reliable way to tell them apart.
    /// Network and transient server errors (5xx, 429, auth) report `true` so a
    /// hiccup never discards a healthy asset.
    func assetExists(id: String) async -> Bool {
        var request = URLRequest(url: apiURL("assets/\(id)"))
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return true }
        return http.statusCode != 400 && http.statusCode != 404
    }

    /// One asset by ID, or nil if the server no longer has it.
    func asset(id: String) async throws -> ImmichAsset? {
        do {
            return try await get("assets/\(id)")
        } catch ImmichError.http(let status, _) where status == 400 || status == 404 {
            return nil
        }
    }

    func originalURL(assetID: String) -> URL {
        apiURL("assets/\(assetID)/original")
    }

    func videoPlaybackURL(assetID: String) -> URL {
        apiURL("assets/\(assetID)/video/playback")
    }

    // MARK: Plumbing

    private func apiURL(_ path: String) -> URL {
        serverURL.appending(path: "api").appending(path: path)
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        try await decode(send("GET", path, body: nil as BulkIDs?))
    }

    private func send(_ method: String, _ path: String, body: (some Encodable)?) async throws -> Data {
        try await send(method, url: apiURL(path), body: body)
    }

    /// For URLs with a query: `apiURL(_:)` would percent-encode a `?` in a path.
    private func send(_ method: String, url: URL, body: (some Encodable)?) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ImmichError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            let message = (try? JSONDecoder().decode(ErrorResponse.self, from: data))?.message
            throw ImmichError.http(status: http.statusCode, message: message)
        }
        return data
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw ImmichError.badResponse
        }
    }

    // MARK: Request/response DTOs

    private struct PingResponse: Decodable { let res: String }
    private struct IDOnlySearchResult: Decodable {
        struct Page: Decodable {
            struct Item: Decodable { let id: String }
            let items: [Item]
            let nextPage: String?
        }
        let assets: Page
    }
    private struct ErrorResponse: Decodable {
        let message: String?

        private enum CodingKeys: String, CodingKey { case message }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let single = try? container.decode(String.self, forKey: .message) {
                message = single
            } else if let list = try? container.decode([String].self, forKey: .message) {
                message = list.joined(separator: "; ")
            } else {
                message = nil
            }
        }
    }
    private struct BulkIDs: Encodable { let ids: [String] }
    /// One photo's outcome in a bulk request that itself answered 200.
    private struct BulkIDResult: Decodable {
        let id: String
        let success: Bool
        let error: String?
    }
    private struct TrashRequest: Encodable {
        let ids: [String]
        let force: Bool
    }
    private struct TagUpsertRequest: Encodable { let tags: [String] }
    private struct FavoriteRequest: Encodable {
        let ids: [String]
        let isFavorite: Bool
    }
    private struct TagAssetsRequest: Encodable {
        let assetIds: [String]
        let tagIds: [String]
    }
    private struct SearchRequest: Encodable {
        let albumIds: [String]?
        /// `true` restricts the search to assets in no album; omitted otherwise.
        let isNotInAlbum: Bool?
        let order: String
        let page: Int
        let size: Int
        let tagIds: [String]?
        let trashedAfter: String?
        /// "IMAGE" or "VIDEO"; omitted entirely when both are wanted.
        let type: String?
        /// "timeline" excludes hidden Live Photo motion parts and archived assets;
        /// omitted returns every visibility level (the server default).
        let visibility: String?
        let withDeleted: Bool?
        let withExif: Bool?
    }
    private struct SmartSearchRequest: Encodable {
        let query: String
        let page: Int
        let size: Int
    }
}
