import Foundation

/// What an album add or remove did to each photo. Immich answers 200 even when
/// it refuses individual photos, so the request succeeding proves nothing.
struct AlbumChange: Equatable, Sendable {
    /// Photos this request added or removed. The only ones an undo may reverse.
    var changed: Set<String> = []
    /// Photos already in the wanted state (a duplicate add, or removing a
    /// photo that wasn't in the album).
    var unchanged: Set<String> = []
    /// Photos the server refused, with its error code.
    var failed: [String: String] = [:]

    /// Photos now in the wanted state, whoever put them there.
    var applied: Set<String> { changed.union(unchanged) }

    /// Explains the refused photos, or nil when there were none.
    var failureMessage: String? {
        guard let reason = failed.values.min() else { return nil }
        return ImmichError.albumRefused(count: failed.count, reason: reason).localizedDescription
    }

    /// For callers that can't act on a partial result.
    func throwIfNoneApplied() throws {
        guard applied.isEmpty, let reason = failed.values.min() else { return }
        throw ImmichError.albumRefused(count: failed.count, reason: reason)
    }
}
