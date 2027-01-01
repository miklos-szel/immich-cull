import Foundation

/// Sort order for the Bills & Invoices tool grid and deck.
enum BillsSortOrder: String, CaseIterable, Identifiable, Sendable {
    case bestMatch
    case newestFirst
    case oldestFirst
    case largestFirst

    var id: String { rawValue }

    var label: String {
        switch self {
        case .bestMatch: String(localized: "Best Match")
        case .newestFirst: String(localized: "Newest First")
        case .oldestFirst: String(localized: "Oldest First")
        case .largestFirst: String(localized: "Largest First")
        }
    }

    var systemImage: String {
        switch self {
        case .bestMatch: "sparkles"
        case .newestFirst: "calendar"
        case .oldestFirst: "calendar.badge.clock"
        case .largestFirst: "internaldrive"
        }
    }

    static func from(_ order: CullOrder) -> BillsSortOrder {
        switch order {
        case .newestFirst: .newestFirst
        case .oldestFirst: .oldestFirst
        }
    }
}
