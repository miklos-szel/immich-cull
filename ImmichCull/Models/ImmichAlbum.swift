import Foundation

struct ImmichAlbum: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let albumName: String
    let assetCount: Int
    let albumThumbnailAssetId: String?
    // All optional: older Immich versions may omit them, and an album with no
    // assets has no start/end date at all.
    let startDate: String?
    let endDate: String?
    let updatedAt: String?

    /// The date the album sorts by. Prefers when the album's photos were taken
    /// over when the album record was last touched, so renaming an old album
    /// doesn't shove it to the top of the list.
    var sortDate: Date? {
        for candidate in [endDate, startDate, updatedAt] {
            if let candidate, let date = Self.parse(candidate) { return date }
        }
        return nil
    }

    /// The name to show. Immich allows albums with a blank name (its web UI
    /// shows them with no title at all), which left nameless rows nobody could
    /// tell apart; those read "Untitled" plus their date range instead.
    var displayName: String {
        let trimmed = albumName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return albumName }
        let untitled = String(localized: "Untitled")
        guard let range = dateRangeText else { return untitled }
        return "\(untitled) · \(range)"
    }

    /// "Jul 2026", "Jul – Aug 2026" or "Dec 2025 – Jan 2026", the way Immich
    /// labels an album's span. Nil when the album has no dates.
    var dateRangeText: String? {
        let start = startDate.flatMap(Self.parse)
        let end = endDate.flatMap(Self.parse)
        guard let first = start ?? end, let last = end ?? start else { return nil }
        let calendar = Calendar.current
        let monthYear = Date.FormatStyle().month(.abbreviated).year()
        let sameYear = calendar.isDate(first, equalTo: last, toGranularity: .year)
        if calendar.isDate(first, equalTo: last, toGranularity: .month) {
            return first.formatted(monthYear)
        }
        let head = sameYear ? first.formatted(.dateTime.month(.abbreviated)) : first.formatted(monthYear)
        return "\(head) – \(last.formatted(monthYear))"
    }

    /// Immich sends ISO 8601 with fractional seconds, e.g. "2024-01-01T12:30:00.000Z",
    /// but not every field on every version carries the fractional part — and a
    /// parse failure here silently drops the album to the bottom of the list.
    private static func parse(_ value: String) -> Date? {
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value) {
            return date
        }
        return try? Date.ISO8601FormatStyle().parse(value)
    }
}
