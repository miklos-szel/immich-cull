import Foundation

struct SearchResult: Codable, Sendable {
    let assets: SearchAssetsPage

    /// Whether the server lists a page after `page`.
    func hasMore(after page: Int) -> Bool {
        assets.nextPage.flatMap { Int($0) }.map { $0 > page } ?? false
    }
}
