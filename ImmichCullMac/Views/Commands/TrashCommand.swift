import SwiftUI

/// What the menu bar's "Move to Trash" does in the current window. The grid
/// publishes one for its selection, the deck one for the photo on screen;
/// only one of them is on screen at a time.
struct TrashCommand {
    let title: String
    let isEnabled: Bool
    let perform: () -> Void
}

private struct TrashCommandKey: FocusedValueKey {
    typealias Value = TrashCommand
}

extension FocusedValues {
    var trashCommand: TrashCommand? {
        get { self[TrashCommandKey.self] }
        set { self[TrashCommandKey.self] = newValue }
    }
}
