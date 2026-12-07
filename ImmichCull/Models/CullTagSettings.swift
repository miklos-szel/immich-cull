import Foundation

/// The culled-tag settings a Similar Photos / Duplicates scan works with, so
/// photos kept there are marked culled the same way the deck marks them.
struct CullTagSettings: Sendable, Equatable {
    /// The tag value written to photos the user kept.
    let markTagName: String
    /// Tag values that mean "already culled".
    let checkedTagNames: [String]
    /// "Offer already-culled photos": when on, groups whose photos are all
    /// culled are shown anyway.
    let offerCulled: Bool
}
