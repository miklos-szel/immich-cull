import Foundation

/// Display sort order for flagged candidates in the Bad Photos grid.
enum BadPhotoSortOrder: String, CaseIterable, Identifiable, Sendable {
    case worstFirst
    case newestFirst
    case oldestFirst

    var id: String { rawValue }

    var label: String {
        switch self {
        case .worstFirst: String(localized: "Worst First")
        case .newestFirst: String(localized: "Newest First")
        case .oldestFirst: String(localized: "Oldest First")
        }
    }

    var systemImage: String {
        switch self {
        case .worstFirst: "exclamationmark.triangle"
        case .newestFirst: "calendar"
        case .oldestFirst: "calendar.badge.clock"
        }
    }

    static func from(_ order: CullOrder) -> BadPhotoSortOrder {
        switch order {
        case .newestFirst: .newestFirst
        case .oldestFirst: .oldestFirst
        }
    }
}
