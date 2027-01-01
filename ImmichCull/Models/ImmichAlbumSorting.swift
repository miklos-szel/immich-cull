import Foundation

extension Array where Element == ImmichAlbum {
    /// Orders albums the same way the culling run orders photos, so "newest
    /// first" means the same thing on the album list as it does in the deck.
    ///
    /// Albums with no date sort last in *both* directions rather than being
    /// treated as infinitely old or infinitely new — an undated album is
    /// usually an empty one, and it has no business leading the list.
    func sorted(by order: CullOrder) -> [ImmichAlbum] {
        // Pre-parse each album's date and display name once instead of inside
        // every O(N log N) comparison.
        let keyed = map { (album: $0, date: $0.sortDate, name: $0.displayName) }
        return keyed.sorted { left, right in
            switch (left.date, right.date) {
            case let (leftDate?, rightDate?):
                if leftDate == rightDate {
                    return left.name.localizedStandardCompare(right.name) == .orderedAscending
                }
                return order == .newestFirst ? leftDate > rightDate : leftDate < rightDate
            case (nil, nil):
                return left.name.localizedStandardCompare(right.name) == .orderedAscending
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            }
        }.map(\.album)
    }

    /// A–Z by name, the way Finder sorts ("Album 2" before "Album 10").
    var alphabetized: [ImmichAlbum] {
        map { (album: $0, name: $0.displayName) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map(\.album)
    }

    /// Orders albums using the user's album sort selector (defaulting to date
    /// descending). Undated albums sort last in both date directions.
    func sorted(by order: AlbumSortOrder) -> [ImmichAlbum] {
        switch order {
        case .dateDesc:
            sorted(by: .newestFirst)
        case .dateAsc:
            sorted(by: .oldestFirst)
        case .nameAsc:
            alphabetized
        case .nameDesc:
            map { (album: $0, name: $0.displayName) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedDescending }
                .map(\.album)
        }
    }
}
