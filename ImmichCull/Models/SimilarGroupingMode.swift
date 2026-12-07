import Foundation

/// The two ways of finding photos to choose between, for different jobs:
/// similar shots finds bursts and retakes of one moment; duplicates finds the
/// same photo stored twice, as Immich's server-side detection reports it.
enum SimilarGroupingMode: String, CaseIterable, Identifiable, Sendable {
    case similarShots
    case duplicates

    var id: String { rawValue }

    var title: String {
        switch self {
        case .similarShots: String(localized: "Similar Photos")
        case .duplicates: String(localized: "Duplicates")
        }
    }

    var systemImage: String {
        switch self {
        case .similarShots: "square.on.square"
        case .duplicates: "plus.square.on.square"
        }
    }
}
