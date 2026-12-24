import Foundation

/// Where to read next in a paged server list that shrinks while it is read.
///
/// Immich turns `page` into an offset of `(page - 1) * size`. Trashing 100
/// photos moves everything behind them up by 100, so asking for the next page
/// would skip 100 photos nobody has seen. The cursor keeps the offset itself
/// and moves it back by whatever left the list; callers drop what they re-read.
///
/// The offset is only exact if a removal never overlaps a page read, so run
/// both through one `SerialGate`.
struct PageCursor {
    private let size: Int
    /// Every item before this index has been read.
    private var offset = 0
    private var hasMore = true

    init(size: Int = ImmichClient.pageSize) {
        self.size = size
    }

    /// The next page to read, or nil once the list is exhausted.
    var nextPage: Int? { hasMore ? offset / size + 1 : nil }

    /// Reports that up to `count` listed items left the list. Too many only
    /// costs a re-read; too few skips photos.
    mutating func itemsRemoved(_ count: Int) {
        offset = max(0, offset - count)
    }

    mutating func finish(page: Int, serverHasMore: Bool) {
        offset = page * size
        hasMore = serverHasMore
    }
}
