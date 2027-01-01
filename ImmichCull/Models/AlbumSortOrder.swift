import Foundation

enum AlbumSortOrder: String, CaseIterable, Identifiable, Sendable {
    case dateDesc
    case dateAsc
    case nameAsc
    case nameDesc

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dateDesc: String(localized: "Newest First")
        case .dateAsc: String(localized: "Oldest First")
        case .nameAsc: String(localized: "Name (A–Z)")
        case .nameDesc: String(localized: "Name (Z–A)")
        }
    }

    var shortLabel: String {
        switch self {
        case .dateDesc: String(localized: "Newest")
        case .dateAsc: String(localized: "Oldest")
        case .nameAsc: String(localized: "A–Z")
        case .nameDesc: String(localized: "Z–A")
        }
    }

    var systemImage: String {
        switch self {
        case .dateDesc: "calendar"
        case .dateAsc: "calendar.badge.clock"
        case .nameAsc, .nameDesc: "textformat.abc"
        }
    }
}
